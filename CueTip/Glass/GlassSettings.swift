import Combine
import Foundation

enum GlassParameter: CaseIterable {
    case rain, dropSize, condensation, rebeadSeconds, beadDarkness, runningDropFrequency
    case frost, tint, hazeBrightness, hazeWarmth, surfaceGrain, edgeSheen
    case textSize, upcomingOpacity, glowStrength, wiperArc, wiperLead
    // Notifications (phase 3): not shader inputs
    case peekWidth, cardWidth

    enum Group: CaseIterable {
        case glass, background, readingPane, notifications

        var title: String {
            switch self {
            case .glass: return "Glass"
            case .background: return "Background"
            case .readingPane: return "Reading pane"
            case .notifications: return "Notifications"
            }
        }
    }

    var group: Group {
        switch self {
        case .rain, .dropSize, .condensation, .rebeadSeconds, .beadDarkness, .runningDropFrequency: return .glass
        case .frost, .tint, .hazeBrightness, .hazeWarmth, .surfaceGrain, .edgeSheen: return .background
        case .textSize, .upcomingOpacity, .glowStrength, .wiperArc, .wiperLead: return .readingPane
        case .peekWidth, .cardWidth: return .notifications
        }
    }

    var title: String {
        switch self {
        case .rain: return "Rain"
        case .dropSize: return "Drop size"
        case .condensation: return "Condensation"
        case .frost: return "Frost"
        case .tint: return "Backdrop dimming"
        case .hazeBrightness: return "Haze brightness"
        case .hazeWarmth: return "Haze warmth"
        case .surfaceGrain: return "Surface grain"
        case .edgeSheen: return "Edge sheen"
        case .rebeadSeconds: return "Rebead time (s)"
        case .beadDarkness: return "Bead darkness"
        case .runningDropFrequency: return "Running drops"
        case .textSize: return "Text size (pt)"
        case .upcomingOpacity: return "Upcoming opacity"
        case .glowStrength: return "Glow strength"
        case .wiperArc: return "Wiper arc (pt)"
        case .wiperLead: return "Wiper lead (pt)"
        case .peekWidth: return "Peek width (pt)"
        case .cardWidth: return "Card width (pt)"
        }
    }

    var range: ClosedRange<Float> {
        switch self {
        case .rain, .condensation, .frost, .runningDropFrequency: return 0...1
        case .dropSize: return 0.25...1
        case .tint: return 0...0.6
        case .hazeBrightness: return 0...0.4
        case .hazeWarmth: return -1...1
        case .surfaceGrain: return 0...2
        case .edgeSheen: return 0...2
        case .rebeadSeconds: return 1...30
        case .beadDarkness: return 0.4...1
        case .textSize: return 14...30
        case .upcomingOpacity: return 0.4...1
        case .glowStrength: return 0...2
        case .wiperArc: return 0...32
        case .wiperLead: return -24...24
        case .peekWidth: return 30...160
        case .cardWidth: return 280...440
        }
    }

    var defaultsKey: String {
        switch self {
        case .rain: return "glass.rain"
        case .dropSize: return "glass.dropSize"
        case .condensation: return "glass.condensation"
        case .frost: return "glass.frost"
        case .tint: return "glass.tint"
        case .hazeBrightness: return "glass.hazeBrightness"
        case .hazeWarmth: return "glass.hazeWarmth"
        case .surfaceGrain: return "glass.surfaceGrain"
        case .edgeSheen: return "glass.edgeSheen"
        case .rebeadSeconds: return "glass.rebeadSeconds"
        case .beadDarkness: return "glass.beadDarkness"
        case .runningDropFrequency: return "glass.runningDropFrequency"
        case .textSize: return "glass.textSize"
        case .upcomingOpacity: return "glass.upcomingOpacity"
        case .glowStrength: return "glass.glowStrength"
        case .wiperArc: return "glass.wiperArc"
        case .wiperLead: return "glass.wiperLead"
        case .peekWidth: return "glass.peekWidth"
        case .cardWidth: return "glass.cardWidth"
        }
    }

