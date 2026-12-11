import AppKit

/// Whether a card is a fresh response or one the user switched away from partway.
enum CardGlyphState: Equatable { case fresh, pausedPartway }

/// Everything a response card shows. Built by `ResponseStackController` from a `QueueItem`.
struct ResponseCardContent: Equatable {
    var title: String
    var preview: String
    var projectName: String
    var threadLabel: String
    var abbreviation: String
    var projectColor: NSColor
    var threadColor: NSColor
    /// "now · 0:35" or "paused · 0:20 left".
    var when: String
    var glyph: CardGlyphState
    var accessibilityText: String
}

/// The drawn notification card (rainglass-queue.html `.note`). Flipped, laid out by hand; its height comes from
/// `ResponseCardView.height(for:width:)`.
@MainActor
final class ResponseCardView: NSView {
    // Mockup `.note`: padding 12px 14px 12px 32px, 12px gap, 18px radius.
    static let cornerRadius: CGFloat = 18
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
    private static let titleFont = NSFont.systemFont(ofSize: 14, weight: .semibold)
    private static let previewFont = NSFont.systemFont(ofSize: 13, weight: .regular)
    private static let titleLineHeight: CGFloat = 17.5      // 14 * 1.25
    private static let previewLineHeight: CGFloat = 17.55   // 13 * 1.35
    private static let headerLineHeight: CGFloat = 14
    private static let abbrLineHeight: CGFloat = 11

    private static let labelGrey = NSColor(srgbRed: 0x9a / 255, green: 0xa6 / 255, blue: 0xb2 / 255, alpha: 1)
    private static let previewGrey = NSColor(srgbRed: 0xc4 / 255, green: 0xcc / 255, blue: 0xd4 / 255, alpha: 1)
    private static let ink = NSColor(srgbRed: 0xee / 255, green: 0xf1 / 255, blue: 0xf4 / 255, alpha: 1)
    private static let amber = NSColor(srgbRed: 1, green: 0xd0 / 255, blue: 0x8a / 255, alpha: 1)

    var onPress: (() -> Void)?
    var onHover: ((Bool) -> Void)?

    private(set) var content: ResponseCardContent

    private let effect = NSVisualEffectView()
    private let tintLayer = CALayer()
    private let washLayer = CAGradientLayer()
    private let projectBand = CAShapeLayer()
    private let threadBand = CAShapeLayer()
    private let borderLayer = CAShapeLayer()
    private let highlightLayer = CALayer()
    private let iconLayer = CAGradientLayer()
    private let glyphLayer = CAShapeLayer()
    private let headerLeft = NSTextField(labelWithString: "")
    private let headerRight = NSTextField(labelWithString: "")
    private let titleLabel = NSTextField(labelWithString: "")
    private let previewLabel = NSTextField(wrappingLabelWithString: "")
    private let abbrLabel = NSTextField(labelWithString: "")
    private var trackingArea: NSTrackingArea?

    override var isFlipped: Bool { true }

