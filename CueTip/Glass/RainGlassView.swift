import AppKit
import MetalKit

/// Frozen glass keeps its last frame on screen and draws nothing.
enum GlassAnimation { case running, frozen }

@MainActor
final class RainGlassView: MTKView {
    let renderer: GlassRenderer
    var onHoverChange: ((GlassHover) -> Void)?

    /// The last frame no longer fits: the view became visible, or its size or backing scale changed.
    var onFrameStale: (() -> Void)?
    var animation: GlassAnimation = .running {
        didSet { syncPause() }
    }

    private var hoverArea: NSTrackingArea?
    private var occlusionObserver: NSObjectProtocol?

    /// `startTime` is where the rain's clock starts, in seconds.
    convenience init?(glassFrame frame: NSRect, framesPerSecond: Int = GlassMetrics.preferredFramesPerSecond,
                      startTime: Double = 0) {
        guard let device = MTLCreateSystemDefaultDevice() else {
            NSLog("cue-tip: glass renderer unavailable (no Metal device)")
            return nil
        }
        guard let renderer = GlassRenderer(device: device, colorPixelFormat: .bgra8Unorm, startTime: startTime) else { return nil }
        self.init(frame: frame, device: device, renderer: renderer)
        preferredFramesPerSecond = framesPerSecond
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

    override func setFrameSize(_ newSize: NSSize) {
        let oldSize = frame.size
        super.setFrameSize(newSize)
        if newSize != oldSize { onFrameStale?() }
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        onFrameStale?()
    }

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

    private func syncPause() {
        let isVisible = window?.occlusionState.contains(.visible) ?? false
        isPaused = !isVisible || animation == .frozen
    }

    private func syncPauseToOcclusion() {
        syncPause()
        guard let window, window.occlusionState.contains(.visible) else {
            // A hidden window does not reliably get mouseExited, so clear hover here.
            onHoverChange?(.outside)
            return
        }
        onFrameStale?()
        let pointer = convert(window.mouseLocationOutsideOfEventStream, from: nil)
        onHoverChange?(bounds.contains(pointer) ? .inside : .outside)
    }
}