    var propertyName: String {
        switch self {
        case .rain: return "rain"
        case .dropSize: return "dropSize"
        case .condensation: return "condensation"
        case .frost: return "frost"
        case .tint: return "tint"
        case .hazeBrightness: return "hazeBrightness"
        case .hazeWarmth: return "hazeWarmth"
        case .surfaceGrain: return "surfaceGrain"
        case .edgeSheen: return "edgeSheen"
        case .rebeadSeconds: return "rebeadSeconds"
        case .beadDarkness: return "beadDarkness"
        case .runningDropFrequency: return "runningDropFrequency"
        case .textSize: return "textSize"
        case .upcomingOpacity: return "upcomingOpacity"
        case .glowStrength: return "glowStrength"
        case .wiperArc: return "wiperArc"
        case .wiperLead: return "wiperLead"
        case .peekWidth: return "peekWidth"
        case .cardWidth: return "cardWidth"
        }
    }

    var defaultValue: Float { GlassSettings.defaults[self] }

    func format(_ value: Float) -> String {
        switch self {
        case .rebeadSeconds, .textSize, .wiperArc, .wiperLead: return String(format: "%.1f", value)
        case .peekWidth, .cardWidth: return String(format: "%.0f", value)
        default: return String(format: "%.2f", value)
        }
    }
}

struct GlassSettings: Equatable {
    var rain: Float = 0.62
    var dropSize: Float = 0.67
    var condensation: Float = 0.45
    var frost: Float = 0.15
    var tint: Float = 0.26
    var rebeadSeconds: Float = 7
    var beadDarkness: Float = 0.80
    var runningDropFrequency: Float = 0.5
    var hazeBrightness: Float = 0.24
    var hazeWarmth: Float = 0
    var surfaceGrain: Float = 1
    var edgeSheen: Float = 1
    // Reading pane (phase 2)
    var textSize: Float = 17
    var upcomingOpacity: Float = 0.74
    var glowStrength: Float = 1
    /// How far the sweep of the squeegee bows across the pane, pts. It swings on an arm pivoted far below the glass; 0 is a straight pull.
    var wiperArc: Float = 16
    /// Offset of the squeegee's centre from the spoken point, pts: positive is ahead (right), negative sits back into the word.
    var wiperLead: Float = 5
    // Notifications (phase 3)
    var peekWidth: Float = 68
    var cardWidth: Float = 340
    var lineWiper: GlassFeature = .on
    var highlight = HighlightColor.defaultValue
    var dropColors = DropColors()

    static let lineWiperDefaultsKey = "glass.lineWiper"
    static let highlightDefaultsKey = "glass.highlight"
    static func dropColorDefaultsKey(_ kind: CardKind) -> String { "glass.dropColor.\(kind.rawValue)" }

    static let defaults = GlassSettings()

    subscript(parameter: GlassParameter) -> Float {
        get {
            switch parameter {
            case .rain: return rain
            case .dropSize: return dropSize
            case .condensation: return condensation
            case .frost: return frost
            case .tint: return tint
            case .hazeBrightness: return hazeBrightness
            case .hazeWarmth: return hazeWarmth
            case .surfaceGrain: return surfaceGrain
            case .edgeSheen: return edgeSheen
            case .rebeadSeconds: return rebeadSeconds
            case .beadDarkness: return beadDarkness
            case .runningDropFrequency: return runningDropFrequency
            case .textSize: return textSize
            case .upcomingOpacity: return upcomingOpacity
            case .glowStrength: return glowStrength
            case .wiperArc: return wiperArc
            case .wiperLead: return wiperLead
            case .peekWidth: return peekWidth
            case .cardWidth: return cardWidth
            }
        }
        set {
            let v = min(max(newValue, parameter.range.lowerBound), parameter.range.upperBound)
            switch parameter {
            case .rain: rain = v
            case .dropSize: dropSize = v
            case .condensation: condensation = v
            case .frost: frost = v
            case .tint: tint = v
            case .hazeBrightness: hazeBrightness = v
            case .hazeWarmth: hazeWarmth = v
            case .surfaceGrain: surfaceGrain = v
            case .edgeSheen: edgeSheen = v
            case .rebeadSeconds: rebeadSeconds = v
            case .beadDarkness: beadDarkness = v
            case .runningDropFrequency: runningDropFrequency = v
            case .textSize: textSize = v
            case .upcomingOpacity: upcomingOpacity = v
            case .glowStrength: glowStrength = v
            case .wiperArc: wiperArc = v
            case .wiperLead: wiperLead = v
            case .peekWidth: peekWidth = v
            case .cardWidth: cardWidth = v
            }
        }
    }

