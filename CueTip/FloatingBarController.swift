import AppKit
import os

private let flickLog = Logger(subsystem: "cue-tip", category: "flick")

enum FloatingBarReason: Equatable { case playback, hotkey, relaunch }
enum FloatingBarVisibility: Equatable { case hidden, visible(FloatingBarReason) }

/// How long the reading pane stays open after it finishes reading before it collapses to its header strip.
/// Persisted; a double-click on the header strip collapses or opens it at any time.
enum PaneCollapse: String, CaseIterable {
    case seconds5 = "5s"
    case seconds10 = "10s"
    case seconds15 = "15s"
    case seconds30 = "30s"
    case minute1 = "1m"
    case minutes5 = "5m"
    case never

    static let defaultsKey = "readingPane.collapseAfter"
    static let defaultValue = PaneCollapse.seconds15

    static var saved: PaneCollapse {
        UserDefaults.standard.string(forKey: defaultsKey).flatMap(PaneCollapse.init(rawValue:)) ?? defaultValue
    }

    /// `nil` means the pane never collapses on its own.
    var delay: TimeInterval? {
        switch self {
        case .seconds5: return 5
        case .seconds10: return 10
        case .seconds15: return 15
        case .seconds30: return 30
        case .minute1: return 60
        case .minutes5: return 300
        case .never: return nil
        }
    }

    var displayName: String {
        switch self {
        case .seconds5: return "After 5 seconds"
        case .seconds10: return "After 10 seconds"
        case .seconds15: return "After 15 seconds"
        case .seconds30: return "After 30 seconds"
        case .minute1: return "After 1 minute"
        case .minutes5: return "After 5 minutes"
        case .never: return "Never"
        }
    }
}

/// Non-activating, always-on-top panel. It never becomes main and never activates the app. A click on it makes it key
/// (a non-activating panel can be key while another app stays active) so Space can toggle playback.
private final class FloatingBarPanel: NSPanel {
    private static let spaceKeyCode: UInt16 = 49

    var mouseEventTap: ((NSEvent) -> Void)?
    var spaceHandler: (() -> Void)?
    var scrollTap: ((NSEvent) -> Void)?
    /// Asked about every double-click before anything else sees it; true consumes it.
    var doubleClickTap: ((NSEvent) -> Bool)?
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
    override func sendEvent(_ event: NSEvent) {
        switch event.type {
        case .leftMouseDown:
            if !isKeyWindow { makeKey() }
            if event.clickCount == 2, doubleClickTap?(event) == true { return }
            mouseEventTap?(event)
        case .leftMouseDragged, .leftMouseUp:
            mouseEventTap?(event)
        case .scrollWheel:
            scrollTap?(event)
        case .keyDown where event.keyCode == Self.spaceKeyCode
            && event.modifierFlags.intersection(.deviceIndependentFlagsMask).subtracting([.capsLock, .numericPad, .function]).isEmpty:
            if !event.isARepeat { spaceHandler?() }
            return
        case .keyDown where !event.modifierFlags.contains(.command):
            // Nothing in the pane takes typing: swallow other keys instead of letting them beep.
            return
        default:
            break
        }
        super.sendEvent(event)
    }
}

/// Holds the pane's header, text and controls at the open pane's size, so collapsing hides one view. Clicks on its
/// empty space fall through to the grip and the glass beneath it.
private final class PaneChromeView: NSView {
    override func hitTest(_ point: NSPoint) -> NSView? {
        let hit = super.hitTest(point)
        return hit === self ? nil : hit
    }
}

/// "voices-in-my-head": the rainglass reading pane (spoken text over rainy glass, driven by ReadingPaneDriver), plus
/// the speech model, transport, speed and voice controls.
@MainActor
final class FloatingBarController: NSObject, NSWindowDelegate {
    private static let originDefaultsKey = "floatingBarOrigin"
    private static let panelSize = NSSize(width: 660, height: 300)
    private static let outerInset: CGFloat = 18
    private static let headerHeight = GlassMetrics.gripHitHeight
    private static let barHeight: CGFloat = 30
    private static let rowSpacing: CGFloat = 4
    private static let defaultTopInset: CGFloat = 80
    private static let messageLifetime: TimeInterval = 4
    private static let idleStatusText = "Nothing playing"

    private enum FrameSource { case program, user }
    private enum HorizontalSide { case left, right }
    private enum VerticalSide { case top, bottom }
    private enum FlickAxis { case horizontal, vertical }
    private enum FlickRegion { case readingText, chrome }
    private enum FlickState { case idle, tracking(FlickRegion), spent }
    private enum PaneSize {
        case expanded, collapsed

        var toggled: PaneSize {
            switch self {
            case .expanded: return .collapsed
            case .collapsed: return .expanded
            }
        }
    }
    private enum ResizeAnimation { case animated(TimeInterval, CAMediaTimingFunctionName), immediate }
    private enum HorizontalAnchor { case left, center, right }

