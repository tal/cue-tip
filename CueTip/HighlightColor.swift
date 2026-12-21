import AppKit
import SwiftUI

/// The colour of the word being spoken in the reading pane, and of the glow behind it.
enum HighlightColor: Hashable, Sendable {
    case preset(Preset)
    /// 0xRRGGBB, sRGB.
    case custom(UInt32)

    enum Preset: String, CaseIterable, Sendable {
        case amber, coral, pink, violet, blue, mint

        var title: String { rawValue.capitalized }

        var hex: UInt32 {
            switch self {
            case .amber: return 0xffd08a
            case .coral: return 0xff9c80
            case .pink: return 0xff9fd0
            case .violet: return 0xc9adff
            case .blue: return 0x8fc7ff
            case .mint: return 0x8cf0c0
            }
        }
    }

    static let defaultValue = HighlightColor.preset(.amber)

    /// A preset if one has exactly this colour, else a custom colour.
    init(hex: UInt32) {
        self = Preset.allCases.first { $0.hex == hex }.map(HighlightColor.preset) ?? .custom(hex)
    }

    init?(_ color: NSColor) {
        guard let c = color.usingColorSpace(.sRGB) else { return nil }
        func byte(_ value: CGFloat) -> UInt32 { UInt32((min(max(value, 0), 1) * 255).rounded()) }
        self.init(hex: byte(c.redComponent) << 16 | byte(c.greenComponent) << 8 | byte(c.blueComponent))
    }

    var hex: UInt32 {
        switch self {
        case .preset(let preset): return preset.hex
        case .custom(let hex): return hex
        }
    }

    /// RGB, 0...1, of the word itself.
    var text: SIMD3<Double> {
        SIMD3(Double(hex >> 16 & 0xff), Double(hex >> 8 & 0xff), Double(hex & 0xff)) / 255
    }

    /// RGB, 0...1, of the light around the word: the same hue, more saturated.
    var glow: SIMD3<Double> {
        let top = text.max()
        guard top > 0 else { return text }
        let saturation = (top - text.min()) / top
        guard saturation > 0 else { return text }
        let boost = min(1, saturation * 1.6) / saturation
        return SIMD3(repeating: top) - (SIMD3(repeating: top) - text) * boost
    }

    var color: Color { Color(.sRGB, red: text.x, green: text.y, blue: text.z) }

    // MARK: Saved value: a preset's name or "#rrggbb".

    init?(savedValue: String) {
        if let preset = Preset(rawValue: savedValue) {
            self = .preset(preset)
        } else if savedValue.count == 7, savedValue.hasPrefix("#"), let hex = UInt32(savedValue.dropFirst(), radix: 16) {
            self.init(hex: hex)
        } else {
            return nil
        }
    }

    var savedValue: String {
        switch self {
        case .preset(let preset): return preset.rawValue
        case .custom(let hex): return String(format: "#%06x", hex)
        }
    }
}

/// The reading pane's highlight colour, for Settings.
struct HighlightColorRow: View {
    @ObservedObject var store: GlassSettingsStore

    var body: some View {
        ColorChoiceRow(title: "Highlight Color", symbol: "highlighter", current: store.settings.highlight) { store.update(highlight: $0) }
    }
}

/// Six swatches and a colour well, for Settings. The title leads with `symbol`, drawn in the chosen colour.
struct ColorChoiceRow: View {
    let title: String
    let symbol: String
    var subtitle: String? = nil
    let current: HighlightColor
    let choose: (HighlightColor) -> Void

    var body: some View {
        LabeledContent {
            HStack(spacing: 8) {
                ForEach(HighlightColor.Preset.allCases, id: \.self) { preset in
                    swatch(preset)
                }
                Divider().frame(height: 18)
                ColorPicker("Custom \(title.lowercased())", selection: Binding(
                    get: { current.color },
                    set: { if let color = HighlightColor(NSColor($0)) { choose(color) } }
                ), supportsOpacity: false)
                .labelsHidden()
                .help("Custom")
            }
        } label: {
            Text("\(Text(Image(systemName: symbol)).foregroundStyle(current.color))  \(title)")
            Text(subtitle.map { "\($0) · \(detail)" } ?? detail)
        }
    }

    private var detail: String {
        switch current {
        case .preset(let preset): return preset.title
        case .custom: return "Custom"
        }
    }

    private func swatch(_ preset: HighlightColor.Preset) -> some View {
        let color = HighlightColor.preset(preset)
        return Button { choose(color) } label: {
            Circle()
                .fill(color.color)
                .frame(width: 18, height: 18)
                .overlay(Circle().strokeBorder(.black.opacity(0.2)))
                .padding(3)
                .overlay(Circle().strokeBorder(current == color ? Color.accentColor : .clear, lineWidth: 2))
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .help(preset.title)
        .accessibilityLabel(preset.title)
        .accessibilityAddTraits(current == color ? .isSelected : [])
    }
}
