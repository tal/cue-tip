import AppKit

/// Whether a card is a fresh response or one the user switched away from partway.
enum CardGlyphState: Equatable { case fresh, pausedPartway }

/// What kind of notification a card is: which Claude Code or Codex hook sent it, or which other source. Colours the raindrop.
enum CardKind: String, CaseIterable, Hashable, Sendable {
    // The raw values name the saved raindrop colours (`glass.dropColor.*`), so they keep their original spelling.
    case agentResponse = "claudeResponse", agentPermission = "claudePermission", agentQuestion = "claudeQuestion"
    case selection, clipboard, paste, script

    /// Settings label.
    var title: String {
        switch self {
        case .agentResponse: return "Response"
        case .agentPermission: return "Permission Request"
        case .agentQuestion: return "Question"
        case .selection: return "Selection"
        case .clipboard: return "Clipboard"
        case .paste: return "Paste"
        case .script: return "Script"
        }
    }

    /// Settings detail: what sends this kind.
    var origin: String {
        switch self {
        case .agentResponse: return "A finished Claude Code or Codex turn"
        case .agentPermission: return "Claude Code or Codex asking for approval"
        case .agentQuestion: return "Claude Code or Codex asking you something"
        case .selection: return "Read Selection hotkey"
        case .clipboard: return "Read Clipboard hotkey"
        case .paste: return "Pasted into the queue"
        case .script: return "Sent with the cue-tip command"
        }
    }

    /// Out of the box: distinct highlight presets, amber for a response as in the mockup.
    var defaultColor: HighlightColor {
        switch self {
        case .agentResponse: return .preset(.amber)
        case .agentPermission: return .preset(.coral)
        case .agentQuestion: return .preset(.pink)
        case .selection: return .preset(.blue)
        case .clipboard: return .preset(.mint)
        case .paste: return .preset(.violet)
        case .script: return .custom(0xd4f08a)
        }
    }

    init(source: ItemSource, hook: AgentHook?) {
        switch source {
        case .claudeCode, .codex:
            switch hook ?? .stop {
            case .stop: self = .agentResponse
            case .permission: self = .agentPermission
            case .question: self = .agentQuestion
            }
        case .selection: self = .selection
        case .clipboard: self = .clipboard
        case .paste: self = .paste
        case .script: self = .script
        }
    }
}