    /// The collapsed pane is a pill around just the grip bar, with half the open pane's padding around the bar: the
    /// open pane pads it by half the grip's hit area plus `outerInset`.
    private static let collapsedSize = NSSize(
        width: (GlassMetrics.gripBarSize.width + GlassMetrics.gripHitWidth) / 2 + outerInset,
        height: (GlassMetrics.gripBarSize.height + GlassMetrics.gripHitHeight) / 2 + outerInset
    )
    private static let collapsedCornerRadius = collapsedSize.height / 2
    private static let expandedMask = roundedMask(radius: GlassMetrics.cornerRadius)
    private static let collapsedMask = roundedMask(radius: collapsedCornerRadius)
    private static let collapseAnimationDuration: TimeInterval = 0.2
    /// How close to a screen edge counts as against it: flicked panes sit `cornerMargin` in, dragged ones closer.
    private static let edgeSnapDistance: CGFloat = cornerMargin + 4

    /// Finger travel (points) a trackpad gesture needs before its momentum counts as a flick.
    private static let flickMinTravel: CGFloat = 24
    private static let cornerMargin: CGFloat = 12
    private static let flickAnimationDuration: TimeInterval = 0.15

    private let playback: PlaybackController
    private let store: QueueStore
    private let panel: FloatingBarPanel
    private let glass: GlassController

    private let nameLabel = NSTextField(labelWithString: "cue-tip")
    private let fallbackTag = NSTextField(labelWithString: "fallback")
    private let statusLabel = NSTextField(labelWithString: FloatingBarController.idleStatusText)
    private let textView = NSTextView(usingTextLayoutManager: false)
    private let textScroll = ReadingScrollView()
    private var reader: ReadingPaneDriver?
    private let playPauseButton = NSButton()
    private let skipButton = NSButton()
    private let stopButton = NSButton()
    private let slowerButton = NSButton()
    private let fasterButton = NSButton()
    private let speechFallbackTag = NSTextField(labelWithString: "")
    private let modelPopUp = NSPopUpButton(frame: .zero, pullsDown: false)
    private let voicePopUp = NSPopUpButton(frame: .zero, pullsDown: false)
    private let rateLabel = NSTextField(labelWithString: "1×")

    private(set) var visibility: FloatingBarVisibility = .hidden
    private var frameSource: FrameSource = .user
    private var transientMessage: String?
    private var messageTask: Task<Void, Never>?
    private var failureHideTask: Task<Void, Never>?
    private var playbackToken: ObservationToken?
    private var screenObserver: NSObjectProtocol?
    private var flickState: FlickState = .idle
    private var flickTravel = CGVector.zero
    private var paneSize: PaneSize = .expanded
    /// Counts resizes, so a resize interrupted by a newer one skips its completion.
    private var resizeGeneration = 0
    private var collapseTask: Task<Void, Never>?
    private let chrome = PaneChromeView()
    /// The strip above the text: name, grip and model. A double-click there collapses the pane.
    private let headerGuide = NSLayoutGuide()

