import AppKit

/// Whether a card is a fresh response or one the user switched away from partway.
enum CardGlyphState: Equatable { case fresh, pausedPartway }

/// Everything a response card shows. Built by `ResponseStackController` from a `QueueItem`.
struct ResponseCardContent: Equatable {
    var text: String
    var projectName: String
    var threadLabel: String
    var abbreviation: String
    var projectColor: NSColor
    var turnColor: NSColor
    /// "now · 0:35" or "paused · 0:20 left".
    var when: String
    var glyph: CardGlyphState
    var accessibilityText: String
}

/// The notification card: the reading pane's rainy glass with the project's colours, and a response preview when expanded.
@MainActor
final class ResponseCardView: NSView {
    // Mockup `.note`: padding 12px 14px 12px 32px, 12px gap, 18px radius.
    static let cornerRadius: CGFloat = 18
    static let cardHeight: CGFloat = 94
    private static let padTop: CGFloat = 12
    private static let padBottom: CGFloat = 12
    private static let padLeft: CGFloat = 32
    private static let padRight: CGFloat = 14
    private static let columnGap: CGFloat = 12
    private static let iconSize: CGFloat = 30
    private static let leadGap: CGFloat = 5
    private static let bodyGap: CGFloat = 2

    private static let headerFont = NSFont.monospacedSystemFont(ofSize: 10.5, weight: .medium)
    private static let abbrFont = NSFont.monospacedSystemFont(ofSize: 9.5, weight: .semibold)
    private static let bodyFont = NSFont.systemFont(ofSize: 13)
    private static let bodyLineHeight: CGFloat = 17
    private static let headerLineHeight: CGFloat = 14
    private static let abbrLineHeight: CGFloat = 11
    private static let bodyTop = padTop + headerLineHeight + bodyGap
    private static let bodyHeight = cardHeight - bodyTop - padBottom

    private static let labelGrey = NSColor(srgbRed: 0xd3 / 255, green: 0xda / 255, blue: 0xe2 / 255, alpha: 1)
    private static let pausedGrey = NSColor(srgbRed: 0xc4 / 255, green: 0xcc / 255, blue: 0xd4 / 255, alpha: 1)
    private static let ink = NSColor(srgbRed: 0xee / 255, green: 0xf1 / 255, blue: 0xf4 / 255, alpha: 1)
    private static let amber = NSColor(srgbRed: 1, green: 0xd0 / 255, blue: 0x8a / 255, alpha: 1)

    /// Keeps text readable when the window behind the glass is bright, as in the reading pane.
    private static func textShadow() -> NSShadow {
        let shadow = NSShadow()
        shadow.shadowColor = NSColor(white: 0, alpha: 0.55)
        shadow.shadowBlurRadius = 3
        shadow.shadowOffset = NSSize(width: 0, height: -1)
        return shadow
    }

    var onPress: (() -> Void)?

    private(set) var content: ResponseCardContent

    private let effect = NSVisualEffectView()
    /// nil without Metal.
    private let glass: CardGlass?
    private let washLayer = CAGradientLayer()
    private let projectBand = CAShapeLayer()
    private let turnBand = CAShapeLayer()
    private let iconLayer = CAGradientLayer()
    private let glyphLayer = CAShapeLayer()
    private let headerLeft = NSTextField(labelWithString: "")
    private let headerRight = NSTextField(labelWithString: "")
    private let body = NSTextField(wrappingLabelWithString: "")
    private let abbrLabel = NSTextField(labelWithString: "")
    private var expanded = false

    override var isFlipped: Bool { true }

