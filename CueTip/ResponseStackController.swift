import AppKit

/// Where a response card is in its life (rainglass-queue.html `.note` classes).
enum CardPhase: Equatable {
    /// Off the right edge, fading in. Moves on to `.full` (a new arrival) or `.peeking` (a returning card).
    case entering
    /// Fully shown, until `tuckDelay` runs out.
    case full
    /// Tucked: only `peekWidth` shows at the right edge.
    case peeking
    /// Tucked but hovered or focused: about `peekWidth + 96` shows.
    case revealed
    /// Sliding off the right edge and fading; the panel closes when it ends.
    case leaving
}

/// Whether the pointer is on a card.
enum CardHover: Equatable { case inside, outside }

/// Whether a full card's tuck delay has run out while it was hovered or focused (it tucks once both end).
enum CardTuck: Equatable { case waiting, due }

/// The stack of queued-response cards at the top right of the pane's screen: one floating panel per waiting
/// response (not the pane's current item, and unplayed or paused), newest on top, at most six. Clicking a card opens
/// it in the pane through `PlaybackController.resume(_:)`.
@MainActor
final class ResponseStackController {
    private static let maxCards = 6
    private static let topInset: CGFloat = 38
    private static let gap: CGFloat = 10
    private static let fullRightInset: CGFloat = 14
    private static let revealExtra: CGFloat = 96
    private static let slideDuration: TimeInterval = 0.7
    private static let reflowDuration: TimeInterval = 0.45
    private static let fadeDuration: TimeInterval = 0.3
    private static let ageRefreshInterval: TimeInterval = 20
    private static let slideTiming = CAMediaTimingFunction(controlPoints: 0.22, 0.9, 0.26, 1)
    private static let reflowTiming = CAMediaTimingFunction(controlPoints: 0.3, 0.8, 0.3, 1)

    private enum Motion { case animated, snap }
    private enum MotionPreference { case full, reduced }

    private final class Card {
        let panel: ResponseCardPanel
        var phase: CardPhase
        var hover: CardHover = .outside
        var tuck: CardTuck = .waiting
        var tuckTask: Task<Void, Never>?
        var targetFrame: NSRect = .zero
        var targetAlpha: CGFloat = 0

        init(panel: ResponseCardPanel, phase: CardPhase) {
            self.panel = panel
            self.phase = phase
        }
    }

    /// Per-item text that only changes when the item's text changes (title, preview, word counts).
    private struct TextCache {
        let original: String
        let title: String
        let preview: String
        let spoken: String
        let estimateAtRate1: TimeInterval
    }

    private let store: QueueStore
    private let playback: PlaybackController
    private let bar: FloatingBarController
    private let settingsStore: GlassSettingsStore
    private let palette = ProjectPalette.shared

    private var cards: [UUID: Card] = [:]
    /// Newest first: the order cards stack from the top.
    private var order: [UUID] = []
    private var leavingCards: [ObjectIdentifier: Card] = [:]
    private var arrivals: Set<UUID> = []
    private var textCache: [UUID: TextCache] = [:]
    private var focusedID: UUID?
    private var syncScheduled = false

    private var storeToken: ObservationToken?
    private var playbackToken: ObservationToken?
    private var settingsToken: ObservationToken?
    private var screenObserver: NSObjectProtocol?
    private var globalMouseMonitor: Any?
    private var localMouseMonitor: Any?
    private var ageTimer: Timer?
    private var lastCardWidth: Float
    private var lastPeekWidth: Float