    static func load(from defaults: UserDefaults = .standard) -> GlassSettings {
        var result = GlassSettings()
        for parameter in GlassParameter.allCases {
            if let number = defaults.object(forKey: parameter.defaultsKey) as? NSNumber {
                result[parameter] = number.floatValue
            }
        }
        if let raw = defaults.string(forKey: lineWiperDefaultsKey), let feature = GlassFeature(rawValue: raw) {
            result.lineWiper = feature
        }
        if let highlight = defaults.string(forKey: highlightDefaultsKey).flatMap(HighlightColor.init(savedValue:)) {
            result.highlight = highlight
        }
        for kind in CardKind.allCases {
            if let color = defaults.string(forKey: dropColorDefaultsKey(kind)).flatMap(HighlightColor.init(savedValue:)) {
                result.dropColors[kind] = color
            }
        }
        return result
    }

    func save(to defaults: UserDefaults = .standard) {
        for parameter in GlassParameter.allCases {
            defaults.set(Double(self[parameter]), forKey: parameter.defaultsKey)
        }
        defaults.set(lineWiper.rawValue, forKey: Self.lineWiperDefaultsKey)
        defaults.set(highlight.savedValue, forKey: Self.highlightDefaultsKey)
        for kind in CardKind.allCases {
            defaults.set(dropColors[kind].savedValue, forKey: Self.dropColorDefaultsKey(kind))
        }
    }

    func swiftConstantsString() -> String {
        var lines = ["// GlassSettings tuned values"]
        for parameter in GlassParameter.allCases {
            lines.append("var \(parameter.propertyName): Float = \(parameter.format(self[parameter]))")
        }
        lines.append("var lineWiper: GlassFeature = .\(lineWiper.rawValue)")
        lines.append(String(format: "var highlight = HighlightColor(hex: 0x%06x)", highlight.hex))
        for kind in CardKind.allCases {
            lines.append(String(format: "dropColors[.\(kind.rawValue)] = HighlightColor(hex: 0x%06x)", dropColors[kind].hex))
        }
        return lines.joined(separator: "\n")
    }
}

/// The raindrop colour of each kind of response card; a kind never set uses its default.
struct DropColors: Equatable, Sendable {
    private var overrides: [CardKind: HighlightColor] = [:]

    subscript(kind: CardKind) -> HighlightColor {
        get { overrides[kind] ?? kind.defaultColor }
        set { overrides[kind] = newValue == kind.defaultColor ? nil : newValue }
    }
}

@MainActor final class GlassSettingsStore: ObservableObject {
    private let defaults: UserDefaults
    @Published private(set) var settings: GlassSettings
    private var observers: [UUID: @MainActor (GlassSettings) -> Void] = [:]

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        self.settings = GlassSettings.load(from: defaults)
    }

    func update(_ parameter: GlassParameter, to value: Float) {
        var next = settings
        next[parameter] = value
        guard next != settings else { return }
        settings = next
        settings.save(to: defaults)
        notify()
    }

    func update(lineWiper: GlassFeature) {
        guard settings.lineWiper != lineWiper else { return }
        settings.lineWiper = lineWiper
        settings.save(to: defaults)
        notify()
    }

    func update(highlight: HighlightColor) {
        guard settings.highlight != highlight else { return }
        settings.highlight = highlight
        settings.save(to: defaults)
        notify()
    }

    func update(dropColor: HighlightColor, for kind: CardKind) {
        guard settings.dropColors[kind] != dropColor else { return }
        settings.dropColors[kind] = dropColor
        settings.save(to: defaults)
        notify()
    }

    /// Takes up settings that were saved without going through this store.
    func reload() {
        let saved = GlassSettings.load(from: defaults)
        guard saved != settings else { return }
        settings = saved
        notify()
    }

    func resetToDefaults() {
        settings = .defaults
        settings.save(to: defaults)
        notify()
    }

    /// Called on the main actor after every change (slider, segmented control, reset).
    /// The reading pane uses this for text size, upcoming opacity, the highlight colour and the line wiper.
    func addObserver(_ handler: @escaping @MainActor (GlassSettings) -> Void) -> ObservationToken {
        let id = UUID()
        observers[id] = handler
        return ObservationToken { [weak self] in
            DispatchQueue.main.async {
                MainActor.assumeIsolated { _ = self?.observers.removeValue(forKey: id) }
            }
        }
    }

    private func notify() {
        let snapshot = settings
        for handler in Array(observers.values) { handler(snapshot) }
    }
}