    init(content: ResponseCardContent) {
        self.content = content
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = Self.cornerRadius
        layer?.cornerCurve = .continuous
        layer?.masksToBounds = true

        effect.material = .hudWindow
        effect.blendingMode = .behindWindow
        effect.state = .active
        effect.appearance = NSAppearance(named: .darkAqua)
        effect.autoresizingMask = [.width, .height]
        addSubview(effect)

        // Everything else is drawn in a plain layer-backed overlay above the blur.
        let overlay = FlippedView()
        overlay.wantsLayer = true
        overlay.autoresizingMask = [.width, .height]
        addSubview(overlay)
        guard let base = overlay.layer else { return }

        tintLayer.backgroundColor = NSColor(srgbRed: 30 / 255, green: 34 / 255, blue: 42 / 255, alpha: 0.6).cgColor
        base.addSublayer(tintLayer)

        washLayer.startPoint = CGPoint(x: 0, y: 0.5)
        washLayer.endPoint = CGPoint(x: 1, y: 0.5)
        base.addSublayer(washLayer)

        projectBand.opacity = 0.92
        threadBand.opacity = 0.95
        base.addSublayer(projectBand)
        base.addSublayer(threadBand)

        highlightLayer.backgroundColor = NSColor(white: 1, alpha: 0.08).cgColor
        base.addSublayer(highlightLayer)

        borderLayer.fillColor = nil
        borderLayer.strokeColor = NSColor(white: 1, alpha: 0.16).cgColor
        borderLayer.lineWidth = 1
        base.addSublayer(borderLayer)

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

        for label in [headerLeft, headerRight, titleLabel, previewLabel, abbrLabel] {
            label.drawsBackground = false
            label.isBordered = false
            label.isEditable = false
            label.isSelectable = false
            label.setAccessibilityElement(false)
            overlay.addSubview(label)
        }
        headerLeft.font = Self.headerFont
        headerLeft.textColor = Self.labelGrey
        headerLeft.lineBreakMode = .byTruncatingTail
        headerRight.font = Self.headerFont
        headerRight.textColor = Self.labelGrey
        headerRight.alignment = .right
        titleLabel.font = Self.titleFont
        titleLabel.textColor = Self.ink
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.maximumNumberOfLines = 1
        previewLabel.font = Self.previewFont
        previewLabel.textColor = Self.previewGrey
        previewLabel.maximumNumberOfLines = 2
        previewLabel.lineBreakMode = .byTruncatingTail
        previewLabel.cell?.truncatesLastVisibleLine = true
        abbrLabel.font = Self.abbrFont
        abbrLabel.alignment = .center

        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        apply(content)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    // MARK: Content

    func apply(_ content: ResponseCardContent) {
        self.content = content
        headerLeft.stringValue = "\(content.projectName) · \(content.threadLabel)".uppercased()
        headerLeft.attributedStringValue = Self.tracked(headerLeft.stringValue, font: Self.headerFont,
                                                        color: Self.labelGrey, kern: 0.63)
        headerRight.stringValue = content.when
        titleLabel.stringValue = content.title
        previewLabel.attributedStringValue = Self.preview(content.preview)
        abbrLabel.attributedStringValue = Self.tracked(content.abbreviation, font: Self.abbrFont,
                                                       color: content.projectColor, kern: 0.57, alignment: .center)
        let abbrShadow = NSShadow()
        abbrShadow.shadowColor = NSColor(white: 0, alpha: 0.5)
        abbrShadow.shadowOffset = NSSize(width: 0, height: -1)
        abbrShadow.shadowBlurRadius = 2
        abbrLabel.shadow = abbrShadow

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        projectBand.fillColor = content.projectColor.cgColor
        threadBand.fillColor = content.threadColor.cgColor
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
            glyphLayer.fillColor = Self.previewGrey.cgColor
            glyphLayer.shadowOpacity = 0
        }
        CATransaction.commit()

        setAccessibilityLabel(content.accessibilityText)
        needsLayout = true
    }

    // MARK: Layout

    /// Card height for `content` at `width` (mockup: content-sized, preview clamped to two lines).
    static func height(for content: ResponseCardContent, width: CGFloat) -> CGFloat {
        let bodyWidth = max(40, width - padLeft - iconSize - columnGap - padRight)
        let previewLines = lineCount(of: content.preview, width: bodyWidth)
        let body = headerLineHeight + bodyGap + titleLineHeight + bodyGap + CGFloat(previewLines) * previewLineHeight
        let lead = iconSize + leadGap + abbrLineHeight
        return ceil(padTop + max(body, lead) + padBottom)
    }

    private static func lineCount(of text: String, width: CGFloat) -> Int {
        guard !text.isEmpty else { return 1 }
        let rect = (text as NSString).boundingRect(with: NSSize(width: width, height: .greatestFiniteMagnitude),
                                                   options: [.usesLineFragmentOrigin],
                                                   attributes: [.font: previewFont])
        return rect.height > previewLineHeight * 1.2 ? 2 : 1
    }

