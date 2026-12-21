import AppKit

/// Whether a card panel may take keyboard focus. Only the focus hotkey grants it, so a mouse click never steals
/// typing from the frontmost app.
enum CardKeyPolicy: Equatable { case keyboardFocus, clickOnly }

/// Whether a card holds keyboard focus (draws the amber ring).
enum CardFocus: Equatable { case focused, unfocused }

/// Keys a focused card handles.
enum CardKeyCommand { case previous, next, open, dismiss, resign }

/// One borderless, non-activating, floating panel holding one response card. The panel frame covers only the
/// on-screen slice of the card plus shadow padding: the card is pinned to the panel's left and clipped on the right,
/// so a tucked card never reaches onto a display to the right.
@MainActor
final class ResponseCardPanel: NSPanel {
    /// Space for our own drawn shadow and the focus ring around the card.
    /// Sized for the mockup's `0 12px 32px` shadow: 32pt of blur, shifted 12pt down.
    static let shadowPadding = NSEdgeInsets(top: 20, left: 32, bottom: 44, right: 20)

    let itemID: UUID
    let cardView: ResponseCardView
    var keyPolicy: CardKeyPolicy = .clickOnly
    var onKeyCommand: ((CardKeyCommand) -> Void)?
    /// Called whenever the panel loses key status (another app or window clicked, Cmd-Tab, focus moved on).
    var onResignKey: (() -> Void)?

    private let root: CardRootView

    init(itemID: UUID, content: ResponseCardContent, cardWidth: CGFloat, settingsStore: GlassSettingsStore) {
        self.itemID = itemID
        self.cardView = ResponseCardView(content: content, settingsStore: settingsStore)
        self.root = CardRootView()
        super.init(contentRect: NSRect(x: 0, y: 0, width: 10, height: 10),
                   styleMask: [.borderless, .nonactivatingPanel],
                   backing: .buffered, defer: false)
        isFloatingPanel = true
        level = .floating
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        hasShadow = false
        isOpaque = false
        backgroundColor = .clear
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        becomesKeyOnlyIfNeeded = true
        isMovable = false
        acceptsMouseMovedEvents = true
        animationBehavior = .none

        root.card = cardView
        root.addSubview(cardView)
        contentView = root
        setCardWidth(cardWidth)
        // The window animator doesn't step through setFrame, but it posts a move or resize on every frame of a slide,
        // so the × is re-pinned from those.
        frameObservers = [NSWindow.didMoveNotification, NSWindow.didResizeNotification].map { name in
            NotificationCenter.default.addObserver(forName: name, object: self, queue: nil) { [weak self] _ in
                MainActor.assumeIsolated { self?.pinDismissButton() }
            }
        }
    }

    deinit {
        frameObservers.forEach(NotificationCenter.default.removeObserver)
    }

    override var canBecomeKey: Bool { keyPolicy == .keyboardFocus }
    override var canBecomeMain: Bool { false }

    override func resignKey() {
        super.resignKey()
        onResignKey?()
    }

    /// The card's size; the panel keeps its current x and visible width (the controller sets those).
    private(set) var cardSize: NSSize = .zero

    private func setCardWidth(_ width: CGFloat) {
        guard cardSize.width != width else { return }
        cardSize = NSSize(width: width, height: ResponseCardView.cardHeight)
        let pad = Self.shadowPadding
        cardView.frame = NSRect(origin: NSPoint(x: pad.left, y: pad.top), size: cardSize)
        cardView.autoresizingMask = []
        root.needsLayout = true
    }

    // MARK: Pinned ×

    /// Keeps the × at `dismissScreenX` while the card moves under it. Entering and leaving, when that spot is off
    /// the card, it rides at the card's left edge instead.
    private func pinDismissButton() {
        let inset = ResponseCardView.dismissInset
        let expandedX = max(inset, cardSize.width - peekWidth + inset)
        guard let dismissScreenX else {
            cardView.setDismissX(inset, expandedX: expandedX)
            return
        }
        let cardScreenX = frame.minX + cardView.frame.minX
        let x = min(max(dismissScreenX - cardScreenX, inset), expandedX)
        cardView.setDismissX(x, expandedX: expandedX)
    }

    /// Full panel height for the current card.
    var panelHeight: CGFloat { cardSize.height + Self.shadowPadding.top + Self.shadowPadding.bottom }

    func apply(_ content: ResponseCardContent) {
        cardView.apply(content)
    }

    /// The screen x the × stays at while the card is tucked, sliding or expanded: the left of the peek.
    private nonisolated(unsafe) var frameObservers: [NSObjectProtocol] = []
    private var dismissScreenX: CGFloat?
    private var peekWidth: CGFloat = 0

    func setPresentation(expanded: Bool, width: CGFloat, dismissScreenX: CGFloat, peekWidth: CGFloat) {
        setCardWidth(width)
        self.dismissScreenX = dismissScreenX
        self.peekWidth = peekWidth
        pinDismissButton()
        cardView.setExpanded(expanded)
        let targetLevel = expanded ? NSWindow.Level(rawValue: NSWindow.Level.floating.rawValue + 1) : .floating
        if level != targetLevel { level = targetLevel }
    }

