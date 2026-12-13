import AppKit

/// The rainy glass of one response card: the reading pane's shader and tuning, at card size.
/// A waiting card is fogged like the idle pane; expanding it clears the fog, as hovering the pane does.
/// A card draws only while its fog changes (opening, closing, a new look), then holds a still frame.
@MainActor
final class CardGlass {
    /// Up to six cards render at once, so they draw at half the pane's rate.
    private static let framesPerSecond = 30
    /// Cards start at different points of the rain, so a stack does not show the same drops six times.
    /// How long a card keeps drawing before it freezes: enough for the slide and for a first frame to land.
    private static let minimumRun: Float = 0.8
    private static let startTimes: Range<Double> = 0..<600

    let view: RainGlassView
    var hover: GlassHover = .outside {
        didSet { if hover != oldValue { wake() } }
    }
    /// The text's rect in the card (points, y-up). Beads stay sparse there.
    var textBand: CGRect = .zero

    private let settingsStore: GlassSettingsStore
    private let cornerRadius: CGFloat
    private var fog: GlassFog
    private var motion = GlassMotion.current
    private var transparency = GlassTransparency.current
    private var accessibilityObserver: NSObjectProtocol?
    private var settingsToken: ObservationToken?
    /// Seconds drawn since the last wake.
    private var runTime: Float = 0

    /// `nil` without Metal; the card then keeps its plain tinted blur.
    init?(settingsStore: GlassSettingsStore, cornerRadius: CGFloat) {
        guard let view = RainGlassView(glassFrame: .zero, framesPerSecond: Self.framesPerSecond,
                                       startTime: .random(in: Self.startTimes)) else { return nil }
        self.view = view
        self.settingsStore = settingsStore
        self.cornerRadius = cornerRadius
        fog = GlassFog(condensation: settingsStore.settings.condensation, phase: .pausedOrIdle, hover: .outside)
        view.renderer.frameInputProvider = { [weak self] dt in self?.nextFrameInput(dt: dt) }
        view.onFrameStale = { [weak self] in self?.wake() }
        settingsToken = settingsStore.addObserver { [weak self] _ in self?.wake() }
        accessibilityObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.motion = .current
                self?.transparency = .current
                self?.wake()
            }
        }
    }

    deinit {
        if let accessibilityObserver { NSWorkspace.shared.notificationCenter.removeObserver(accessibilityObserver) }
    }

    private func wake() {
        runTime = 0
        view.animation = .running
    }

    /// Freezes the card on the frame being drawn once its fog has settled, open or tucked.
    private func freezeIfAtRest(dt: Float, condensation: Float) {
        runTime += dt
        guard runTime >= Self.minimumRun,
              fog.isSettled(condensation: condensation, phase: .pausedOrIdle, hover: hover) else { return }
        view.animation = .frozen
    }

    private func nextFrameInput(dt: Float) -> GlassFrameInput {
        let settings = settingsStore.settings
        fog.advance(dt: dt, condensation: settings.condensation, phase: .pausedOrIdle, hover: hover)
        freezeIfAtRest(dt: dt, condensation: settings.condensation)
        return GlassFrameInput(settings: settings, cornerRadius: cornerRadius, fog: fog.level, motion: motion,
                               transparency: transparency, textBand: textBand, brush: .idle, reading: nil)
    }
}