    override func layout() {
        super.layout()
        let b = bounds
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        effect.frame = b
        effect.maskImage = Self.roundedMask(radius: Self.cornerRadius)
        tintLayer.frame = b
        washLayer.frame = CGRect(x: 0, y: 0, width: 40, height: b.height)
        let (projectPath, threadPath) = Self.bandPaths(height: b.height)
        projectBand.path = projectPath
        threadBand.path = threadPath
        highlightLayer.frame = CGRect(x: Self.cornerRadius, y: 1, width: max(0, b.width - 2 * Self.cornerRadius), height: 1)
        borderLayer.path = CGPath(roundedRect: b.insetBy(dx: 0.5, dy: 0.5), cornerWidth: Self.cornerRadius - 0.5,
                                  cornerHeight: Self.cornerRadius - 0.5, transform: nil)
        iconLayer.frame = CGRect(x: Self.padLeft, y: Self.padTop, width: Self.iconSize, height: Self.iconSize)
        glyphLayer.frame = CGRect(x: (Self.iconSize - 15) / 2, y: (Self.iconSize - 15) / 2, width: 15, height: 15)
        CATransaction.commit()

        abbrLabel.frame = NSRect(x: Self.padLeft - 10, y: Self.padTop + Self.iconSize + Self.leadGap - 1,
                                 width: Self.iconSize + 20, height: Self.abbrLineHeight + 2)

        let bodyX = Self.padLeft + Self.iconSize + Self.columnGap
        let bodyWidth = max(40, b.width - bodyX - Self.padRight)
        var y = Self.padTop
        let rightWidth = min(bodyWidth * 0.55, ceil(headerRight.intrinsicContentSize.width) + 2)
        headerRight.frame = NSRect(x: bodyX + bodyWidth - rightWidth, y: y - 1, width: rightWidth, height: Self.headerLineHeight + 2)
        headerLeft.frame = NSRect(x: bodyX - 2, y: y - 1, width: max(0, bodyWidth - rightWidth - 8 + 2), height: Self.headerLineHeight + 2)
        y += Self.headerLineHeight + Self.bodyGap
        titleLabel.frame = NSRect(x: bodyX - 2, y: y, width: bodyWidth + 4, height: Self.titleLineHeight + 1)
        y += Self.titleLineHeight + Self.bodyGap
        previewLabel.preferredMaxLayoutWidth = bodyWidth
        previewLabel.frame = NSRect(x: bodyX - 2, y: y, width: bodyWidth + 4, height: Self.previewLineHeight * 2 + 2)
    }

    // MARK: Mouse

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func mouseDown(with event: NSEvent) {}

    override func mouseUp(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        if containsCardPoint(point) { onPress?() }
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingArea { removeTrackingArea(trackingArea) }
        let area = NSTrackingArea(rect: .zero, options: [.activeAlways, .mouseEnteredAndExited, .inVisibleRect],
                                  owner: self, userInfo: nil)
        addTrackingArea(area)
        trackingArea = area
    }

    override func mouseEntered(with event: NSEvent) { onHover?(true) }
    override func mouseExited(with event: NSEvent) { onHover?(false) }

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
    /// thread band just inside it, both bowed like "(" along the rounded left edge.
    private static func bandPaths(height h: CGFloat) -> (CGPath, CGPath) {
        let sy = h / 80
        func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: x, y: y * sy) }
        let project = CGMutablePath()
        project.move(to: p(0, 0))
        project.addLine(to: p(20, 0))
        project.addQuadCurve(to: p(20, 80), control: p(-6, 40))
        project.addLine(to: p(0, 80))
        project.closeSubpath()
        let thread = CGMutablePath()
        thread.move(to: p(22, 0))
        thread.addQuadCurve(to: p(22, 80), control: p(-4, 40))
        thread.addLine(to: p(28, 80))
        thread.addQuadCurve(to: p(28, 0), control: p(2, 40))
        thread.closeSubpath()
        return (project, thread)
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

    private static func preview(_ text: String) -> NSAttributedString {
        let style = NSMutableParagraphStyle()
        style.minimumLineHeight = previewLineHeight
        style.maximumLineHeight = previewLineHeight
        style.lineBreakMode = .byWordWrapping
        return NSAttributedString(string: text, attributes: [.font: previewFont, .foregroundColor: previewGrey,
                                                             .paragraphStyle: style])
    }
}

private final class FlippedView: NSView {
    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}