/// What the card's dismiss button asked for: a click clears this card; press and hold offers the other two.
enum CardDismissal: Equatable { case thisOne, all, allAndPause }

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
    /// Colours the raindrop while the card is fresh.
    var kind: CardKind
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

    /// Keeps text readable when the window behind the glass is bright, as in the reading pane.
    private static func textShadow() -> NSShadow {
        let shadow = NSShadow()
        shadow.shadowColor = NSColor(white: 0, alpha: 0.55)
        shadow.shadowBlurRadius = 3
        shadow.shadowOffset = NSSize(width: 0, height: -1)
        return shadow
    }

    var onPress: (() -> Void)?
    var onDismiss: ((CardDismissal) -> Void)?

    private(set) var content: ResponseCardContent
    private let settingsStore: GlassSettingsStore
    private var settingsToken: ObservationToken?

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
    private let dismissButton = CardDismissButton()
    private var expanded = false
    /// Where the × sits on a tucked card, and where the panel's slide currently puts it (card coordinates).
    static let dismissInset: CGFloat = 7
    private var dismissX = dismissInset
    /// The ×'s x once the card is fully out; the header row ends before it.
    private var expandedDismissX = dismissInset

    override var isFlipped: Bool { true }

    init(content: ResponseCardContent, settingsStore: GlassSettingsStore) {
        self.content = content
        glass = CardGlass(settingsStore: settingsStore, cornerRadius: Self.cornerRadius)
        self.settingsStore = settingsStore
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

        // Top left of the peek, over the bands, like a macOS notification's close button. The panel keeps it at one
        // spot on screen while the card slides out (see `setDismissX`), so it never moves out from under the pointer.
        dismissButton.onDismiss = { [weak self] dismissal in self?.onDismiss?(dismissal) }
        addSubview(dismissButton)

        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        setAccessibilityCustomActions([
            NSAccessibilityCustomAction(name: CardDismissButton.title(.thisOne)) { [weak self] in
                self?.onDismiss?(.thisOne); return true
            },
            NSAccessibilityCustomAction(name: CardDismissButton.title(.all)) { [weak self] in
                self?.onDismiss?(.all); return true
            },
            NSAccessibilityCustomAction(name: CardDismissButton.title(.allAndPause)) { [weak self] in
                self?.onDismiss?(.allAndPause); return true
            }
        ])
        apply(content)
        settingsToken = settingsStore.addObserver { [weak self] _ in
            guard let self else { return }
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            applyGlyph()
            CATransaction.commit()
        }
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
        applyGlyph()
        CATransaction.commit()

        setAccessibilityLabel(content.accessibilityText)
        needsLayout = true
    }

    /// A fresh drop takes its kind's colour from Settings, with a glow of the same hue; a paused drop is grey.
    private func applyGlyph() {
        switch content.glyph {
        case .fresh:
            let color = settingsStore.settings.dropColors[content.kind]
            glyphLayer.fillColor = Self.nsColor(color.text).cgColor
            glyphLayer.shadowColor = Self.nsColor(color.glow).cgColor
            glyphLayer.shadowOpacity = 0.6
            glyphLayer.shadowRadius = 4
            glyphLayer.shadowOffset = .zero
        case .pausedPartway:
            glyphLayer.fillColor = Self.pausedGrey.cgColor
            glyphLayer.shadowOpacity = 0
        }
    }

    private static func nsColor(_ rgb: SIMD3<Double>) -> NSColor {
        NSColor(srgbRed: rgb.x, green: rgb.y, blue: rgb.z, alpha: 1)
    }

    func setExpanded(_ expanded: Bool) {
        guard expanded != self.expanded else { return }
        self.expanded = expanded
        headerLeft.isHidden = !expanded
        headerRight.isHidden = !expanded
        body.isHidden = !expanded
        glass?.hover = expanded ? .inside : .outside
    }

    /// Moves the × to `x` in card coordinates. The panel calls this on every frame of a slide with the x that keeps
    /// the × still on screen, so it is set directly rather than waiting for the next layout pass.
    func setDismissX(_ x: CGFloat, expandedX: CGFloat) {
        let headerChanged = expandedX != expandedDismissX
        dismissX = x
        expandedDismissX = expandedX
        dismissButton.frame = Self.dismissFrame(x: x)
        if headerChanged { needsLayout = true }
    }

    private static func dismissFrame(x: CGFloat) -> NSRect {
        NSRect(x: x, y: dismissInset, width: CardDismissButton.size, height: CardDismissButton.size)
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

        dismissButton.frame = Self.dismissFrame(x: dismissX)

        abbrLabel.frame = NSRect(x: Self.padLeft - 10, y: Self.padTop + Self.iconSize + Self.leadGap - 1,
                                 width: Self.iconSize + 20, height: Self.abbrLineHeight + 2)

        let bodyX = Self.padLeft + Self.iconSize + Self.columnGap
        let bodyWidth = max(40, b.width - bodyX - Self.padRight)
        // The header row shares the top edge with the pinned ×, so it stops short of it when the × is over the text.
        let headerEnd = expandedDismissX > bodyX ? min(bodyX + bodyWidth, expandedDismissX - 8) : bodyX + bodyWidth
        let headerWidth = max(40, headerEnd - bodyX)
        let rightWidth = min(headerWidth * 0.55, ceil(headerRight.intrinsicContentSize.width) + 2)
        headerRight.frame = NSRect(x: bodyX + headerWidth - rightWidth, y: Self.padTop - 1,
                                   width: rightWidth, height: Self.headerLineHeight + 2)
        headerLeft.frame = NSRect(x: bodyX - 2, y: Self.padTop - 1,
                                  width: max(0, headerWidth - rightWidth - 8 + 2), height: Self.headerLineHeight + 2)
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
        guard containsCardPoint(local) else { return nil }
        return dismissButtonContains(local) ? dismissButton : self
    }

    /// On the × button or just around it (point in this view's coordinates).
    private func dismissButtonContains(_ point: NSPoint) -> Bool {
        dismissButton.frame.insetBy(dx: -3, dy: -3).contains(point)
    }

    /// The card's top-left corner around the ×, band included: the path a pointer takes to the ×. Hovering here
    /// never expands a tucked card (point in this view's coordinates). Sized from the × and stopping short of the
    /// project icon, so resting on the icon still expands the card.
    func dismissZoneContains(_ point: NSPoint) -> Bool {
        let button = Self.dismissFrame(x: Self.dismissInset)
        let margin = min(6, Self.padLeft - button.maxX - 1)
        return NSRect(x: 0, y: 0, width: button.maxX + margin, height: button.maxY + margin).contains(point)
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

/// The card's round × button. A click clears the card; holding it for half a second opens a menu with
/// "Clear This One", "Clear All" and "Clear All and Pause for 5 Minutes".
@MainActor
private final class CardDismissButton: NSView {
    static let size: CGFloat = 18
    private static let holdDelay: TimeInterval = 0.5

    static func title(_ dismissal: CardDismissal) -> String {
        switch dismissal {
        case .thisOne: return "Clear This One"
        case .all: return "Clear All"
        case .allAndPause: return "Clear All and Pause for 5 Minutes"
        }
    }

    private enum Press { case idle, pressed, menuShown }

    var onDismiss: ((CardDismissal) -> Void)?

    private let disc = CALayer()
    private let glyph = CAShapeLayer()
    private var press = Press.idle { didSet { updateLook() } }
    private var holdTimer: Timer?

    override var isFlipped: Bool { true }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        disc.borderWidth = 1
        disc.borderColor = NSColor(white: 1, alpha: 0.28).cgColor
        disc.shadowColor = NSColor.black.cgColor
        disc.shadowOpacity = 0.35
        disc.shadowRadius = 2
        disc.shadowOffset = CGSize(width: 0, height: 1)
        layer?.addSublayer(disc)
        glyph.strokeColor = NSColor(white: 1, alpha: 0.92).cgColor
        glyph.fillColor = nil
        glyph.lineWidth = 1.6
        glyph.lineCap = .round
        disc.addSublayer(glyph)
        updateLook()

        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        setAccessibilityLabel("Clear this response card")
        setAccessibilityHelp("Press and hold for more options.")
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        disc.frame = bounds
        disc.cornerRadius = bounds.width / 2
        glyph.frame = disc.bounds
        let inset = bounds.width * 0.34
        let r = bounds.insetBy(dx: inset, dy: inset)
        let path = CGMutablePath()
        path.move(to: CGPoint(x: r.minX, y: r.minY))
        path.addLine(to: CGPoint(x: r.maxX, y: r.maxY))
        path.move(to: CGPoint(x: r.maxX, y: r.minY))
        path.addLine(to: CGPoint(x: r.minX, y: r.maxY))
        glyph.path = path
        CATransaction.commit()
    }

    private func updateLook() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let alpha: CGFloat
        switch press {
        case .idle: alpha = 0.55
        case .pressed, .menuShown: alpha = 0.8
        }
        disc.backgroundColor = NSColor(srgbRed: 20 / 255, green: 24 / 255, blue: 31 / 255, alpha: alpha).cgColor
        CATransaction.commit()
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func mouseDown(with event: NSEvent) {
        press = .pressed
        holdTimer?.invalidate()
        let timer = Timer(timeInterval: Self.holdDelay, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.showMenu() }
        }
        RunLoop.main.add(timer, forMode: .common)
        holdTimer = timer
    }

    override func mouseUp(with event: NSEvent) {
        holdTimer?.invalidate()
        holdTimer = nil
        let wasPressed = press == .pressed
        press = .idle
        guard wasPressed, bounds.insetBy(dx: -3, dy: -3).contains(convert(event.locationInWindow, from: nil)) else { return }
        onDismiss?(.thisOne)
    }

    override func accessibilityPerformPress() -> Bool {
        onDismiss?(.thisOne)
        return true
    }

    override func accessibilityPerformShowMenu() -> Bool {
        showMenu()
        return true
    }

    private func showMenu() {
        holdTimer = nil
        guard press != .menuShown else { return }
        press = .menuShown
        let menu = NSMenu()
        menu.autoenablesItems = false
        for dismissal in [CardDismissal.thisOne, .all, .allAndPause] {
            let item = NSMenuItem(title: Self.title(dismissal), action: #selector(pick(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = DismissalBox(dismissal)
            menu.addItem(item)
        }
        // Tracks the still-held mouse: releasing over an item picks it.
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: bounds.maxY + 4), in: self)
        press = .idle
    }

    @objc private func pick(_ sender: NSMenuItem) {
        guard let box = sender.representedObject as? DismissalBox else { return }
        onDismiss?(box.dismissal)
    }

    private final class DismissalBox: NSObject {
        let dismissal: CardDismissal
        init(_ dismissal: CardDismissal) { self.dismissal = dismissal }
    }
}

private final class FlippedView: NSView {
    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}