    init(store: QueueStore, playback: PlaybackController, bar: FloatingBarController) {
        self.store = store
        self.playback = playback
        self.bar = bar
        self.settingsStore = bar.glassSettingsStore
        lastCardWidth = settingsStore.settings.cardWidth
        lastPeekWidth = settingsStore.settings.peekWidth

        storeToken = store.addObserver { [weak self] change in
            guard let self else { return }
            if case .inserted(let id) = change { self.arrivals.insert(id) }
            if case .removed(let id) = change { self.textCache[id] = nil }
            self.scheduleSync()
        }
        playbackToken = playback.addObserver { [weak self] event in
            switch event {
            case .statusChanged, .rateChanged: self?.scheduleSync()
            case .textChanged, .wordChanged, .voiceChanged: break
            }
        }
        settingsToken = settingsStore.addObserver { [weak self] settings in
            self?.settingsChanged(settings)
        }
        screenObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.layout(.snap) }
        }
        globalMouseMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.mouseMoved, .leftMouseDragged]) { [weak self] _ in
            MainActor.assumeIsolated { self?.pointerMoved() }
        }
        localMouseMonitor = NSEvent.addLocalMonitorForEvents(matching: [.mouseMoved, .leftMouseDragged]) { [weak self] event in
            MainActor.assumeIsolated { self?.pointerMoved() }
            return event
        }
        let timer = Timer(timeInterval: Self.ageRefreshInterval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.refreshContents() }
        }
        RunLoop.main.add(timer, forMode: .common)
        ageTimer = timer

        sync()
    }

    func shutdown() {
        ageTimer?.invalidate()
        ageTimer = nil
        if let globalMouseMonitor { NSEvent.removeMonitor(globalMouseMonitor) }
        if let localMouseMonitor { NSEvent.removeMonitor(localMouseMonitor) }
        globalMouseMonitor = nil
        localMouseMonitor = nil
        if let screenObserver { NotificationCenter.default.removeObserver(screenObserver) }
        screenObserver = nil
        storeToken = nil
        playbackToken = nil
        settingsToken = nil
        for card in cards.values { card.tuckTask?.cancel(); card.panel.orderOut(nil) }
        cards.removeAll()
        order.removeAll()
    }

    // MARK: Keyboard (global hotkey entry point)

    /// Focuses the newest card for keyboard use. Returns `.unavailable` if there is no card.
    enum FocusResult { case focused, unavailable }

    @discardableResult
    func focusNewest() -> FocusResult {
        sync()
        guard let newest = order.first else { return .unavailable }
        focus(newest)
        return .focused
    }

    private func focus(_ id: UUID) {
        guard let card = cards[id] else { return }
        if let previous = focusedID, previous != id, let old = cards[previous] {
            old.panel.setFocus(.unfocused)
            old.panel.keyPolicy = .clickOnly
            settle(old)
        }
        focusedID = id
        card.panel.keyPolicy = .keyboardFocus
        card.panel.setFocus(.focused)
        card.panel.orderFrontRegardless()
        card.panel.makeKey()
        if card.phase == .peeking { card.phase = .revealed }
        layout(.animated)
        NSAccessibility.post(element: card.panel.cardView, notification: .focusedUIElementChanged)
    }

    private func handleKey(_ command: CardKeyCommand, from id: UUID) {
        switch command {
        case .previous, .next:
            guard let index = order.firstIndex(of: id) else { return }
            let next = command == .previous ? index - 1 : index + 1
            guard order.indices.contains(next) else { NSSound.beep(); return }
            focus(order[next])
        case .open:
            open(id)
        case .resign:
            resignFocus()
        }
    }

    /// Drops keyboard focus and hands typing back to the app that was frontmost.
    private func resignFocus() {
        guard let id = focusedID else { return }
        focusedID = nil
        guard let card = cards[id] ?? leavingCards.values.first(where: { $0.panel.itemID == id }) else { return }
        card.panel.setFocus(.unfocused)
        card.panel.keyPolicy = .clickOnly
        if card.panel.isKeyWindow {
            // Ordering the key panel out returns key status to the active app's window; bring it straight back.
            card.panel.orderOut(nil)
            card.panel.orderFrontRegardless()
        }
        settle(card)
        layout(.animated)
    }

    /// The panel lost key status some other way (click in another app, Cmd-Tab). Moving focus to another card sets
    /// `focusedID` first, and `resignFocus` clears it first, so both make this a no-op.
    private func panelResignedKey(_ id: UUID) {
        guard focusedID == id else { return }
        resignFocus()
    }

    // MARK: Opening

    private func open(_ id: UUID) {
        if focusedID == id { resignFocus() }
        if let card = cards[id] {
            cards[id] = nil
            order.removeAll { $0 == id }
            leave(card)
        }
        playback.resume(id)
        sync()
    }

    // MARK: Sync with the store

    private func scheduleSync() {
        guard !syncScheduled else { return }
        syncScheduled = true
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated {
                self?.syncScheduled = false
                self?.sync()
            }
        }
    }

    private func waitingItems() -> [QueueItem] {
        let current = playback.currentItemID
        return store.items.enumerated()
            .filter { pair in
                let item = pair.element
                guard item.id != current else { return false }
                switch item.playState {
                case .unplayed, .paused: return true
                case .playing, .played: return false
                }
            }
            .sorted { a, b in
                if a.element.createdAt != b.element.createdAt { return a.element.createdAt > b.element.createdAt }
                return a.offset > b.offset
            }
            .prefix(Self.maxCards)
            .map(\.element)
    }

    private func sync() {
        let waiting = waitingItems()
        let ids = Set(waiting.map(\.id))

        for (id, card) in cards where !ids.contains(id) {
            if focusedID == id { resignFocus() }
            cards[id] = nil
            leave(card)
        }

        var announcements: [String] = []
        var slotTop = currentGeometry().area.maxY - Self.topInset
        for item in waiting {
            let content = content(for: item)
            if let card = cards[item.id] {
                if card.panel.cardView.content != content { card.panel.apply(content) }
            } else {
                let isArrival = arrivals.contains(item.id) && item.playState == .unplayed
                makeCard(for: item, content: content, startPhase: isArrival ? .full : .peeking, cardTop: slotTop)
                if isArrival {
                    announcements.append("New Claude response from \(content.projectName): \(content.title)")
                }
            }
            if let card = cards[item.id] { slotTop -= card.panel.cardSize.height + Self.gap }
        }
        arrivals.removeAll()
        order = waiting.map(\.id)
        layout(.animated)

        for text in announcements {
            NSAccessibility.post(element: NSApp as Any, notification: .announcementRequested, userInfo: [
                .announcement: text,
                .priority: NSAccessibilityPriorityLevel.medium.rawValue
            ])
        }
    }

    /// `cardTop` is the card's own slot in the new order, so a returning card enters from the right edge at its
    /// slot instead of sliding down across the stack from the top.
    private func makeCard(for item: QueueItem, content: ResponseCardContent, startPhase: CardPhase, cardTop: CGFloat) {
        let width = CGFloat(settingsStore.settings.cardWidth)
        let panel = ResponseCardPanel(itemID: item.id, content: content, cardWidth: width)
        let id = item.id
        panel.cardView.onPress = { [weak self] in self?.open(id) }
        panel.cardView.onHover = { [weak self] inside in self?.setHover(inside ? .inside : .outside, for: id) }
        panel.onKeyCommand = { [weak self] command in self?.handleKey(command, from: id) }
        panel.onResignKey = { [weak self] in self?.panelResignedKey(id) }
        panel.ignoresMouseEvents = true

        let card = Card(panel: panel, phase: .entering)
        cards[id] = card

        // Start just off the right edge, invisible, then move to the starting phase.
        let geometry = currentGeometry()
        let start = frame(for: card, phase: .entering, cardTop: cardTop, geometry: geometry)
        panel.setFrame(start, display: false)
        panel.alphaValue = 0
        panel.orderFrontRegardless()
        card.targetFrame = start
        card.targetAlpha = 0
        card.phase = startPhase
        if startPhase == .full { scheduleTuck(card, id: id) }
    }

    private func leave(_ card: Card) {
        card.tuckTask?.cancel()
        card.phase = .leaving
        card.panel.ignoresMouseEvents = true
        let key = ObjectIdentifier(card)
        leavingCards[key] = card
        let geometry = currentGeometry()
        let current = card.panel.frame
        let cardTop = current.maxY - ResponseCardPanel.shadowPadding.top
        let target = frame(for: card, phase: .leaving, cardTop: cardTop, geometry: geometry)
        let panel = card.panel
        let finish: @MainActor () -> Void = { [weak self] in
            panel.orderOut(nil)
            self?.leavingCards[key] = nil
        }
        switch motionPreference {
        case .full:
            Self.fade(panel, to: 0)
            NSAnimationContext.runAnimationGroup({ context in
                context.duration = Self.slideDuration
                context.timingFunction = Self.slideTiming
                panel.animator().setFrame(target, display: true)
            }, completionHandler: { MainActor.assumeIsolated { finish() } })
        case .reduced:
            NSAnimationContext.runAnimationGroup({ context in
                context.duration = Self.fadeDuration
                panel.animator().alphaValue = 0
            }, completionHandler: { MainActor.assumeIsolated { finish() } })
        }
    }

    // MARK: Phases

    private func scheduleTuck(_ card: Card, id: UUID) {
        card.tuckTask?.cancel()
        let delay = TimeInterval(settingsStore.settings.tuckDelay)
        card.tuckTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(max(0, delay) * 1_000_000_000))
            guard !Task.isCancelled else { return }
            self?.tuckDelayEnded(for: id)
        }
    }

    private func tuckDelayEnded(for id: UUID) {
        guard let card = cards[id], card.phase == .full else { return }
        if card.hover == .inside || focusedID == id {
            card.tuck = .due
        } else {
            card.phase = .peeking
            layout(.animated)
        }
    }

    private func setHover(_ hover: CardHover, for id: UUID) {
        guard let card = cards[id], card.hover != hover else { return }
        card.hover = hover
        settle(card)
        layout(.animated)
    }

    /// Moves a card between peeking, revealed and (once its delay is due) tucked, from its hover and focus.
    private func settle(_ card: Card) {
        let engaged = card.hover == .inside || focusedID == card.panel.itemID
        switch card.phase {
        case .peeking where engaged: card.phase = .revealed
        case .revealed where !engaged: card.phase = .peeking
        case .full where !engaged && card.tuck == .due: card.phase = .peeking
        case .entering, .full, .peeking, .revealed, .leaving: break
        }
    }

    /// Clicks go only to the card shape: a panel ignores the mouse whenever the pointer is off its card, so its
    /// shadow padding never swallows clicks meant for the window below or a neighbouring card.
    private func pointerMoved() {
        let point = NSEvent.mouseLocation
        for (id, card) in cards {
            let inside = card.panel.cardContains(screenPoint: point)
            if card.panel.ignoresMouseEvents == inside { card.panel.ignoresMouseEvents = !inside }
            setHover(inside ? .inside : .outside, for: id)
        }
    }

    // MARK: Layout

    private struct Geometry {
        let area: NSRect      // visibleFrame of the pane's screen
        let screen: NSRect    // full frame of that screen
        let cardWidth: CGFloat
        let peekWidth: CGFloat
    }

    private func currentGeometry() -> Geometry {
        let screen = bar.paneScreen ?? NSScreen.main ?? NSScreen.screens.first
        let area = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let full = screen?.frame ?? area
        let width = CGFloat(settingsStore.settings.cardWidth)
        let peek = min(CGFloat(settingsStore.settings.peekWidth), width)
        return Geometry(area: area, screen: full, cardWidth: width, peekWidth: peek)
    }

    /// Panel frame for `card` in `phase` with its card's top edge at `cardTop`. The panel covers only the on-screen
    /// part of the card (plus shadow padding), clipped to the screen so it never reaches a neighbouring display.
    private func frame(for card: Card, phase: CardPhase, cardTop: CGFloat, geometry g: Geometry) -> NSRect {
        let pad = ResponseCardPanel.shadowPadding
        let edge = g.area.maxX
        let cardLeft: CGFloat
        switch phase {
        case .entering, .leaving: cardLeft = edge
        case .full: cardLeft = edge - Self.fullRightInset - g.cardWidth
        case .peeking: cardLeft = edge - g.peekWidth
        case .revealed: cardLeft = edge - min(g.peekWidth + Self.revealExtra, g.cardWidth + Self.fullRightInset)
        }
        let minX = max(cardLeft - pad.left, g.screen.minX)
        let maxX = max(minX + 1, min(cardLeft + g.cardWidth + pad.right, edge))
        let maxY = min(cardTop + pad.top, g.screen.maxY)
        let minY = max(maxY - card.panel.panelHeight, g.screen.minY)
        return NSRect(x: minX, y: minY, width: maxX - minX, height: max(1, maxY - minY))
    }

    private var motionPreference: MotionPreference {
        NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? .reduced : .full
    }

    private func layout(_ motion: Motion) {
        let geometry = currentGeometry()
        var top = geometry.area.maxY - Self.topInset
        for id in order {
            guard let card = cards[id] else { continue }
            let target = frame(for: card, phase: card.phase, cardTop: top, geometry: geometry)
            top -= card.panel.cardSize.height + Self.gap
            let alpha: CGFloat = 1
            guard target != card.targetFrame || alpha != card.targetAlpha else { continue }
            let horizontalChange = target.minX != card.targetFrame.minX || target.width != card.targetFrame.width
            card.targetFrame = target
            card.targetAlpha = alpha
            move(card, to: target, alpha: alpha, motion: motion,
                 duration: horizontalChange ? Self.slideDuration : Self.reflowDuration,
                 timing: horizontalChange ? Self.slideTiming : Self.reflowTiming)
        }
    }

    private func move(_ card: Card, to frame: NSRect, alpha: CGFloat, motion: Motion,
                      duration: TimeInterval, timing: CAMediaTimingFunction) {
        let panel = card.panel
        let recheck: @MainActor () -> Void = { [weak self] in self?.pointerMoved() }
        switch (motion, motionPreference) {
        case (.snap, _):
            panel.setFrame(frame, display: true)
            panel.alphaValue = alpha
            recheck()
        case (.animated, .reduced):
            panel.setFrame(frame, display: true)
            NSAnimationContext.runAnimationGroup({ context in
                context.duration = Self.fadeDuration
                panel.animator().alphaValue = alpha
            }, completionHandler: { MainActor.assumeIsolated { recheck() } })
        case (.animated, .full):
            Self.fade(panel, to: alpha)
            NSAnimationContext.runAnimationGroup({ context in
                context.duration = duration
                context.timingFunction = timing
                panel.animator().setFrame(frame, display: true)
            }, completionHandler: { MainActor.assumeIsolated { recheck() } })
        }
    }

    /// Mockup `opacity .45s` (CSS default `ease`), separate from the slide's duration and curve.
    private static func fade(_ panel: NSPanel, to alpha: CGFloat) {
        NSAnimationContext.runAnimationGroup { context in
            context.duration = Self.reflowDuration
            context.timingFunction = CAMediaTimingFunction(name: .default)
            panel.animator().alphaValue = alpha
        }
    }

    // MARK: Tunables

    private func settingsChanged(_ settings: GlassSettings) {
        let widthChanged = settings.cardWidth != lastCardWidth
        let peekChanged = settings.peekWidth != lastPeekWidth
        lastCardWidth = settings.cardWidth
        lastPeekWidth = settings.peekWidth
        guard widthChanged || peekChanged else { return }
        if widthChanged {
            let width = CGFloat(settings.cardWidth)
            for card in cards.values {
                let content = card.panel.cardView.content
                card.panel.setCardSize(width: width, height: ResponseCardView.height(for: content, width: width))
            }
        }
        layout(.snap)
    }

    // MARK: Content

    private func refreshContents() {
        for id in order {
            guard let card = cards[id], let item = store.item(id) else { continue }
            let content = content(for: item)
            if card.panel.cardView.content != content { card.panel.apply(content) }
        }
    }

    private func texts(for item: QueueItem) -> TextCache {
        let spoken = item.resolveSpokenText().text
        if let cached = textCache[item.id], cached.original == item.original, cached.spoken == spoken {
            return cached
        }
        let original = textCache[item.id].flatMap { $0.original == item.original ? $0 : nil }
        let title = original?.title ?? CardText.title(from: item.original)
        let preview = original?.preview ?? Self.clip(CardText.preview(from: item.original), to: 400)
        let cache = TextCache(original: item.original, title: title.isEmpty ? "Claude response" : Self.clip(title, to: 300),
                              preview: preview, spoken: spoken,
                              estimateAtRate1: ListenTime.estimate(text: spoken, rate: 1))
        textCache[item.id] = cache
        return cache
    }

    private func content(for item: QueueItem) -> ResponseCardContent {
        let project = palette.project(forDirectory: item.projectDir)
        let thread = palette.thread(forSession: item.sessionID, in: project)
        let text = texts(for: item)
        let rate = Double(playback.rate)
        let when: String
        let glyph: CardGlyphState
        let accessibility: String
        if item.playState == .paused, let offset = item.validResumeOffset, let spoken = item.resumeSpokenText {
            let left = ListenTime.remaining(text: spoken, fromUTF16Offset: offset, rate: rate)
            when = "paused · \(ListenTime.clock(left)) left"
            glyph = .pausedPartway
            accessibility = "\(text.title), paused Claude response from \(project.name), \(Self.spoken(left)) left. Press to resume."
        } else {
            let estimate = text.estimateAtRate1 / max(rate, 0.1)
            when = "\(ListenTime.age(since: item.createdAt, now: Date())) · \(ListenTime.clock(estimate))"
            glyph = .fresh
            accessibility = "\(text.title), new Claude response from \(project.name), \(Self.spoken(estimate)). Press to read."
        }
        return ResponseCardContent(
            title: text.title, preview: text.preview, projectName: project.name, threadLabel: thread.label,
            abbreviation: project.abbreviation, projectColor: project.color, threadColor: thread.color,
            when: when, glyph: glyph, accessibilityText: accessibility
        )
    }

    /// "35 seconds", "1 minute 5 seconds" for VoiceOver (a clock string reads badly).
    private static func spoken(_ t: TimeInterval) -> String {
        let total = max(1, Int(t.rounded()))
        let minutes = total / 60
        let seconds = total % 60
        func unit(_ n: Int, _ word: String) -> String { "\(n) \(word)\(n == 1 ? "" : "s")" }
        switch (minutes, seconds) {
        case (0, _): return unit(seconds, "second")
        case (_, 0): return unit(minutes, "minute")
        default: return unit(minutes, "minute") + " " + unit(seconds, "second")
        }
    }

    private static func clip(_ text: String, to limit: Int) -> String {
        text.count <= limit ? text : String(text.prefix(limit)) + "…"
    }
}
