import AppKit

/// How long a waiting response's card stays on screen after the response arrives, not counting time while the Mac is
/// locked or asleep. Raw values are persisted.
enum CardLinger: String, CaseIterable {
    case seconds15 = "15s"
    case seconds30 = "30s"
    case seconds45 = "45s"
    case minute1 = "1m"
    case minutes2 = "2m"
    case minutes5 = "5m"
    case minutes15 = "15m"
    case untilOpened

    static let defaultsKey = "responseCards.linger"
    static let defaultValue = CardLinger.seconds45

    static var saved: CardLinger {
        UserDefaults.standard.string(forKey: defaultsKey).flatMap(CardLinger.init(rawValue:)) ?? defaultValue
    }

    /// `nil` means the card never times out.
    var lifetime: TimeInterval? {
        switch self {
        case .seconds15: return 15
        case .seconds30: return 30
        case .seconds45: return 45
        case .minute1: return 60
        case .minutes2: return 120
        case .minutes5: return 300
        case .minutes15: return 900
        case .untilOpened: return nil
        }
    }

    var displayName: String {
        switch self {
        case .seconds15: return "15 seconds"
        case .seconds30: return "30 seconds"
        case .seconds45: return "45 seconds"
        case .minute1: return "1 minute"
        case .minutes2: return "2 minutes"
        case .minutes5: return "5 minutes"
        case .minutes15: return "15 minutes"
        case .untilOpened: return "Until opened"
        }
    }
}

/// The stack of recent waiting responses at the top right of the pane's screen, newest on top.
/// Clicking a card opens it in the pane through `PlaybackController.resume(_:)`.
@MainActor
final class ResponseStackController {
    private static let maxCards = 6
    private static let maxCardsPerProject = 3
    private static let topInset: CGFloat = 38
    private static let gap: CGFloat = 10
    private static let slideDuration: TimeInterval = 0.7
    private static let reflowDuration: TimeInterval = 0.45
    private static let fadeDuration: TimeInterval = 0.3
    private static let ageRefreshInterval: TimeInterval = 20
    /// Hover intent: a tucked card expands once the pointer has rested on it this long…
    private static let hoverRestDelay: TimeInterval = 0.12
    /// …or after this long on it even if the pointer keeps drifting.
    private static let hoverMaxDelay: TimeInterval = 0.4
    /// An open card stays open this long after the pointer leaves it, so crossing the gap to the next card hands
    /// off instantly instead of collapsing and then waiting for hover intent.
    private static let collapseGrace: TimeInterval = 0.15
    /// "Clear All and Pause": how long new responses arrive without a card.
    static let pauseDuration: TimeInterval = 5 * 60
    private static let slideTiming = CAMediaTimingFunction(controlPoints: 0.22, 0.9, 0.26, 1)
    private static let reflowTiming = CAMediaTimingFunction(controlPoints: 0.3, 0.8, 0.3, 1)

    private enum Motion { case animated, snap }
    private enum MotionPreference { case full, reduced }
    private enum CardPosition { case offscreen, tucked, expanded }

    private final class Card {
        let panel: ResponseCardPanel
        var targetFrame: NSRect = .zero
        var targetAlpha: CGFloat = 0

        init(panel: ResponseCardPanel) {
            self.panel = panel
        }
    }

    /// Per-item title and word counts, reused while the item's text stays the same.
    private struct TextCache {
        let original: String
        let title: String
        let preview: String
        let spoken: String
        let estimateAtRate1: TimeInterval
    }

