import AppKit

enum FloatingBarReason: Equatable { case playback, hotkey, relaunch }
enum FloatingBarVisibility: Equatable { case hidden, visible(FloatingBarReason) }

/// Non-activating, always-on-top panel. It never becomes key or main, and nothing here activates the app.
private final class FloatingBarPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

/// "voices-in-my-head": shows the spoken text with the current word highlighted, plus transport and speed controls.
@MainActor
final class FloatingBarController: NSObject, NSWindowDelegate {
    private static let originDefaultsKey = "floatingBarOrigin"
    private static let panelSize = NSSize(width: 560, height: 132)
    private static let defaultTopInset: CGFloat = 80
    private static let messageLifetime: TimeInterval = 4
    private static let idleStatusText = "Nothing playing"

    private enum FrameSource { case program, user }

    private let playback: PlaybackController
    private let store: QueueStore
    private let panel: FloatingBarPanel

    private let nameLabel = NSTextField(labelWithString: "cue-tip")
    private let fallbackTag = NSTextField(labelWithString: "fallback")
    private let statusLabel = NSTextField(labelWithString: FloatingBarController.idleStatusText)
    private let textView = NSTextView(usingTextLayoutManager: false)
    private let playPauseButton = NSButton()
    private let skipButton = NSButton()
    private let stopButton = NSButton()
    private let slowerButton = NSButton()
    private let fasterButton = NSButton()
    private let rateLabel = NSTextField(labelWithString: "1×")

    private(set) var visibility: FloatingBarVisibility = .hidden
    private var frameSource: FrameSource = .user
    private var transientMessage: String?
    private var messageTask: Task<Void, Never>?
    private var failureHideTask: Task<Void, Never>?
    private var playbackToken: ObservationToken?
    private var screenObserver: NSObjectProtocol?