    init(content: ResponseCardContent, settingsStore: GlassSettingsStore) {
        self.content = content
        glass = CardGlass(settingsStore: settingsStore, cornerRadius: Self.cornerRadius)
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = Self.cornerRadius
        layer?.cornerCurve = .continuous
        layer?.masksToBounds = true

        effect.material = .hudWindow
        effect.blendingMode = .behindWindow
        effect.state = .active
        effect.appearance = NSAppearance(named: .vibrantDark)
        effect.autoresizingMask = [.width, .height]
        addSubview(effect)
        if let glass { effect.addSubview(glass.view) }

        // Everything else is drawn in a plain layer-backed overlay above the glass.
        let overlay = FlippedView()
        overlay.wantsLayer = true
        overlay.autoresizingMask = [.width, .height]
        addSubview(overlay)
        guard let base = overlay.layer else { return }

        if glass == nil {
            base.backgroundColor = NSColor(srgbRed: 30 / 255, green: 34 / 255, blue: 42 / 255, alpha: 0.6).cgColor
        }

        washLayer.startPoint = CGPoint(x: 0, y: 0.5)
        washLayer.endPoint = CGPoint(x: 1, y: 0.5)
        base.addSublayer(washLayer)

        projectBand.opacity = 0.92
        turnBand.opacity = 0.95
        base.addSublayer(projectBand)
        base.addSublayer(turnBand)

        // Lead column: 30pt icon, dark gradient (160deg #3b4656 -> #1c222c), 8pt radius, white 14% border.
        iconLayer.colors = [NSColor(srgbRed: 0x3b / 255, green: 0x46 / 255, blue: 0x56 / 255, alpha: 1).cgColor,
                            NSColor(srgbRed: 0x1c / 255, green: 0x22 / 255, blue: 0x2c / 255, alpha: 1).cgColor]
        iconLayer.startPoint = CGPoint(x: 0.33, y: 0)
        iconLayer.endPoint = CGPoint(x: 0.67, y: 1)
        iconLayer.cornerRadius = 8
        iconLayer.borderWidth = 1
        iconLayer.borderColor = NSColor(white: 1, alpha: 0.14).cgColor
        base.addSublayer(iconLayer)
        glyphLayer.path = Self.dropPath(size: 15)
        iconLayer.addSublayer(glyphLayer)

        for label in [headerLeft, headerRight, body, abbrLabel] {
            label.drawsBackground = false
            label.isBordered = false
            label.isEditable = false
            label.isSelectable = false
            label.setAccessibilityElement(false)
            label.shadow = Self.textShadow()
            overlay.addSubview(label)
        }
        headerLeft.font = Self.headerFont
        headerLeft.textColor = Self.labelGrey
        headerLeft.lineBreakMode = .byTruncatingTail
        headerLeft.isHidden = true
        headerRight.font = Self.headerFont
        headerRight.textColor = Self.labelGrey
        headerRight.alignment = .right
        headerRight.isHidden = true
        abbrLabel.font = Self.abbrFont
        abbrLabel.alignment = .center

        body.font = Self.bodyFont
        body.textColor = Self.ink
        body.maximumNumberOfLines = Int((Self.bodyHeight - 2) / Self.bodyLineHeight)
        body.lineBreakMode = .byTruncatingTail
        body.cell?.truncatesLastVisibleLine = true
        body.isHidden = true

        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        apply(content)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    // MARK: Content

    func apply(_ content: ResponseCardContent) {
        let textChanged = content.text != body.stringValue
        self.content = content
        if textChanged {
            let style = NSMutableParagraphStyle()
            style.minimumLineHeight = Self.bodyLineHeight
            style.maximumLineHeight = Self.bodyLineHeight
            style.lineBreakMode = .byWordWrapping
            body.attributedStringValue = NSAttributedString(string: content.text, attributes: [
                .font: Self.bodyFont, .foregroundColor: Self.ink, .paragraphStyle: style
            ])
        }
        headerLeft.stringValue = "\(content.projectName) · \(content.threadLabel)".uppercased()
        headerLeft.attributedStringValue = Self.tracked(headerLeft.stringValue, font: Self.headerFont,
                                                        color: Self.labelGrey, kern: 0.63)
        headerRight.stringValue = content.when
        abbrLabel.attributedStringValue = Self.tracked(content.abbreviation, font: Self.abbrFont,
                                                       color: content.projectColor, kern: 0.57, alignment: .center)

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        projectBand.fillColor = content.projectColor.cgColor
        turnBand.fillColor = content.turnColor.cgColor
        washLayer.colors = [content.projectColor.withAlphaComponent(0.22).cgColor,
                            content.projectColor.withAlphaComponent(0).cgColor]
        switch content.glyph {
        case .fresh:
            glyphLayer.fillColor = Self.amber.cgColor
            glyphLayer.shadowColor = NSColor(srgbRed: 1, green: 170 / 255, blue: 70 / 255, alpha: 1).cgColor
            glyphLayer.shadowOpacity = 0.6
            glyphLayer.shadowRadius = 4
            glyphLayer.shadowOffset = .zero
        case .pausedPartway:
            glyphLayer.fillColor = Self.pausedGrey.cgColor
            glyphLayer.shadowOpacity = 0
        }
        CATransaction.commit()

        setAccessibilityLabel(content.accessibilityText)
        needsLayout = true
    }

    func setExpanded(_ expanded: Bool) {
        guard expanded != self.expanded else { return }
        self.expanded = expanded
        headerLeft.isHidden = !expanded
        headerRight.isHidden = !expanded
        body.isHidden = !expanded
        glass?.hover = expanded ? .inside : .outside
    }

    // MARK: Layout

    override func layout() {
        super.layout()
        let b = bounds
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        effect.frame = b
        effect.maskImage = Self.roundedMask(radius: Self.cornerRadius)
        glass?.view.frame = effect.bounds
        washLayer.frame = CGRect(x: 0, y: 0, width: 40, height: b.height)
        let (projectPath, turnPath) = Self.bandPaths(height: b.height)
        projectBand.path = projectPath
        turnBand.path = turnPath
        iconLayer.frame = CGRect(x: Self.padLeft, y: Self.padTop, width: Self.iconSize, height: Self.iconSize)
        glyphLayer.frame = CGRect(x: (Self.iconSize - 15) / 2, y: (Self.iconSize - 15) / 2, width: 15, height: 15)
        CATransaction.commit()

        abbrLabel.frame = NSRect(x: Self.padLeft - 10, y: Self.padTop + Self.iconSize + Self.leadGap - 1,
                                 width: Self.iconSize + 20, height: Self.abbrLineHeight + 2)

        let bodyX = Self.padLeft + Self.iconSize + Self.columnGap
        let bodyWidth = max(40, b.width - bodyX - Self.padRight)
        let rightWidth = min(bodyWidth * 0.55, ceil(headerRight.intrinsicContentSize.width) + 2)
        headerRight.frame = NSRect(x: bodyX + bodyWidth - rightWidth, y: Self.padTop - 1,
                                   width: rightWidth, height: Self.headerLineHeight + 2)
        headerLeft.frame = NSRect(x: bodyX - 2, y: Self.padTop - 1,
                                  width: max(0, bodyWidth - rightWidth - 8 + 2), height: Self.headerLineHeight + 2)
        body.preferredMaxLayoutWidth = bodyWidth
        body.frame = NSRect(x: bodyX - 2, y: Self.bodyTop,
                            width: bodyWidth + 4, height: Self.bodyHeight)
        glass?.textBand = CGRect(x: bodyX, y: Self.padBottom, width: bodyWidth, height: b.height - Self.padTop - Self.padBottom)
    }

    // MARK: Mouse

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func mouseDown(with event: NSEvent) {}

    override func mouseUp(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        if containsCardPoint(point) { onPress?() }
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard let superview else { return nil }
        let local = convert(point, from: superview)
        return containsCardPoint(local) ? self : nil
    }

    /// Inside the rounded card shape (point in this view's coordinates).
    func containsCardPoint(_ point: NSPoint) -> Bool {
        let path = NSBezierPath(roundedRect: bounds, xRadius: Self.cornerRadius, yRadius: Self.cornerRadius)
        return path.contains(point)
    }

    // MARK: Accessibility

    override func accessibilityPerformPress() -> Bool {
        onPress?()
        return true
    }

    // MARK: Shapes

    /// The mockup's band SVG (viewBox 0 0 30 80, preserveAspectRatio none): the project band outermost and the
    /// turn band just inside it, both bowed like "(" along the rounded left edge.
    private static func bandPaths(height h: CGFloat) -> (CGPath, CGPath) {
        let sy = h / 80
        func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: x, y: y * sy) }
        let project = CGMutablePath()
        project.move(to: p(0, 0))
        project.addLine(to: p(20, 0))
        project.addQuadCurve(to: p(20, 80), control: p(-6, 40))
        project.addLine(to: p(0, 80))
        project.closeSubpath()
        let turn = CGMutablePath()
        turn.move(to: p(22, 0))
        turn.addQuadCurve(to: p(22, 80), control: p(-4, 40))
        turn.addLine(to: p(28, 80))
        turn.addQuadCurve(to: p(28, 0), control: p(2, 40))
        turn.closeSubpath()
        return (project, turn)
    }

    /// The raindrop glyph (mockup DROP_SVG, viewBox 0 0 16 16) scaled to `size`, in a flipped layer.
    private static func dropPath(size: CGFloat) -> CGPath {
        let s = size / 16
        func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: x * s, y: y * s) }
        let path = CGMutablePath()
        // M8 1.5 C6 4.6 3.5 7.4 3.5 10 a4.5 4.5 0 0 0 9 0 c0-2.6-2.5-5.4-4.5-8.5z
        path.move(to: p(8, 1.5))
        path.addCurve(to: p(3.5, 10), control1: p(6, 4.6), control2: p(3.5, 7.4))
        path.addArc(center: p(8, 10), radius: 4.5 * s, startAngle: .pi, endAngle: 0, clockwise: true)
        path.addCurve(to: p(8, 1.5), control1: p(12.5, 7.4), control2: p(10, 4.6))
        path.closeSubpath()
        return path
    }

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

    private static func tracked(_ text: String, font: NSFont, color: NSColor, kern: CGFloat,
                                alignment: NSTextAlignment = .left) -> NSAttributedString {
        let style = NSMutableParagraphStyle()
        style.alignment = alignment
        style.lineBreakMode = .byTruncatingTail
        return NSAttributedString(string: text, attributes: [.font: font, .foregroundColor: color, .kern: kern,
                                                             .paragraphStyle: style])
    }

}

private final class FlippedView: NSView {
    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}
