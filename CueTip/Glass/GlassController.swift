import AppKit

/// Owns the rainy-glass layer of the floating reading pane: the Metal view, the drag grip, the
/// tuning settings and panel, and the wipe gesture. FloatingBarController only installs it
/// and forwards left-mouse events; text, queue and playback logic are untouched.
@MainActor
final class GlassController {
    private enum WipeGesture {
        case idle
        case excluded
        case pending(start: CGPoint)
        case wiping(last: CGPoint)
    }

    enum HitKind { case control, grip, glass }
    /// `.live` animates every frame. `.still` draws one frame, then freezes until the glass's size, scale or visibility
    /// changes, when it draws one more.
    enum Activity { case live, still }

    let settingsStore: GlassSettingsStore

    /// Reading pane hook, called once per rendered frame with the frame's dt (seconds, clamped
    /// to <= 0.1). nil = no reading features: the glass renders exactly as in phase 1.
    var readingProvider: ((TimeInterval) -> GlassReadingInput)?
    /// A left click on the glass that never turned into a wipe drag (mouse-up while the gesture
    /// was still pending). The point is in glass-view coordinates (points, y-up).
    var onClick: ((NSPoint) -> Void)?

    private var hover: GlassHover = .outside
    private var phase: GlassPlaybackPhase
    private var motion: GlassMotion
    private var transparency: GlassTransparency
    private var fog: GlassFog
    private var pendingStroke: GlassBrushStroke = .idle
    private var wipe: WipeGesture = .idle

    private weak var effect: NSVisualEffectView?
    private var gripTop: NSLayoutConstraint?
    var activity: Activity = .live {
        didSet { glassView?.animation = .running }
    }
    private weak var textBandView: NSView?
    private weak var glassView: RainGlassView?
    private let grip = GripView()
    private lazy var tuningPanel = GlassTuningPanel(store: settingsStore)
    private var playbackToken: ObservationToken?
    private var accessibilityObserver: NSObjectProtocol?

    init(playback: PlaybackController) {
        settingsStore = GlassSettingsStore()
        phase = GlassPlaybackPhase(playback.status)
        motion = .current
        transparency = .current
        fog = GlassFog(condensation: settingsStore.settings.condensation, phase: phase, hover: .outside)
        playbackToken = playback.addObserver { [weak self] event in
            if case .statusChanged(let status) = event { self?.phase = GlassPlaybackPhase(status) }
        }
        accessibilityObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.refreshAccessibility() }
        }
    }

    deinit {
        if let accessibilityObserver { NSWorkspace.shared.notificationCenter.removeObserver(accessibilityObserver) }
    }

    // MARK: Installation

    /// Call before the content column is added, so the glass and grip sit below it.
    func install(in effect: NSVisualEffectView, textBand: NSView, gripTopInset: CGFloat) {
        self.effect = effect
        textBandView = textBand

        effect.addSubview(grip, positioned: .below, relativeTo: nil)
        let gripTop = grip.topAnchor.constraint(equalTo: effect.topAnchor, constant: gripTopInset)
        self.gripTop = gripTop
        NSLayoutConstraint.activate([
            gripTop,
            grip.heightAnchor.constraint(equalToConstant: GlassMetrics.gripHitHeight),
            grip.widthAnchor.constraint(equalToConstant: GlassMetrics.gripHitWidth),
            grip.centerXAnchor.constraint(equalTo: effect.centerXAnchor),
        ])

        // If Metal is unavailable only the grip is installed; the plain blur is the fallback.
        if let view = RainGlassView(glassFrame: effect.bounds) {
            effect.addSubview(view, positioned: .below, relativeTo: nil)
            view.onHoverChange = { [weak self] in self?.hover = $0 }
            view.onFrameStale = { [weak view] in view?.animation = .running }
            view.renderer.frameInputProvider = { [weak self] dt in self?.nextFrameInput(dt: dt) }
            glassView = view
        }
    }

    /// Distance from the top of the glass to the top of the grip's hit area.
    func setGripTopInset(_ inset: CGFloat) {
        gripTop?.constant = inset
    }

    func toggleTuningPanel() {
        tuningPanel.toggle()
    }

    func showTuningPanel() {
        tuningPanel.show()
    }

    func teardown() {
        playbackToken?.cancel()
        playbackToken = nil
        if let accessibilityObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(accessibilityObserver)
            self.accessibilityObserver = nil
        }
        glassView?.isPaused = true
    }

    // MARK: Per-frame input

    private func nextFrameInput(dt: Float) -> GlassFrameInput? {
        // Still glass freezes on the frame being drawn now.
        if activity == .still { glassView?.animation = .frozen }
        fog.advance(dt: dt, condensation: settingsStore.settings.condensation, phase: phase, hover: hover)
        let brush = pendingStroke
        pendingStroke = .idle
        let reading = readingProvider?(TimeInterval(dt))
        return GlassFrameInput(
            settings: settingsStore.settings,
            cornerRadius: effect?.layer?.cornerRadius ?? GlassMetrics.cornerRadius,
            fog: fog.level,
            motion: motion,
            transparency: transparency,
            textBand: currentTextBand(),
            brush: brush,
            reading: reading
        )
    }

    /// The scroll view's rect in pane space, re-read every frame so layout changes are picked up.
    private func currentTextBand() -> CGRect {
        guard let textBandView, let glassView else { return .zero }
        return textBandView.convert(textBandView.bounds, to: glassView)
    }

    // MARK: Accessibility

    private func refreshAccessibility() {
        motion = .current
        transparency = .current
    }

    // MARK: Wipe gesture

    /// Receives leftMouseDown/Dragged/Up from the panel before normal dispatch.
    func handleForwarded(event: NSEvent) {
        // The glass view fills the effect view, so without Metal the effect view gives the same coordinates and
        // clicks still reach onClick (strokes are then ignored: nothing renders them).
        guard let space: NSView = glassView ?? effect else { return }
        let point = space.convert(event.locationInWindow, from: nil)
        switch event.type {
        case .leftMouseDown:
            switch hitKind(for: event) {
            case .control, .grip: wipe = .excluded
            case .glass: wipe = .pending(start: point)
            }
        case .leftMouseDragged:
            switch wipe {
            case .pending(let start):
                guard hypot(point.x - start.x, point.y - start.y) >= GlassMetrics.wipeStartDistance else { return }
                wipe = .wiping(last: point)
                addStroke(from: start, to: point)
            case .wiping(let last):
                addStroke(from: last, to: point)
                wipe = .wiping(last: point)
            case .idle, .excluded:
                break
            }
        case .leftMouseUp:
            let gesture = wipe
            wipe = .idle
            if case .pending = gesture { onClick?(point) }
        default:
            break
        }
    }

    /// Buttons, scrollers and the grip act on clicks; everything else (labels, text) is glass.
    func hitKind(for event: NSEvent) -> HitKind {
        guard let effect else { return .glass }
        let point = effect.superview?.convert(event.locationInWindow, from: nil) ?? event.locationInWindow
        var view = effect.hitTest(point)
        while let current = view {
            if current is GripView { return .grip }
            if current is NSButton || current is NSScroller { return .control }
            view = current.superview
        }
        return .glass
    }

    private func addStroke(from start: CGPoint, to end: CGPoint) {
        switch pendingStroke {
        case .idle: pendingStroke = .segment(from: start, to: end)
        case .segment(let from, _): pendingStroke = .segment(from: from, to: end)
        }
    }
}