    init(playback: PlaybackController, store: QueueStore) {
        self.playback = playback
        self.store = store
        panel = FloatingBarPanel(
            contentRect: NSRect(origin: .zero, size: Self.panelSize),
            styleMask: [.nonactivatingPanel, .titled, .fullSizeContentView, .utilityWindow],
            backing: .buffered,
            defer: true
        )
        super.init()
        configurePanel()
        buildContent()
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

    // MARK: Visibility

    func show(reason: FloatingBarReason) {
        switch visibility {
        case .hidden:
            visibility = .visible(reason)
            reclampFrame()
            panel.orderFrontRegardless()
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
                show(reason: .playback)
            case .idle:
                cancelFailureHide()
                if visibility == .visible(.playback) { hide() }
            case .failed:
                // Keep the bar up long enough to read the error (refreshStatus shows the failure message),
                // even when playback was hotkey-triggered with no window open.
                show(reason: .playback)
                scheduleFailureHide()
            case .paused:
                break
            }
            refreshAll()
        case .textChanged:
            refreshText()
            refreshHeader()
        case .wordChanged(let range):
            highlight(range)
        case .rateChanged:
            refreshRate()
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
    }

    private func refreshText() {
        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 14),
            .foregroundColor: NSColor.labelColor,
        ]
        textView.textStorage?.setAttributedString(NSAttributedString(string: playback.spokenText?.text ?? "", attributes: attributes))
        textView.scrollToBeginningOfDocument(nil)
        highlight(playback.currentWordRange)
    }

    private func refreshStatus() {
        if let transientMessage {
            statusLabel.stringValue = transientMessage
            return
        }
        switch playback.status {
        case .idle: statusLabel.stringValue = Self.idleStatusText
        case .loading: statusLabel.stringValue = "Loading…"
        case .playing: statusLabel.stringValue = "Playing"
        case .paused: statusLabel.stringValue = "Paused"
        case .failed(_, let message): statusLabel.stringValue = message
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
        switch playback.status {
        case .playing, .paused: playPauseButton.isEnabled = true
        default: playPauseButton.isEnabled = false
        }
        skipButton.isEnabled = hasCurrent
        stopButton.isEnabled = hasCurrent
    }

    private func refreshRate() {
        let rate = playback.rate
        rateLabel.stringValue = String(format: "%g×", rate)
        slowerButton.isEnabled = rate > PlaybackController.minRate
        fasterButton.isEnabled = rate < PlaybackController.maxRate
    }

    private func highlight(_ range: NSRange?) {
        guard let layoutManager = textView.layoutManager, let storage = textView.textStorage else { return }
        let full = NSRange(location: 0, length: storage.length)
        layoutManager.removeTemporaryAttribute(.backgroundColor, forCharacterRange: full)
        guard let range, NSMaxRange(range) <= storage.length else { return }
        layoutManager.addTemporaryAttribute(
            .backgroundColor, value: NSColor.controlAccentColor.withAlphaComponent(0.45), forCharacterRange: range
        )
        textView.scrollRangeToVisible(range)
    }

    private static func label(for source: ItemSource) -> String {
        switch source {
        case .claudeCode: return "Claude Code"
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

    // MARK: Panel construction

    private func configurePanel() {
        panel.titleVisibility = .hidden
        panel.titlebarAppearsTransparent = true
        panel.standardWindowButton(.closeButton)?.isHidden = true
        panel.standardWindowButton(.miniaturizeButton)?.isHidden = true
        panel.standardWindowButton(.zoomButton)?.isHidden = true
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.hidesOnDeactivate = false
        panel.isMovableByWindowBackground = true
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
        effect.layer?.cornerRadius = 12
        effect.layer?.masksToBounds = true
        panel.contentView = effect

        nameLabel.font = .systemFont(ofSize: 12, weight: .semibold)
        nameLabel.textColor = .secondaryLabelColor
        nameLabel.lineBreakMode = .byTruncatingTail
        nameLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        fallbackTag.font = .systemFont(ofSize: 10, weight: .medium)
        fallbackTag.textColor = .secondaryLabelColor
        fallbackTag.isHidden = true

        statusLabel.font = .systemFont(ofSize: 11)
        statusLabel.textColor = .secondaryLabelColor
        statusLabel.lineBreakMode = .byTruncatingTail
        statusLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        statusLabel.setContentHuggingPriority(.defaultLow, for: .horizontal)

        rateLabel.font = .monospacedDigitSystemFont(ofSize: 11, weight: .medium)
        rateLabel.alignment = .center
        rateLabel.widthAnchor.constraint(equalToConstant: 44).isActive = true

        textView.isEditable = false
        textView.isSelectable = false
        textView.drawsBackground = false
        textView.textContainerInset = NSSize(width: 2, height: 2)
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.autoresizingMask = [.width]
        textView.textContainer?.widthTracksTextView = true

        let scroll = NSScrollView()
        scroll.documentView = textView
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.borderType = .noBorder

        configure(playPauseButton, symbol: "play.fill", description: "Play or pause", action: #selector(playPauseClicked))
        configure(skipButton, symbol: "forward.end.fill", description: "Skip and mark played", action: #selector(skipClicked))
        configure(stopButton, symbol: "stop.fill", description: "Stop", action: #selector(stopClicked))
        configure(slowerButton, symbol: "minus", description: "Slower", action: #selector(slowerClicked))
        configure(fasterButton, symbol: "plus", description: "Faster", action: #selector(fasterClicked))

        let tagRow = NSStackView(views: [nameLabel, fallbackTag])
        tagRow.orientation = .horizontal
        tagRow.spacing = 8
        let controls = NSStackView(views: [playPauseButton, skipButton, stopButton, statusLabel, slowerButton, rateLabel, fasterButton])
        controls.orientation = .horizontal
        controls.spacing = 6
        controls.setCustomSpacing(12, after: stopButton)
        controls.setCustomSpacing(12, after: statusLabel)

        let column = NSStackView(views: [tagRow, scroll, controls])
        column.orientation = .vertical
        column.alignment = .leading
        column.spacing = 6
        column.translatesAutoresizingMaskIntoConstraints = false
        effect.addSubview(column)
        NSLayoutConstraint.activate([
            column.leadingAnchor.constraint(equalTo: effect.leadingAnchor, constant: 14),
            column.trailingAnchor.constraint(equalTo: effect.trailingAnchor, constant: -14),
            column.topAnchor.constraint(equalTo: effect.topAnchor, constant: 20),
            column.bottomAnchor.constraint(equalTo: effect.bottomAnchor, constant: -10),
            scroll.widthAnchor.constraint(equalTo: column.widthAnchor),
            controls.widthAnchor.constraint(equalTo: column.widthAnchor),
        ])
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

    // MARK: Frame persistence

    func windowDidMove(_ notification: Notification) {
        guard frameSource == .user else { return }
        UserDefaults.standard.set(NSStringFromPoint(panel.frame.origin), forKey: Self.originDefaultsKey)
    }

    private func setOrigin(_ origin: NSPoint) {
        frameSource = .program
        panel.setFrameOrigin(origin)
        frameSource = .user
    }

    private func placeInitialFrame() {
        if let saved = UserDefaults.standard.string(forKey: Self.originDefaultsKey) {
            setOrigin(clampedOrigin(NSPointFromString(saved)))
        } else {
            setOrigin(defaultOrigin())
        }
    }

    private func reclampFrame() {
        setOrigin(clampedOrigin(panel.frame.origin))
    }

    private func defaultOrigin() -> NSPoint {
        let area = (NSScreen.main ?? NSScreen.screens.first)?.visibleFrame ?? NSRect(x: 100, y: 100, width: 800, height: 600)
        return NSPoint(
            x: area.midX - Self.panelSize.width / 2,
            y: area.maxY - Self.defaultTopInset - Self.panelSize.height
        )
    }

    /// Keeps the frame on a visible screen; falls back to the default position if no screen shows it.
    private func clampedOrigin(_ origin: NSPoint) -> NSPoint {
        let frame = NSRect(origin: origin, size: Self.panelSize)
        guard let screen = NSScreen.screens.first(where: { $0.visibleFrame.intersects(frame) }) else {
            return defaultOrigin()
        }
        let area = screen.visibleFrame
        let x = min(max(origin.x, area.minX), max(area.minX, area.maxX - frame.width))
        let y = min(max(origin.y, area.minY), max(area.minY, area.maxY - frame.height))
        return NSPoint(x: x, y: y)
    }
}