    private struct Turn {
        let project: ProjectIdentity
        let index: Int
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
    private var turns: [UUID: Turn] = [:]
    private var nextTurnIndex: [String: Int] = [:]
    private var textCache: [UUID: TextCache] = [:]
    private var focusedID: UUID?
    private var hoveredID: UUID?
    /// The card under the pointer, its × corner included. It never expires or gets pushed out of the stack while the
    /// pointer stays on it; only the user's own click or × takes it away.
    private var pointerCardID: UUID?
    /// A hover change waiting on its delay: expanding a tucked card (`target` set) or collapsing (`target` nil).
    private struct PendingHover {
        let target: UUID?
        /// A tucked card expands by this time even while the pointer keeps drifting.
        let deadline: Date
        let timer: Timer
    }
    private var pendingHover: PendingHover?
    /// Items cleared with the × button. They stay in the store; a card comes back only after the item is played
    /// again (e.g. opened from the queue window and paused partway).
    private var dismissed: Set<UUID> = []
    /// Set by "Clear All and Pause" and `cue-tip cards pause`: responses that arrive before this get no card, even after it passes.
    private(set) var pausedUntil: Date?
    private var pauseTimer: Timer?
    private var syncScheduled = false
    /// Called with the items whose cards were cleared, by hand or by a script.
    var onClear: ((Set<UUID>) -> Void)?

    private var storeToken: ObservationToken?
    private var playbackToken: ObservationToken?
    private var settingsToken: ObservationToken?
    private var screenObserver: NSObjectProtocol?
    private var defaultsObserver: NSObjectProtocol?
    private var linger = CardLinger.saved
    private let clock = UnlockedClock()
    private var globalMouseMonitor: Any?
    private var localMouseMonitor: Any?
    private var ageTimer: Timer?
    private var expiryTimer: Timer?
    private var lastCardWidth: Float
    private var lastPeekWidth: Float

    init(store: QueueStore, playback: PlaybackController, bar: FloatingBarController) {
        self.store = store
        self.playback = playback
        self.bar = bar
        self.settingsStore = bar.glassSettingsStore
        lastCardWidth = settingsStore.settings.cardWidth
        lastPeekWidth = settingsStore.settings.peekWidth

        for item in store.items { recordTurn(for: item) }
        // Items saved from earlier launches live in the history window only.
        dismissed.formUnion(store.restoredIDs)
        storeToken = store.addObserver { [weak self] change in
            guard let self else { return }
            switch change {
            case .inserted(let id):
                if let item = self.store.item(id) { self.recordTurn(for: item) }
                if self.pausedUntil != nil {
                    self.dismissed.insert(id)
                } else {
                    self.arrivals.insert(id)
                }
            case .removed(let id):
                self.turns[id] = nil
                self.textCache[id] = nil
                self.dismissed.remove(id)
            case .updated:
                break
            }
            self.scheduleSync()
        }
        playbackToken = playback.addObserver { [weak self] event in
            switch event {
            case .statusChanged, .rateChanged: self?.scheduleSync()
            case .textChanged, .wordChanged, .voiceChanged, .fallbackChanged, .previewFailed: break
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
        defaultsObserver = NotificationCenter.default.addObserver(
            forName: UserDefaults.didChangeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.lingerMayHaveChanged() }
        }
        clock.onPresenceChange = { [weak self] in self?.sync() }
        globalMouseMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.mouseMoved, .leftMouseDragged]) { [weak self] _ in
            MainActor.assumeIsolated { self?.pointerMoved() }
        }
        localMouseMonitor = NSEvent.addLocalMonitorForEvents(matching: [.mouseMoved, .leftMouseDragged]) { [weak self] event in
            MainActor.assumeIsolated { self?.pointerMoved() }
            return event
        }
        let timer = Timer(timeInterval: Self.ageRefreshInterval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.sync() }
        }
        RunLoop.main.add(timer, forMode: .common)
        ageTimer = timer