    func setFocus(_ focus: CardFocus) {
        root.focus = focus
    }

    /// The card's rounded rect in screen coordinates, clipped to the panel (what the user can see and click).
    var visibleCardRectOnScreen: NSRect { visibleCardRect(inPanelFrame: frame) }

    /// Where the card would show on screen with the panel at `panelFrame`, e.g. where an animation is taking it.
    func visibleCardRect(inPanelFrame panelFrame: NSRect) -> NSRect {
        let pad = Self.shadowPadding
        let card = NSRect(x: panelFrame.minX + pad.left, y: panelFrame.maxY - pad.top - cardSize.height,
                          width: cardSize.width, height: cardSize.height)
        return card.intersection(panelFrame)
    }

    /// Whether a screen point is on the visible card shape (not its shadow).
    func cardContains(screenPoint point: NSPoint) -> Bool {
        cardPoint(atScreenPoint: point) != nil
    }

    /// A screen point on the visible card shape, in the card view's coordinates; nil off the card.
    func cardPoint(atScreenPoint point: NSPoint) -> NSPoint? {
        guard isVisible, alphaValue > 0.01, visibleCardRectOnScreen.contains(point) else { return nil }
        let local = cardView.convert(convertPoint(fromScreen: point), from: nil)
        return cardView.containsCardPoint(local) ? local : nil
    }

    // MARK: Keys

    override func sendEvent(_ event: NSEvent) {
        if event.type == .keyDown, handleKey(event) { return }
        super.sendEvent(event)
    }

    private func handleKey(_ event: NSEvent) -> Bool {
        let mods = event.modifierFlags.intersection(.deviceIndependentFlagsMask).subtracting([.capsLock, .numericPad, .function])
        guard mods.isEmpty || mods == [.shift] else { return false }
        switch event.keyCode {
        case 126: onKeyCommand?(.previous)          // up arrow
        case 125: onKeyCommand?(.next)              // down arrow
        case 48: onKeyCommand?(mods == [.shift] ? .previous : .next)   // tab
        case 36, 76, 49:                            // return, keypad enter, space
            if !event.isARepeat { onKeyCommand?(.open) }
        case 51, 117:                               // delete, forward delete
            if !event.isARepeat { onKeyCommand?(.dismiss) }
        case 53: onKeyCommand?(.resign)             // escape
        default: return true                        // swallow other typing instead of beeping
        }
        return true
    }

    override func cancelOperation(_ sender: Any?) { onKeyCommand?(.resign) }
}

/// Root of a card panel: draws the soft drop shadow (mockup `0 12px 32px rgba(0,0,0,.32)`) and the amber focus ring
/// (`outline: 2px solid var(--amber); outline-offset: 2px`) around the card. Hit-tests only the card shape.
private final class CardRootView: NSView {
    weak var card: ResponseCardView?
    var focus: CardFocus = .unfocused { didSet { if focus != oldValue { needsLayout = true } } }

    private let shadowLayer = CAShapeLayer()
    private let ringLayer = CAShapeLayer()

    override var isFlipped: Bool { true }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.masksToBounds = true
        shadowLayer.fillColor = NSColor(srgbRed: 30 / 255, green: 34 / 255, blue: 42 / 255, alpha: 0.01).cgColor
        shadowLayer.shadowColor = NSColor.black.cgColor
        shadowLayer.shadowOpacity = 0.32
        shadowLayer.shadowRadius = 16      // CSS blur 32px
        shadowLayer.shadowOffset = CGSize(width: 0, height: 12)
        layer?.addSublayer(shadowLayer)
        ringLayer.fillColor = nil
        ringLayer.strokeColor = NSColor(srgbRed: 1, green: 0xd0 / 255, blue: 0x8a / 255, alpha: 1).cgColor
        ringLayer.lineWidth = 2
        ringLayer.zPosition = 10
        layer?.addSublayer(ringLayer)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func layout() {
        super.layout()
        guard let card else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let r = ResponseCardView.cornerRadius
        let path = CGPath(roundedRect: card.frame, cornerWidth: r, cornerHeight: r, transform: nil)
        shadowLayer.path = path
        shadowLayer.shadowPath = path
        let ring = card.frame.insetBy(dx: -3, dy: -3)
        ringLayer.path = CGPath(roundedRect: ring, cornerWidth: r + 3, cornerHeight: r + 3, transform: nil)
        ringLayer.isHidden = focus == .unfocused
        CATransaction.commit()
    }

    /// `point` arrives in the superview's (unflipped theme frame) coordinates; convert it into this flipped view's
    /// space, which is the card's superview space that `ResponseCardView.hitTest` expects.
    override func hitTest(_ point: NSPoint) -> NSView? {
        guard let card, let superview else { return nil }
        return card.hitTest(convert(point, from: superview))
    }
}
