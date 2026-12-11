import AppKit
import MetalKit

@MainActor
final class RainGlassView: MTKView {
    let renderer: GlassRenderer
    var onHoverChange: ((GlassHover) -> Void)?

    private var hoverArea: NSTrackingArea?
    private var occlusionObserver: NSObjectProtocol?

    convenience init?(glassFrame frame: NSRect) {
        guard let device = MTLCreateSystemDefaultDevice() else {
            NSLog("cue-tip: glass renderer unavailable (no Metal device)")
            return nil
        }
        guard let renderer = GlassRenderer(device: device, colorPixelFormat: .bgra8Unorm) else { return nil }
        self.init(frame: frame, device: device, renderer: renderer)
    }

    private init(frame: NSRect, device: MTLDevice, renderer: GlassRenderer) {
        self.renderer = renderer
        super.init(frame: frame, device: device)
        delegate = renderer
        colorPixelFormat = .bgra8Unorm
        clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
        framebufferOnly = true
        colorspace = CGColorSpace(name: CGColorSpace.sRGB)
        enableSetNeedsDisplay = false
        preferredFramesPerSecond = GlassMetrics.preferredFramesPerSecond
        isPaused = true
        wantsLayer = true
        layer?.isOpaque = false
        autoresizingMask = [.width, .height]
    }

    required init(coder: NSCoder) { fatalError("not used") }

    deinit {
        if let o = occlusionObserver { NotificationCenter.default.removeObserver(o) }
    }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override var mouseDownCanMoveWindow: Bool { false }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let a = hoverArea { removeTrackingArea(a) }
        let area = NSTrackingArea(rect: .zero,
                                  options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                                  owner: self, userInfo: nil)
        addTrackingArea(area)
        hoverArea = area
    }

    override func mouseEntered(with event: NSEvent) { onHoverChange?(.inside) }
    override func mouseExited(with event: NSEvent) { onHoverChange?(.outside) }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if let o = occlusionObserver {
            NotificationCenter.default.removeObserver(o)
            occlusionObserver = nil
        }
        if let window {
            occlusionObserver = NotificationCenter.default.addObserver(
                forName: NSWindow.didChangeOcclusionStateNotification, object: window, queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated { self?.syncPauseToOcclusion() }
            }
        }
        syncPauseToOcclusion()
    }

    private func syncPauseToOcclusion() {
        guard let window, window.occlusionState.contains(.visible) else {
            isPaused = true
            // A hidden window does not reliably get mouseExited, so clear hover here.
            onHoverChange?(.outside)
            return
        }
        isPaused = false
        let pointer = convert(window.mouseLocationOutsideOfEventStream, from: nil)
        onHoverChange?(bounds.contains(pointer) ? .inside : .outside)
    }
}
