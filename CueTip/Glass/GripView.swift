import AppKit

/// Small drag handle at the top of the glass pane. The panel is never key, so every click is a
/// first-mouse click; `acceptsFirstMouse` makes sure the grip still receives mouseDown.
@MainActor
final class GripView: NSView {
    init() {
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
    }

    required init?(coder: NSCoder) {
        fatalError("not used")
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override var mouseDownCanMoveWindow: Bool { false }

    override func mouseDown(with event: NSEvent) {
        window?.performDrag(with: event)
    }

    override func draw(_ dirtyRect: NSRect) {
        let size = GlassMetrics.gripBarSize
        let bar = NSRect(
            x: bounds.midX - size.width / 2,
            y: bounds.midY - size.height / 2,
            width: size.width,
            height: size.height
        )
        NSColor.white.withAlphaComponent(GlassMetrics.gripBarAlpha).setFill()
        NSBezierPath(roundedRect: bar, xRadius: 2, yRadius: 2).fill()
    }
}
