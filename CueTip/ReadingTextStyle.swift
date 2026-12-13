import AppKit

/// Where a word sits relative to the voice.
enum ReadingWordState: Equatable {
    case upcoming, current, spoken
}

/// The per-word look that fades between states: text colour plus the one per-glyph shadow.
struct ReadingWordLook: Equatable {
    var color: SIMD4<Double>
    var shadowColor: SIMD4<Double>
    var shadowBlur: Double
    /// AppKit shadow offset (positive = up); -1 draws the shadow 1pt below the glyph.
    var shadowOffsetY: Double

    static func mix(_ a: ReadingWordLook, _ b: ReadingWordLook, _ t: Double) -> ReadingWordLook {
        let k = min(max(t, 0), 1)
        return ReadingWordLook(
            color: a.color + (b.color - a.color) * k,
            shadowColor: a.shadowColor + (b.shadowColor - a.shadowColor) * k,
            shadowBlur: a.shadowBlur + (b.shadowBlur - a.shadowBlur) * k,
            shadowOffsetY: a.shadowOffsetY + (b.shadowOffsetY - a.shadowOffsetY) * k
        )
    }

    var attributes: [NSAttributedString.Key: Any] {
        let shadow = NSShadow()
        shadow.shadowColor = NSColor(srgbRed: shadowColor.x, green: shadowColor.y, blue: shadowColor.z, alpha: shadowColor.w)
        shadow.shadowBlurRadius = shadowBlur
        shadow.shadowOffset = NSSize(width: 0, height: shadowOffsetY)
        return [
            .foregroundColor: NSColor(srgbRed: color.x, green: color.y, blue: color.z, alpha: color.w),
            .shadow: shadow,
        ]
    }
}

/// Typography and per-state colours of the reading pane (rainglass-queue.html `.flow` / `.w`).
///
/// Avenir Next at its natural line height and letter spacing, with the system font as a fallback.
struct ReadingTextStyle {
    static let fadeDuration: TimeInterval = 0.25
    static let fontName = "AvenirNext-Regular"

    /// Wide faint shadow under all the text (`0 0 10px rgba(0,0,0,.25)`), applied once to the text view's layer.
    static func ambientShadow() -> NSShadow {
        let shadow = NSShadow()
        shadow.shadowColor = NSColor(white: 0, alpha: 0.25)
        shadow.shadowBlurRadius = 10
        shadow.shadowOffset = .zero
        return shadow
    }

    let size: CGFloat
    let upcomingOpacity: CGFloat
    let highlight: HighlightColor
    let font: NSFont
    let lineHeight: CGFloat
    /// Height of the ascender-to-descender box, centred in each line. Used for word and line rects.
    let glyphBoxHeight: CGFloat

    init(size: CGFloat, upcomingOpacity: CGFloat, highlight: HighlightColor) {
        self.size = size
        self.upcomingOpacity = upcomingOpacity
        self.highlight = highlight
        let font = NSFont(name: Self.fontName, size: size) ?? .systemFont(ofSize: size)
        self.font = font
        lineHeight = NSLayoutManager().defaultLineHeight(for: font)
        glyphBoxHeight = min(lineHeight, (font.ascender - font.descender).rounded())
    }

    init(settings: GlassSettings) {
        self.init(size: CGFloat(settings.textSize), upcomingOpacity: CGFloat(settings.upcomingOpacity),
                  highlight: settings.highlight)
    }

    /// Font and paragraph style for the whole text, with every word in the upcoming look.
    var baseAttributes: [NSAttributedString.Key: Any] {
        let paragraph = NSMutableParagraphStyle()
        paragraph.minimumLineHeight = lineHeight
        paragraph.maximumLineHeight = lineHeight
        paragraph.lineBreakMode = .byWordWrapping
        var attributes: [NSAttributedString.Key: Any] = [
            .font: font,
            .paragraphStyle: paragraph,
        ]
        attributes.merge(look(for: .upcoming).attributes) { _, new in new }
        return attributes
    }

    func look(for state: ReadingWordState) -> ReadingWordLook {
        let darkShadow = SIMD4<Double>(0, 0, 0, 0.55)
        switch state {
        case .upcoming:
            return ReadingWordLook(color: SIMD4(1, 1, 1, Double(upcomingOpacity)), shadowColor: darkShadow, shadowBlur: 3, shadowOffsetY: -1)
        case .spoken:
            return ReadingWordLook(color: SIMD4(1, 1, 1, 1), shadowColor: darkShadow, shadowBlur: 3, shadowOffsetY: -1)
        case .current:
            // The highlight colour with a bokeh glow.
            return ReadingWordLook(
                color: SIMD4(highlight.text, 1),
                shadowColor: SIMD4(highlight.glow, 0.55),
                shadowBlur: 14,
                shadowOffsetY: 0
            )
        }
    }
}