        sync()
    }

    func shutdown() {
        clock.shutdown()
        ageTimer?.invalidate()
        ageTimer = nil
        expiryTimer?.invalidate()
        expiryTimer = nil
        pauseTimer?.invalidate()
        pauseTimer = nil
        cancelPendingHover()
        if let globalMouseMonitor { NSEvent.removeMonitor(globalMouseMonitor) }
        if let localMouseMonitor { NSEvent.removeMonitor(localMouseMonitor) }
        globalMouseMonitor = nil
        localMouseMonitor = nil
        if let screenObserver { NotificationCenter.default.removeObserver(screenObserver) }
        screenObserver = nil
        if let defaultsObserver { NotificationCenter.default.removeObserver(defaultsObserver) }
        defaultsObserver = nil
        storeToken = nil
        playbackToken = nil
        settingsToken = nil
        for card in cards.values { card.panel.orderOut(nil) }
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
        let previous = focusedID
        focusedID = id
        if let previous, previous != id, let old = cards[previous] {
            old.panel.setFocus(.unfocused)
            old.panel.keyPolicy = .clickOnly
        }
        hoveredID = nil
        card.panel.keyPolicy = .keyboardFocus
        card.panel.setFocus(.focused)
        card.panel.orderFrontRegardless()
        card.panel.makeKey()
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
        case .dismiss:
            // Keep keyboard focus in the stack: move it to the card that takes this one's place.
            let index = order.firstIndex(of: id)
            dismiss(.thisOne, from: id)
            if let index, !order.isEmpty { focus(order[min(index, order.count - 1)]) }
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
        if hoveredID == id { hoveredID = nil }
        if focusedID == id { resignFocus() }
        if let card = cards[id] {
            cards[id] = nil
            order.removeAll { $0 == id }
            leave(card)
        }
        playback.resume(id)
        sync()
    }

    // MARK: Dismissing

    private func dismiss(_ dismissal: CardDismissal, from id: UUID) {
        switch dismissal {
        case .thisOne:
            dismissed.insert(id)
            onClear?([id])
        case .all:
            dismissAll()
        case .allAndPause:
            dismissAll()
            pause(for: Self.pauseDuration)
        }
        if hoveredID == id { hoveredID = nil }
        sync()
    }

    /// `cue-tip dismiss`.
    func clear(_ id: UUID) { dismiss(.thisOne, from: id) }

    private func dismissAll() {
        let ids = Set(store.items.map(\.id))
        dismissed.formUnion(ids)
        onClear?(ids)
    }

    func clearAll() {
        dismissAll()
        hoveredID = nil
        sync()
    }

    /// Responses that arrive before the pause ends get no card. Cards already showing stay.
    func pause(for duration: TimeInterval) {
        pauseTimer?.invalidate()
        let until = Date().addingTimeInterval(duration)
        pausedUntil = until
        pauseTimer = Self.oneShot(at: until) { [weak self] in self?.resumeCards() }
    }

    /// Ends a pause early (menu bar or `cue-tip cards resume`) or on time. Responses that arrived meanwhile stay cleared.
    func resumeCards() {
        pauseTimer?.invalidate()
        pauseTimer = nil
        pausedUntil = nil
    }

    // MARK: Sync with the store

    private func recordTurn(for item: QueueItem) {
        let project: ProjectIdentity
        switch (item.source, item.projectDir) {
        case (.script, nil): project = palette.project(forScriptTitled: item.title)
        default: project = palette.project(forDirectory: item.projectDir)
        }
        let index = nextTurnIndex[project.key, default: 0]
        turns[item.id] = Turn(project: project, index: index)
        nextTurnIndex[project.key] = index + 1
    }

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

    private func waitingItems() -> [(item: QueueItem, turn: Turn)] {
        let current = playback.currentItemID
        // Playing an item again undoes its dismissal, so pausing it partway can bring its card back.
        if let current { dismissed.remove(current) }
        let now = Date()
        let lifetime = linger.lifetime ?? .infinity
        let recent = store.items.enumerated()
            .filter { pair in
                let item = pair.element
                guard item.id != current, !dismissed.contains(item.id),
                      item.id == pointerCardID || clock.elapsed(since: item.createdAt, now: now) < lifetime else { return false }
                switch item.playState {
                case .unplayed, .paused: return true
                case .playing, .played: return false
                }
            }
            .sorted { a, b in
                if a.element.createdAt != b.element.createdAt { return a.element.createdAt > b.element.createdAt }
                return a.offset > b.offset
            }
        let held = pointerCardID.flatMap { id in store.items.first { $0.id == id } }
            .flatMap { item -> QueueItem? in
                guard item.id != current, !dismissed.contains(item.id), cards[item.id] != nil, turns[item.id] != nil else { return nil }
                switch item.playState {
                case .unplayed, .paused: return item
                case .playing, .played: return nil
                }
            }
        var counts: [String: Int] = [:]
        var waiting: [(item: QueueItem, turn: Turn)] = []
        for (_, item) in recent where item.id != held?.id {
            guard let turn = turns[item.id] else { continue }
            let project = turn.project.key
            guard counts[project, default: 0] < Self.maxCardsPerProject else { continue }
            counts[project, default: 0] += 1
            waiting.append((item, turn))
            if waiting.count == Self.maxCards { break }
        }
        if let held, let turn = turns[held.id] {
            // The held card keeps its place; the newest-first order puts it where it already sits.
            if waiting.count == Self.maxCards { waiting.removeLast() }
            let index = waiting.firstIndex { $0.item.createdAt < held.createdAt } ?? waiting.count
            waiting.insert((held, turn), at: index)
        }
        return waiting
    }

    private func scheduleExpiry(of oldest: QueueItem?) {
        expiryTimer?.invalidate()
        expiryTimer = nil
        // While the user is away nothing expires; coming back syncs and schedules this again.
        guard let oldest, let lifetime = linger.lifetime, clock.presence == .here else { return }
        let now = Date()
        let deadline = now.addingTimeInterval(lifetime - clock.elapsed(since: oldest.createdAt, now: now))
        expiryTimer = Self.oneShot(at: deadline) { [weak self] in self?.sync() }
    }

    private func sync() {
        let waiting = waitingItems()
        let ids = waiting.map { $0.item.id }
        let visible = Set(ids)
        if let hoveredID, !visible.contains(hoveredID) { self.hoveredID = nil }
        if let pointerCardID, !visible.contains(pointerCardID) { self.pointerCardID = nil }

        for (id, card) in cards where !visible.contains(id) {
            if focusedID == id { resignFocus() }
            cards[id] = nil
            leave(card)
        }

        var announcements: [String] = []
        var slotTop = currentGeometry().area.maxY - Self.topInset
        for (item, turn) in waiting {
            let content = content(for: item, turn: turn)
            if let card = cards[item.id] {
                if card.panel.cardView.content != content { card.panel.apply(content) }
            } else {
                let isArrival = arrivals.contains(item.id) && item.playState == .unplayed
                makeCard(for: item, content: content, cardTop: slotTop)
                if isArrival {
                    announcements.append("New \(Self.kindName(content.kind, source: item.source)) from \(content.projectName): \(texts(for: item).title)")
                }
            }
            slotTop -= ResponseCardView.cardHeight + Self.gap
        }
        arrivals.removeAll()
        order = ids
        layout(.animated)
        // Cards may have moved under a still pointer (one arrived or left): hold whichever card ends up under it, and
        // sync again so the newly held card's expiry and the released card's are worked out afresh.
        let settled = cardUnderPointer(atTargetFrames: NSEvent.mouseLocation)
        if settled != pointerCardID {
            pointerCardID = settled
            scheduleSync()
        }
        scheduleExpiry(of: waiting.last { $0.item.id != pointerCardID }?.item)

        for text in announcements {
            NSAccessibility.post(element: NSApp as Any, notification: .announcementRequested, userInfo: [
                .announcement: text,
                .priority: NSAccessibilityPriorityLevel.medium.rawValue
            ])
        }
    }

    /// `cardTop` is the card's own slot in the new order, so a returning card enters from the right edge at its
    /// slot instead of sliding down across the stack from the top.
    private func makeCard(for item: QueueItem, content: ResponseCardContent, cardTop: CGFloat) {
        let width = CGFloat(settingsStore.settings.cardWidth)
        let panel = ResponseCardPanel(itemID: item.id, content: content, cardWidth: width, settingsStore: settingsStore)
        let id = item.id
        panel.cardView.onPress = { [weak self] in self?.open(id) }
        panel.cardView.onDismiss = { [weak self] dismissal in self?.dismiss(dismissal, from: id) }
        panel.onKeyCommand = { [weak self] command in self?.handleKey(command, from: id) }
        panel.onResignKey = { [weak self] in self?.panelResignedKey(id) }
        panel.ignoresMouseEvents = true

        let card = Card(panel: panel)
        cards[id] = card

        let geometry = currentGeometry()
        let start = frame(for: panel, position: .offscreen, cardTop: cardTop, geometry: geometry)
        panel.setFrame(start, display: false)
        panel.alphaValue = 0
        panel.orderFrontRegardless()
        card.targetFrame = start
        card.targetAlpha = 0
    }

    private func leave(_ card: Card) {
        card.panel.ignoresMouseEvents = true
        let key = ObjectIdentifier(card)
        leavingCards[key] = card
        let geometry = currentGeometry()
        let current = card.panel.frame
        let cardTop = current.maxY - ResponseCardPanel.shadowPadding.top
        let target = frame(for: card.panel, position: .offscreen, cardTop: cardTop, geometry: geometry)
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

    private enum PointerUpdate { case moved, settled }

    /// Moves of the pointer change the hovered card through `PendingHover` delays; `.settled` (a delay running out)
    /// applies the change at once. Delays: none from one open card to another, `collapseGrace` off the cards, and
    /// for a tucked card `hoverRestDelay` of rest, at most `hoverMaxDelay`, so passing over it on the way to the ×
    /// doesn't expand it.
    private func pointerMoved(_ update: PointerUpdate = .moved) {
        let target = hoverTarget(at: NSEvent.mouseLocation)
        guard focusedID == nil, target != hoveredID else { cancelPendingHover(); return }
        let now = Date()
        let delay: TimeInterval
        switch (update, target, hoveredID) {
        case (.settled, _, _), (.moved, .some, .some): delay = 0
        case (.moved, .none, _): delay = Self.collapseGrace
        case (.moved, .some, .none): delay = Self.hoverRestDelay
        }
        guard delay > 0 else {
            cancelPendingHover()
            hoveredID = target
            layout(.animated)
            return
        }
        if let pending = pendingHover, pending.target == target {
            // Still drifting toward the same card: restart the rest delay, up to its deadline. A collapse keeps its time.
            if target != nil { pending.timer.fireDate = min(now.addingTimeInterval(delay), pending.deadline) }
            return
        }
        cancelPendingHover()
        let deadline = now.addingTimeInterval(target == nil ? delay : Self.hoverMaxDelay)
        let timer = Self.oneShot(at: min(now.addingTimeInterval(delay), deadline)) { [weak self] in
            self?.pointerMoved(.settled)
        }
        pendingHover = PendingHover(target: target, deadline: deadline, timer: timer)
    }

    /// Routes mouse events to the card under the pointer and returns the card that should be hovered there: nil off
    /// the cards, and nil in a tucked card's × zone, so the × doesn't slide out from under the pointer.
    /// The expanded card has first claim on the pointer because it can cover other cards.
    private func hoverTarget(at point: NSPoint) -> UUID? {
        let expandedID = focusedID ?? hoveredID
        var hit: (id: UUID, local: NSPoint)?
        for id in [expandedID].compactMap({ $0 }) + order {
            if let local = cards[id]?.panel.cardPoint(atScreenPoint: point) { hit = (id, local); break }
        }
        for (id, card) in cards {
            card.panel.ignoresMouseEvents = id != hit?.id
        }
        if pointerCardID != hit?.id {
            // Leaving a card lets it expire or yield its slot again.
            let left = pointerCardID != nil
            pointerCardID = hit?.id
            if left { scheduleSync() }
        }
        guard let hit, let card = cards[hit.id] else { return nil }
        if hit.id != expandedID, card.panel.cardView.dismissZoneContains(hit.local) { return nil }
        return hit.id
    }

    /// The card whose layout target holds `point`, so a card sliding in under a still pointer counts before it
    /// arrives. The expanded card has first claim, as in `hoverTarget`.
    private func cardUnderPointer(atTargetFrames point: NSPoint) -> UUID? {
        let expandedID = focusedID ?? hoveredID
        return ([expandedID].compactMap { $0 } + order).first { id in
            guard let card = cards[id] else { return false }
            return card.panel.visibleCardRect(inPanelFrame: card.targetFrame).contains(point)
        }
    }

    private func cancelPendingHover() {
        pendingHover?.timer.invalidate()
        pendingHover = nil
    }

    private static func oneShot(at date: Date, _ body: @escaping @MainActor () -> Void) -> Timer {
        let timer = Timer(fire: date, interval: 0, repeats: false) { _ in MainActor.assumeIsolated { body() } }
        RunLoop.main.add(timer, forMode: .common)
        return timer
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

    /// Expanding a card keeps its right edge under the pointer and leaves its vertical position fixed.
    private func frame(for panel: ResponseCardPanel, position: CardPosition, cardTop: CGFloat, geometry g: Geometry) -> NSRect {
        let pad = ResponseCardPanel.shadowPadding
        let edge = g.area.maxX
        let cardLeft: CGFloat
        switch position {
        case .offscreen: cardLeft = edge
        case .tucked: cardLeft = edge - g.peekWidth
        case .expanded: cardLeft = edge - g.cardWidth
        }
        let minX = max(cardLeft - pad.left, g.screen.minX)
        let maxX = max(minX + 1, min(cardLeft + g.cardWidth + pad.right, edge))
        let maxY = min(cardTop + pad.top, g.screen.maxY)
        let minY = max(maxY - panel.panelHeight, g.screen.minY)
        return NSRect(x: minX, y: minY, width: maxX - minX, height: max(1, maxY - minY))
    }

    private var motionPreference: MotionPreference {
        NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? .reduced : .full
    }

    private func layout(_ motion: Motion) {
        let geometry = currentGeometry()
        var top = geometry.area.maxY - Self.topInset
        let expandedID = focusedID ?? hoveredID
        for id in order {
            guard let card = cards[id] else { continue }
            let expanded = id == expandedID
            card.panel.setPresentation(expanded: expanded, width: geometry.cardWidth,
                                       dismissScreenX: geometry.area.maxX - geometry.peekWidth + ResponseCardView.dismissInset,
                                       peekWidth: geometry.peekWidth)
            let target = frame(for: card.panel, position: expanded ? .expanded : .tucked, cardTop: top, geometry: geometry)
            top -= ResponseCardView.cardHeight + Self.gap
            let alpha: CGFloat = 1
            guard target != card.targetFrame || alpha != card.targetAlpha else { continue }
            let horizontalChange = target.minX != card.targetFrame.minX || target.width != card.targetFrame.width
            card.targetFrame = target
            card.targetAlpha = alpha
            move(card, to: target, alpha: alpha, motion: motion,
                 duration: horizontalChange ? Self.slideDuration : Self.reflowDuration,
                 timing: horizontalChange ? Self.slideTiming : Self.reflowTiming)
        }
        if motion == .snap { pointerMoved() }
    }

    private func move(_ card: Card, to frame: NSRect, alpha: CGFloat, motion: Motion,
                      duration: TimeInterval, timing: CAMediaTimingFunction) {
        let panel = card.panel
        let recheck: @MainActor () -> Void = { [weak self] in self?.pointerMoved() }
        switch (motion, motionPreference) {
        case (.snap, _):
            panel.setFrame(frame, display: true)
            panel.alphaValue = alpha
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

    private func lingerMayHaveChanged() {
        let saved = CardLinger.saved
        guard saved != linger else { return }
        linger = saved
        scheduleSync()
    }

    private func settingsChanged(_ settings: GlassSettings) {
        let widthChanged = settings.cardWidth != lastCardWidth
        let peekChanged = settings.peekWidth != lastPeekWidth
        lastCardWidth = settings.cardWidth
        lastPeekWidth = settings.peekWidth
        guard widthChanged || peekChanged else { return }
        layout(.snap)
    }

    // MARK: Content

    private func texts(for item: QueueItem) -> TextCache {
        let spoken = item.resolveSpokenText().text
        if let cached = textCache[item.id], cached.original == item.original, cached.spoken == spoken {
            return cached
        }
        let original = textCache[item.id].flatMap { $0.original == item.original ? $0 : nil }
        let title = original?.title ?? CardText.title(from: item.original)
        let preview = original?.preview ?? Self.clip(item.original.trimmingCharacters(in: .whitespacesAndNewlines), to: 600)
        let cache = TextCache(original: item.original, title: title.isEmpty ? Self.kindName(.agentResponse, source: item.source) : Self.clip(title, to: 300),
                              preview: preview, spoken: spoken,
                              estimateAtRate1: ListenTime.estimate(text: spoken, rate: 1))
        textCache[item.id] = cache
        return cache
    }

    private func content(for item: QueueItem, turn: Turn) -> ResponseCardContent {
        let project = turn.project
        let threadLabel: String
        switch (item.source, item.projectDir) {
        // Without a project the title is already in its place.
        case (.script, nil): threadLabel = item.title == nil ? "—" : "script"
        case (.script, _?): threadLabel = item.title ?? "script"
        default: threadLabel = palette.threadLabel(forSession: item.sessionID, in: project)
        }
        let text = texts(for: item)
        let rate = Double(playback.rate)
        let when: String
        let glyph: CardGlyphState
        let accessibility: String
        let kind = CardKind(source: item.source, hook: item.hook)
        if item.playState == .paused, let offset = item.validResumeOffset, let spoken = item.resumeSpokenText {
            let left = ListenTime.remaining(text: spoken, fromUTF16Offset: offset, rate: rate)
            when = "paused · \(ListenTime.clock(left)) left"
            glyph = .pausedPartway
            accessibility = "\(text.title), paused \(Self.kindName(kind, source: item.source)) from \(project.name), \(Self.spoken(left)) left. Press to resume."
        } else {
            let estimate = text.estimateAtRate1 / max(rate, 0.1)
            when = "\(ListenTime.age(since: item.createdAt, now: Date())) · \(ListenTime.clock(estimate))"
            glyph = .fresh
            accessibility = "\(text.title), new \(Self.kindName(kind, source: item.source)) from \(project.name), \(Self.spoken(estimate)). Press to read."
        }
        return ResponseCardContent(
            text: text.preview, projectName: project.name, threadLabel: threadLabel,
            abbreviation: project.abbreviation, projectColor: project.color, turnColor: ProjectPalette.turnColor(index: turn.index),
            when: when, glyph: glyph, kind: kind, accessibilityText: accessibility
        )
    }

    /// What VoiceOver calls the card, matching the colour of its raindrop.
    private static func kindName(_ kind: CardKind, source: ItemSource) -> String {
        let agent = source == .codex ? "Codex" : "Claude"
        switch kind {
        case .agentResponse: return "\(agent) response"
        case .agentPermission: return "\(agent) permission request"
        case .agentQuestion: return "\(agent) question"
        case .selection: return "selection"
        case .clipboard: return "clipboard text"
        case .paste: return "pasted text"
        case .script: return "script message"
        }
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