    init(playback: PlaybackController, store: QueueStore) {
        self.playback = playback
        self.store = store
        panel = FloatingBarPanel(
            contentRect: NSRect(origin: .zero, size: Self.panelSize),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: true
        )
        glass = GlassController(playback: playback)
        super.init()
        configurePanel()
        panel.mouseEventTap = { [weak glass] event in glass?.handleForwarded(event: event) }
        panel.spaceHandler = { [weak playback] in playback?.togglePlayPause() }
        panel.scrollTap = { [weak self] event in self?.trackFlick(event) }
        panel.doubleClickTap = { [weak self] event in self?.handleDoubleClick(event) ?? false }
        buildContent()
        installReader()
        placeInitialFrame()
        refreshAll()
        playbackToken = playback.addObserver { [weak self] event in self?.handle(event) }
        screenObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.reclampFrame() }
        }
    }

    deinit {
        if let screenObserver { NotificationCenter.default.removeObserver(screenObserver) }
    }

    // MARK: Response cards (phase 3)

    /// The shared tuning store, so the response cards follow the glass tuning sliders live.
    var glassSettingsStore: GlassSettingsStore { glass.settingsStore }

    func toggleGlassTuning() { glass.toggleTuningPanel() }
    func showGlassTuning() { glass.showTuningPanel() }

    /// The screen the reading pane is on, or nil while it is hidden or off-screen.
    var paneScreen: NSScreen? { panel.isVisible ? panel.screen : nil }

    // MARK: Visibility

    func show(reason: FloatingBarReason) {
        switch visibility {
        case .hidden:
            visibility = .visible(reason)
            reclampFrame()
            panel.orderFrontRegardless()
            panel.invalidateShadow()
        case .visible(.playback):
            if reason != .playback { visibility = .visible(reason) }
            panel.orderFrontRegardless()
        case .visible(.hotkey), .visible(.relaunch):
            panel.orderFrontRegardless()
        }
    }

    func toggle() {
        switch visibility {
        case .hidden: show(reason: .hotkey)
        case .visible: hide()
        }
    }

    func hide() {
        visibility = .hidden
        panel.orderOut(nil)
    }

    func setStatusMessage(_ text: String?) {
        messageTask?.cancel()
        messageTask = nil
        transientMessage = text
        refreshStatus()
        guard text != nil else { return }
        messageTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(Self.messageLifetime))
            guard !Task.isCancelled, let self else { return }
            self.transientMessage = nil
            self.messageTask = nil
            self.refreshStatus()
        }
    }

    // MARK: Playback events

    private func handle(_ event: PlaybackEvent) {
        switch event {
        case .statusChanged(let status):
            switch status {
            case .loading, .playing:
                cancelFailureHide()
                cancelCollapse()
                setPaneSize(.expanded)
                show(reason: .playback)
            case .idle:
                cancelFailureHide()
                // The pane stays up after an item finishes; the user hides it. It folds to its header strip.
                scheduleCollapse()
            case .failed:
                // The error is shown in the open pane's status line.
                cancelCollapse()
                setPaneSize(.expanded)
                // Keep the bar up long enough to read the error (refreshStatus shows the failure message),
                // even when playback was hotkey-triggered with no window open.
                show(reason: .playback)
                scheduleFailureHide()
            case .paused:
                cancelCollapse()
            }
            refreshAll()
        case .textChanged:
            refreshText()
            refreshHeader()
        case .wordChanged:
            reader?.playbackWordChanged()
        case .rateChanged:
            refreshRate()
        case .voiceChanged:
            refreshVoice()
        case .fallbackChanged:
            refreshHeader()
            refreshStatus()
        case .previewFailed(let message):
            show(reason: .playback)
            setStatusMessage(message)
        }
    }

    private func scheduleFailureHide() {
        failureHideTask?.cancel()
        failureHideTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(Self.messageLifetime))
            guard !Task.isCancelled, let self else { return }
            self.failureHideTask = nil
            guard self.visibility == .visible(.playback), case .failed = self.playback.status else { return }
            self.hide()
        }
    }

    private func cancelFailureHide() {
        failureHideTask?.cancel()
        failureHideTask = nil
    }

    // MARK: Collapse to the header strip

    /// A double-click on the header strip (or anywhere on the collapsed pane) folds the pane up to its grip bar or
    /// opens it again. The model pop-up in the strip keeps its own clicks.
    private func handleDoubleClick(_ event: NSEvent) -> Bool {
        if paneSize == .expanded {
            guard headerGuide.frame.contains(chrome.convert(event.locationInWindow, from: nil)) else { return false }
        }
        // The grip and the glass toggle; on the open pane the header's controls keep their own clicks.
        if paneSize == .expanded, glass.hitKind(for: event) == .control { return false }
        cancelCollapse()
        setPaneSize(paneSize.toggled)
        return true
    }

    private func scheduleCollapse() {
        cancelCollapse()
        guard paneSize == .expanded, let delay = PaneCollapse.saved.delay else { return }
        collapseTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(delay))
            guard !Task.isCancelled, let self else { return }
            self.collapseTask = nil
            guard self.playback.status == .idle else { return }
            // Not out from under the pointer: wait for another full delay instead.
            if self.panel.isVisible, self.panel.frame.contains(NSEvent.mouseLocation) {
                self.scheduleCollapse()
                return
            }
            self.setPaneSize(.collapsed)
        }
    }

    private func cancelCollapse() {
        collapseTask?.cancel()
        collapseTask = nil
    }

    private var currentSize: NSSize {
        switch paneSize {
        case .expanded: return Self.panelSize
        case .collapsed: return Self.collapsedSize
        }
    }

    /// Resizes around the grip and the top edge, so the header strip stays where it is, or into the corner (or onto the
    /// edge) the pane sits against. A hidden pane changes at once.
    private func setPaneSize(_ newSize: PaneSize) {
        guard newSize != paneSize else { return }
        paneSize = newSize
        let animation: ResizeAnimation = panel.isVisible && GlassMotion.current == .animated
            ? .animated(Self.collapseAnimationDuration, .easeInEaseOut) : .immediate
        let size = currentSize
        let anchored = anchoredFrame(panel.frame, resizedTo: size)
        let target = NSRect(origin: clampedOrigin(anchored.origin, size: size), size: size)
        switch paneSize {
        case .collapsed:
            // Text and controls go first; the glass stops drawing once the pill has settled.
            applyLayout(for: .collapsed)
            resize(to: target, animation: animation) { [weak self] in self?.glass.activity = .still }
        case .expanded:
            glass.activity = .live
            resize(to: target, animation: animation) { [weak self] in self?.applyLayout(for: .expanded) }
        }
    }

    /// `frame` resized to `size`, kept against the screen edges it touches (a corner keeps both), else kept on its grip
    /// and top edge.
    private func anchoredFrame(_ frame: NSRect, resizedTo size: NSSize) -> NSRect {
        let area = (panel.screen ?? NSScreen.main)?.visibleFrame ?? frame
        let horizontal: HorizontalAnchor
        if frame.minX - area.minX <= Self.edgeSnapDistance {
            horizontal = .left
        } else if area.maxX - frame.maxX <= Self.edgeSnapDistance {
            horizontal = .right
        } else {
            horizontal = .center
        }
        let vertical: VerticalSide = frame.minY - area.minY <= Self.edgeSnapDistance ? .bottom : .top
        let x: CGFloat
        switch horizontal {
        case .left: x = frame.minX
        case .center: x = frame.midX - size.width / 2
        case .right: x = frame.maxX - size.width
        }
        let y: CGFloat
        switch vertical {
        case .top: y = frame.maxY - size.height
        case .bottom: y = frame.minY
        }
        return NSRect(origin: NSPoint(x: x, y: y), size: size)
    }

    private func applyLayout(for size: PaneSize) {
        let effect = panel.contentView as? NSVisualEffectView
        switch size {
        case .expanded:
            effect?.layer?.cornerRadius = GlassMetrics.cornerRadius
            effect?.maskImage = Self.expandedMask
            glass.setGripTopInset(Self.outerInset)
        case .collapsed:
            effect?.layer?.cornerRadius = Self.collapsedCornerRadius
            effect?.maskImage = Self.collapsedMask
            // The grip's hit area is taller than the pill, so it is centred on it rather than inset from the top.
            glass.setGripTopInset((Self.collapsedSize.height - GlassMetrics.gripHitHeight) / 2)
        }
        chrome.isHidden = size == .collapsed
        panel.invalidateShadow()
    }

    private func resize(to target: NSRect, animation: ResizeAnimation, completion: @escaping @MainActor () -> Void = {}) {
        frameSource = .program
        resizeGeneration += 1
        let generation = resizeGeneration
        let finish: @MainActor () -> Void = { [weak self] in
            guard let self, generation == self.resizeGeneration else { return }
            self.frameSource = .user
            self.saveOrigin()
            completion()
        }
        switch animation {
        case .immediate:
            panel.setFrame(target, display: true)
            finish()
        case .animated(let duration, let timing):
            NSAnimationContext.runAnimationGroup({ context in
                context.duration = duration
                context.timingFunction = CAMediaTimingFunction(name: timing)
                panel.animator().setFrame(target, display: true)
            }, completionHandler: {
                MainActor.assumeIsolated { finish() }
            })
        }
    }

    // MARK: Refresh

    private func refreshAll() {
        refreshHeader()
        refreshText()
        refreshStatus()
        refreshButtons()
        refreshRate()
    }

    private func refreshHeader() {
        var name = "cue-tip"
        if let id = playback.currentItemID, let item = store.item(id) {
            name = item.projectName ?? Self.label(for: item.source)
        }
        nameLabel.stringValue = name
        fallbackTag.isHidden = playback.spokenText?.origin != .fallbackStrip
        speechFallbackTag.stringValue = playback.fallback?.title ?? ""
        speechFallbackTag.toolTip = playback.fallback?.message
        speechFallbackTag.isHidden = playback.fallback == nil
    }

    /// Playback clears its text when an item finishes, stops or fails; the pane keeps showing the last text so a
    /// word can still be clicked (replays from there) and Space can replay it. A new item replaces it.
    private func refreshText() {
        guard let text = playback.spokenText?.text else { return }
        reader?.load(text: text)
    }

    private func refreshStatus() {
        defer { statusLabel.toolTip = statusLabel.stringValue }
        if let transientMessage {
            statusLabel.stringValue = transientMessage
            return
        }
        if case .failed(_, let message) = playback.status {
            statusLabel.stringValue = message
            return
        }
        // The play button already shows the state; why another voice is speaking is shown nowhere else.
        if let fallback = playback.fallback {
            statusLabel.stringValue = fallback.reason
            return
        }
        switch playback.status {
        case .failed: break
        case .idle: statusLabel.stringValue = Self.idleStatusText
        case .loading: statusLabel.stringValue = "Loading…"
        case .playing: statusLabel.stringValue = "Playing"
        case .paused: statusLabel.stringValue = "Paused"
        }
    }

    private func refreshButtons() {
        let isPlaying: Bool
        let hasCurrent = playback.currentItemID != nil
        switch playback.status {
        case .playing: isPlaying = true
        default: isPlaying = false
        }
        playPauseButton.image = Self.symbol(isPlaying ? "pause.fill" : "play.fill", "Play or pause")
        // From idle or failed, play replays the last item from its first word (a no-op if there is none).
        switch playback.status {
        case .loading: playPauseButton.isEnabled = false
        case .idle, .playing, .paused, .failed: playPauseButton.isEnabled = true
        }
        skipButton.isEnabled = hasCurrent
        stopButton.isEnabled = hasCurrent
        refreshPickerAvailability()
    }

    /// An item keeps the voice it started with, paused or not, so a pick would seem to do nothing until the next one.
    private func refreshPickerAvailability() {
        for popUp in [modelPopUp, voicePopUp] {
            switch playback.status {
            case .idle, .failed:
                popUp.isEnabled = true
                popUp.toolTip = nil
            case .loading, .playing, .paused:
                popUp.isEnabled = false
                popUp.toolTip = "Stop reading to change the model or voice."
            }
        }
    }

    private func refreshRate() {
        let rate = playback.rate
        rateLabel.stringValue = String(format: "%g×", rate)
        slowerButton.isEnabled = rate > PlaybackController.minRate
        fasterButton.isEnabled = rate < PlaybackController.maxRate
    }

    private static func label(for source: ItemSource) -> String {
        switch source {
        case .claudeCode: return "Claude Code"
        case .codex: return "Codex"
        case .selection: return "Selection"
        case .clipboard: return "Clipboard"
        case .paste: return "Pasted text"
        }
    }

    private static func symbol(_ name: String, _ description: String) -> NSImage? {
        NSImage(systemSymbolName: name, accessibilityDescription: description)
    }

    // MARK: Actions

    @objc private func playPauseClicked(_ sender: Any?) { playback.togglePlayPause() }
    @objc private func skipClicked(_ sender: Any?) { playback.skip() }
    @objc private func stopClicked(_ sender: Any?) { playback.stop() }
    @objc private func slowerClicked(_ sender: Any?) { playback.rate -= PlaybackController.rateStep }
    @objc private func fasterClicked(_ sender: Any?) { playback.rate += PlaybackController.rateStep }

    @objc private func voicePicked(_ sender: Any?) {
        // An item of the submenu sends this itself, and never becomes the pop-up's selected item.
        let item = sender as? NSMenuItem ?? voicePopUp.selectedItem
        if let voice = item?.representedObject as? SpeechVoice { playback.selectVoice(voice) }
    }

    @objc private func modelPicked(_ sender: Any?) {
        if let model = modelPopUp.selectedItem?.representedObject as? SpeechModel { playback.selectModel(model) }
    }

    private func refreshVoice() {
        let current = playback.voice
        Self.fill(modelPopUp, with: SpeechModel.allCases, selecting: current.model, title: \.displayName)
        let voices = current.pickerVoices
        // A pop-up can only show an item of its own menu, so the current voice is always listed there.
        Self.fill(voicePopUp, with: voices.filter { $0.placement == .top || $0 == current }, selecting: current,
                  title: \.displayName)
        addOtherVoices(voices.filter { $0.placement == .submenu }, current: current)
    }

    private func addOtherVoices(_ voices: [SpeechVoice], current: SpeechVoice) {
        guard !voices.isEmpty else { return }
        let submenu = NSMenu()
        for voice in voices {
            let item = NSMenuItem(title: voice.displayName, action: #selector(voicePicked), keyEquivalent: "")
            item.target = self
            item.representedObject = voice
            item.state = voice == current ? .on : .off
            submenu.addItem(item)
        }
        let parent = NSMenuItem(title: "Other Voices", action: nil, keyEquivalent: "")
        parent.submenu = submenu
        voicePopUp.menu?.addItem(.separator())
        voicePopUp.menu?.addItem(parent)
    }

    /// Items are added through the menu: `addItem(withTitle:)` would drop an earlier item with the same title.
    private static func fill<Choice: Equatable>(
        _ popUp: NSPopUpButton, with choices: [Choice], selecting selection: Choice, title: (Choice) -> String
    ) {
        popUp.removeAllItems()
        for choice in choices {
            let item = NSMenuItem(title: title(choice), action: nil, keyEquivalent: "")
            item.representedObject = choice
            popUp.menu?.addItem(item)
        }
        popUp.selectItem(at: choices.firstIndex(of: selection) ?? 0)
    }

    // MARK: Panel construction

    private func configurePanel() {
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.hidesOnDeactivate = false
        panel.isMovableByWindowBackground = false
        panel.becomesKeyOnlyIfNeeded = true
        panel.isReleasedWhenClosed = false
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.delegate = self
    }

    private func buildContent() {
        let effect = NSVisualEffectView(frame: NSRect(origin: .zero, size: Self.panelSize))
        effect.material = .hudWindow
        effect.blendingMode = .behindWindow
        effect.state = .active
        effect.wantsLayer = true
        effect.layer?.cornerCurve = .continuous
        effect.layer?.masksToBounds = true
        effect.appearance = NSAppearance(named: .vibrantDark)
        panel.contentView = effect

        nameLabel.font = .systemFont(ofSize: 12, weight: .semibold)
        nameLabel.textColor = .secondaryLabelColor
        nameLabel.lineBreakMode = .byTruncatingTail
        nameLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        fallbackTag.font = .systemFont(ofSize: 10, weight: .medium)
        fallbackTag.textColor = .secondaryLabelColor
        fallbackTag.isHidden = true

        speechFallbackTag.font = .systemFont(ofSize: 10, weight: .medium)
        speechFallbackTag.textColor = .systemOrange
        speechFallbackTag.isHidden = true

        statusLabel.font = .systemFont(ofSize: 11)
        statusLabel.textColor = .secondaryLabelColor
        statusLabel.lineBreakMode = .byTruncatingTail
        statusLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        statusLabel.setContentHuggingPriority(.defaultLow, for: .horizontal)

        rateLabel.font = .monospacedDigitSystemFont(ofSize: 11, weight: .medium)
        rateLabel.alignment = .center
        rateLabel.widthAnchor.constraint(equalToConstant: 44).isActive = true

        // Reading text: not selectable or editable, so a drag over it wipes the glass instead of selecting.
        textView.isEditable = false
        textView.isSelectable = false
        textView.isRichText = true
        textView.drawsBackground = false
        // Keeps the first and last lines clear of the edge fades when the scroll is pinned.
        textView.textContainerInset = NSSize(width: 0, height: ReadingScrollView.bottomFade)
        textView.textContainer?.lineFragmentPadding = 0
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.autoresizingMask = [.width]
        textView.textContainer?.widthTracksTextView = true
        textView.textContainer?.size = NSSize(width: Self.panelSize.width, height: CGFloat.greatestFiniteMagnitude)
        textView.minSize = .zero
        textView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        textView.setAccessibilityLabel("Spoken text")

        let scroll = textScroll
        scroll.documentView = textView
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = false
        scroll.hasHorizontalScroller = false
        scroll.borderType = .noBorder
        scroll.verticalScrollElasticity = .none
        scroll.contentView.drawsBackground = false
        scroll.contentView.wantsLayer = true
        scroll.contentView.shadow = ReadingTextStyle.ambientShadow()
        scroll.translatesAutoresizingMaskIntoConstraints = false

        configure(playPauseButton, symbol: "play.fill", description: "Play or pause", action: #selector(playPauseClicked))
        configure(skipButton, symbol: "forward.end.fill", description: "Skip and mark played", action: #selector(skipClicked))
        configure(stopButton, symbol: "stop.fill", description: "Stop", action: #selector(stopClicked))
        configure(slowerButton, symbol: "minus", description: "Slower", action: #selector(slowerClicked))
        configure(fasterButton, symbol: "plus", description: "Faster", action: #selector(fasterClicked))

        configure(modelPopUp, label: "Speech model", action: #selector(modelPicked))
        configure(voicePopUp, label: "Voice", action: #selector(voicePicked))
        // Names from a provider can be long.
        voicePopUp.widthAnchor.constraint(lessThanOrEqualToConstant: 150).isActive = true
        refreshVoice()

        let tagRow = NSStackView(views: [nameLabel, fallbackTag, speechFallbackTag])
        tagRow.orientation = .horizontal
        tagRow.spacing = 8
        let controls = NSStackView(views: [playPauseButton, skipButton, stopButton, statusLabel, slowerButton, rateLabel, fasterButton, voicePopUp])
        controls.orientation = .horizontal
        controls.distribution = .fill
        controls.spacing = 6
        controls.setCustomSpacing(12, after: stopButton)
        controls.setCustomSpacing(12, after: statusLabel)
        controls.setCustomSpacing(10, after: fasterButton)

        tagRow.translatesAutoresizingMaskIntoConstraints = false
        controls.translatesAutoresizingMaskIntoConstraints = false
        glass.install(in: effect, textBand: scroll, gripTopInset: Self.outerInset)
        // Fixed at the open size and kept on the grip, so the collapsing pane clips it rather than squeezing it.
        chrome.translatesAutoresizingMaskIntoConstraints = false
        effect.addSubview(chrome)
        chrome.addSubview(scroll)
        chrome.addSubview(tagRow)
        chrome.addSubview(controls)
        modelPopUp.translatesAutoresizingMaskIntoConstraints = false
        chrome.addSubview(modelPopUp)
        let content = NSLayoutGuide()
        chrome.addLayoutGuide(content)
        chrome.addLayoutGuide(headerGuide)
        NSLayoutConstraint.activate([
            chrome.widthAnchor.constraint(equalToConstant: Self.panelSize.width),
            chrome.heightAnchor.constraint(equalToConstant: Self.panelSize.height),
            chrome.topAnchor.constraint(equalTo: effect.topAnchor),
            chrome.centerXAnchor.constraint(equalTo: effect.centerXAnchor),
            content.leadingAnchor.constraint(equalTo: chrome.leadingAnchor, constant: Self.outerInset),
            content.trailingAnchor.constraint(equalTo: chrome.trailingAnchor, constant: -Self.outerInset),
            content.topAnchor.constraint(equalTo: chrome.topAnchor, constant: Self.outerInset),
            content.bottomAnchor.constraint(equalTo: chrome.bottomAnchor, constant: -Self.outerInset),
            headerGuide.leadingAnchor.constraint(equalTo: chrome.leadingAnchor),
            headerGuide.trailingAnchor.constraint(equalTo: chrome.trailingAnchor),
            headerGuide.topAnchor.constraint(equalTo: chrome.topAnchor),
            headerGuide.bottomAnchor.constraint(equalTo: scroll.topAnchor),
            scroll.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            scroll.topAnchor.constraint(equalTo: content.topAnchor, constant: Self.headerHeight + Self.rowSpacing),
            scroll.bottomAnchor.constraint(equalTo: controls.topAnchor, constant: -Self.rowSpacing),
            // Header sits in the strip above the text box, left of the drag grip.
            tagRow.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            tagRow.trailingAnchor.constraint(lessThanOrEqualTo: chrome.centerXAnchor, constant: -GlassMetrics.gripHitWidth / 2 - 8),
            tagRow.centerYAnchor.constraint(equalTo: content.topAnchor, constant: Self.headerHeight / 2),
            // The model selector sits above the text, right of the grip.
            modelPopUp.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            modelPopUp.leadingAnchor.constraint(greaterThanOrEqualTo: chrome.centerXAnchor, constant: GlassMetrics.gripHitWidth / 2 + 8),
            modelPopUp.centerYAnchor.constraint(equalTo: tagRow.centerYAnchor),
            controls.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            controls.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            controls.bottomAnchor.constraint(equalTo: content.bottomAnchor),
            controls.heightAnchor.constraint(equalToConstant: Self.barHeight),
        ])
        applyLayout(for: .expanded)
    }

    /// Hooks the reading pane into the glass: per-frame text and geometry, and click-to-seek.
    private func installReader() {
        guard let effect = panel.contentView else { return }
        let reader = ReadingPaneDriver(
            playback: playback, settingsStore: glass.settingsStore, textView: textView, scrollView: textScroll, paneView: effect
        )
        self.reader = reader
        glass.readingProvider = { [weak reader] dt in reader?.glassTick(dt: dt) ?? .none }
        glass.onClick = { [weak reader] point in reader?.click(at: point) }
    }

    /// Stretchable rounded-rect mask so the behind-window blur (and the panel shadow) follow the corners.
    private static func roundedMask(radius: CGFloat) -> NSImage {
        let edge = radius * 2 + 1
        let image = NSImage(size: NSSize(width: edge, height: edge), flipped: false) { rect in
            NSColor.black.setFill()
            NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius).fill()
            return true
        }
        image.capInsets = NSEdgeInsets(top: radius, left: radius, bottom: radius, right: radius)
        image.resizingMode = .stretch
        return image
    }

    private func configure(_ popUp: NSPopUpButton, label: String, action: Selector) {
        popUp.controlSize = .small
        popUp.font = .systemFont(ofSize: 11)
        popUp.isBordered = false
        popUp.setAccessibilityLabel(label)
        popUp.target = self
        popUp.action = action
    }

    private func configure(_ button: NSButton, symbol: String, description: String, action: Selector) {
        button.image = Self.symbol(symbol, description)
        button.bezelStyle = .texturedRounded
        button.isBordered = false
        button.imagePosition = .imageOnly
        button.target = self
        button.action = action
        button.setContentHuggingPriority(.required, for: .horizontal)
        button.widthAnchor.constraint(equalToConstant: 24).isActive = true
    }

    // MARK: Flick to a corner

    /// A trackpad flick (a scroll gesture that ends in momentum) sends the pane to the screen corner in that direction:
    /// sideways flips left/right, up/down flips top/bottom, keeping the other side. Over the reading text only sideways
    /// flicks count, since up/down there scrolls the text. Mouse wheels (no gesture phase) never move the pane.
    private func trackFlick(_ event: NSEvent) {
        flickLog.debug("scroll phase=\(event.phase.rawValue) momentum=\(event.momentumPhase.rawValue) dx=\(event.scrollingDeltaX) dy=\(event.scrollingDeltaY) precise=\(event.hasPreciseScrollingDeltas)")
        if event.phase.contains(.began) {
            let inText = textScroll.bounds.contains(textScroll.convert(event.locationInWindow, from: nil))
            flickState = .tracking(inText ? .readingText : .chrome)
            flickTravel = .zero
        }
        guard case .tracking(let region) = flickState else {
            if event.momentumPhase.contains(.ended) || event.momentumPhase.contains(.cancelled) { flickState = .idle }
            return
        }
        // Normalised to finger direction: +x right, +y down.
        let sign: CGFloat = event.isDirectionInvertedFromDevice ? 1 : -1
        flickTravel.dx += event.scrollingDeltaX * sign
        flickTravel.dy += event.scrollingDeltaY * sign
        if event.phase.contains(.cancelled) {
            flickState = .idle
            return
        }
        guard event.momentumPhase.contains(.began) else { return }
        flickState = .spent
        let axis: FlickAxis = abs(flickTravel.dx) >= abs(flickTravel.dy) ? .horizontal : .vertical
        let travel = axis == .horizontal ? flickTravel.dx : flickTravel.dy
        flickLog.debug("flick candidate axis=\(String(describing: axis)) travel=\(travel) region=\(String(describing: region))")
        guard abs(travel) >= Self.flickMinTravel else { return }
        if axis == .vertical, region == .readingText { return }
        flick(axis: axis, direction: travel > 0 ? .forward : .backward)
    }

    private enum FlickDirection { case forward, backward }

    private func flick(axis: FlickAxis, direction: FlickDirection) {
        guard let screen = panel.screen ?? NSScreen.main else { return }
        let area = screen.visibleFrame
        let frame = panel.frame
        var horizontal: HorizontalSide = frame.midX < area.midX ? .left : .right
        var vertical: VerticalSide = frame.midY > area.midY ? .top : .bottom
        switch (axis, direction) {
        case (.horizontal, .forward): horizontal = .right
        case (.horizontal, .backward): horizontal = .left
        case (.vertical, .forward): vertical = .bottom
        case (.vertical, .backward): vertical = .top
        }
        let x: CGFloat
        switch horizontal {
        case .left: x = area.minX + Self.cornerMargin
        case .right: x = area.maxX - Self.cornerMargin - frame.width
        }
        let y: CGFloat
        switch vertical {
        case .top: y = area.maxY - Self.cornerMargin - frame.height
        case .bottom: y = area.minY + Self.cornerMargin
        }
        let target = clampedOrigin(NSPoint(x: x, y: y), size: frame.size)
        flickLog.debug("flick move from=\(NSStringFromPoint(frame.origin)) to=\(NSStringFromPoint(target))")
        guard target != frame.origin else { return }
        resize(to: NSRect(origin: target, size: frame.size), animation: .animated(Self.flickAnimationDuration, .easeOut))
    }

    // MARK: Frame persistence

    func windowDidMove(_ notification: Notification) {
        guard frameSource == .user else { return }
        saveOrigin()
    }

    /// Saved as the open pane's origin (anchored as it would open), since the pane opens expanded at launch.
    private func saveOrigin() {
        let origin = anchoredFrame(panel.frame, resizedTo: Self.panelSize).origin
        UserDefaults.standard.set(NSStringFromPoint(origin), forKey: Self.originDefaultsKey)
    }

    private func setOrigin(_ origin: NSPoint) {
        frameSource = .program
        panel.setFrameOrigin(origin)
        frameSource = .user
    }

    private func placeInitialFrame() {
        if let saved = UserDefaults.standard.string(forKey: Self.originDefaultsKey) {
            setOrigin(clampedOrigin(NSPointFromString(saved), size: Self.panelSize))
        } else {
            setOrigin(defaultOrigin())
        }
    }

    private func reclampFrame() {
        setOrigin(clampedOrigin(panel.frame.origin, size: currentSize))
    }

    private func defaultOrigin() -> NSPoint {
        let area = (NSScreen.main ?? NSScreen.screens.first)?.visibleFrame ?? NSRect(x: 100, y: 100, width: 800, height: 600)
        return NSPoint(
            x: area.midX - Self.panelSize.width / 2,
            y: area.maxY - Self.defaultTopInset - Self.panelSize.height
        )
    }

    /// Keeps the frame on a visible screen; falls back to the default position if no screen shows it.
    private func clampedOrigin(_ origin: NSPoint, size: NSSize) -> NSPoint {
        let frame = NSRect(origin: origin, size: size)
        guard let screen = NSScreen.screens.first(where: { $0.visibleFrame.intersects(frame) }) else {
            let open = defaultOrigin()
            return NSPoint(x: open.x + (Self.panelSize.width - size.width) / 2, y: open.y + Self.panelSize.height - size.height)
        }
        let area = screen.visibleFrame
        let x = min(max(origin.x, area.minX), max(area.minX, area.maxX - frame.width))
        let y = min(max(origin.y, area.minY), max(area.minY, area.maxY - frame.height))
        return NSPoint(x: x, y: y)
    }
}
