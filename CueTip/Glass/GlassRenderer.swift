import Metal
import MetalKit
import QuartzCore

/// The compiled shaders, built once and shared by the pane and every response card.
@MainActor
private struct GlassPipelines {
    let mask: MTLComputePipelineState
    let render: MTLRenderPipelineState

    private static var cached: (device: UInt64, format: MTLPixelFormat, pipelines: GlassPipelines)?

    static func shared(device: MTLDevice, colorPixelFormat: MTLPixelFormat) -> GlassPipelines? {
        if let cached, cached.device == device.registryID, cached.format == colorPixelFormat { return cached.pipelines }
        guard let library = device.makeDefaultLibrary() else {
            NSLog("cue-tip: glass renderer unavailable (no default Metal library)")
            return nil
        }
        guard let maskFn = library.makeFunction(name: "wipeMaskUpdate"),
              let vertexFn = library.makeFunction(name: "glassVertex"),
              let fragmentFn = library.makeFunction(name: "glassFragment") else {
            NSLog("cue-tip: glass renderer unavailable (missing shader function)")
            return nil
        }
        let desc = MTLRenderPipelineDescriptor()
        desc.vertexFunction = vertexFn
        desc.fragmentFunction = fragmentFn
        desc.colorAttachments[0].pixelFormat = colorPixelFormat
        desc.colorAttachments[0].isBlendingEnabled = false
        do {
            let pipelines = GlassPipelines(mask: try device.makeComputePipelineState(function: maskFn),
                                           render: try device.makeRenderPipelineState(descriptor: desc))
            cached = (device.registryID, colorPixelFormat, pipelines)
            return pipelines
        } catch {
            NSLog("cue-tip: glass renderer unavailable (%@)", error.localizedDescription)
            return nil
        }
    }
}

@MainActor
final class GlassRenderer: NSObject, MTKViewDelegate {
    /// Called once per draw with the clamped dt (seconds). Returning nil skips the frame.
    var frameInputProvider: ((Float) -> GlassFrameInput?)?

    private let device: MTLDevice
    private let queue: MTLCommandQueue
    private let maskPipeline: MTLComputePipelineState
    private let renderPipeline: MTLRenderPipelineState

    private var masks: [MTLTexture] = []
    private var maskSize = (width: 0, height: 0)
    private var current = 0
    /// Text scroll (whole points) reported by a frame that was dropped before its mask pass ran.
    private var pendingShiftY: Float = 0

    /// Where the wiper was last frame, and on which line; nil while there is none. It leaves water only on the glass
    /// it crossed since, on that same line.
    private var lastWiper: (line: Int?, x: Float)?
    private var lastSweep: (angle: Float, direction: GlassSweepDirection)?

    private var lastTime: CFTimeInterval?
    private var clock: Double

    init?(device: MTLDevice, colorPixelFormat: MTLPixelFormat, startTime: Double) {
        // Must match GlassShaderCommon.h byte for byte; checked in every build configuration.
        precondition(MemoryLayout<MaskUniforms>.stride == 112, "MaskUniforms layout drifted from GlassShaderCommon.h")
        precondition(MemoryLayout<MaskUniforms>.offset(of: \MaskUniforms.brushMode) == 64, "MaskUniforms.brushMode offset")
        precondition(MemoryLayout<MaskUniforms>.offset(of: \MaskUniforms.wiperArc) == 80, "MaskUniforms.wiperArc offset")
        precondition(MemoryLayout<MaskUniforms>.offset(of: \MaskUniforms.wetness) == 96, "MaskUniforms.wetness offset")
        precondition(MemoryLayout<GlassUniforms>.stride == 192, "GlassUniforms layout drifted from GlassShaderCommon.h")
        precondition(MemoryLayout<GlassUniforms>.offset(of: \GlassUniforms.motionMode) == 112, "GlassUniforms.motionMode offset")
        precondition(MemoryLayout<GlassUniforms>.offset(of: \GlassUniforms.glowStrength) == 136, "GlassUniforms.glowStrength offset")
        precondition(MemoryLayout<GlassUniforms>.offset(of: \GlassUniforms.glowColor) == 160, "GlassUniforms.glowColor offset")
        precondition(MemoryLayout<GlassUniforms>.offset(of: \GlassUniforms.wetness) == 176, "GlassUniforms.wetness offset")
        self.device = device

        self.clock = startTime
        guard let pipelines = GlassPipelines.shared(device: device, colorPixelFormat: colorPixelFormat) else { return nil }
        maskPipeline = pipelines.mask
        renderPipeline = pipelines.render
        guard let q = device.makeCommandQueue() else {
            NSLog("cue-tip: glass renderer unavailable (no command queue)")
            return nil
        }
        queue = q
        super.init()
    }

    func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {}

    private func makeMasks(width: Int, height: Int) {
        let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rg16Float, width: width, height: height, mipmapped: false)
        desc.usage = [.shaderRead, .shaderWrite]
        desc.storageMode = .private
        let pair = (0..<2).compactMap { _ in device.makeTexture(descriptor: desc) }
        masks = pair.count == 2 ? pair : []
        maskSize = (width, height)
        current = 0
    }

    func draw(in view: MTKView) {
        let now = CACurrentMediaTime()
        let dt: Double
        if let last = lastTime {
            dt = min(max(now - last, 0), GlassMetrics.maxFrameDelta)
        } else {
            dt = 0
        }
        lastTime = now

        guard let input = frameInputProvider?(Float(dt)) else { return }
        if input.motion == .animated { clock += dt }

        let bounds = view.bounds
        let w = max(Int(ceil(bounds.width)), 1)
        let h = max(Int(ceil(bounds.height)), 1)
        var reset: GlassMaskReset = .keep
        if masks.isEmpty || maskSize.width != w || maskSize.height != h {
            makeMasks(width: w, height: h)
            reset = .clear
        }
        var reading = ReadingUniforms(input: input)
        // The provider has already consumed this frame's text scroll; if the frame is dropped, apply it next time.
        reading.shiftY += pendingShiftY
        pendingShiftY = 0
        if reset == .clear { reading.shiftY = 0 }
        guard masks.count == 2, let cmd = queue.makeCommandBuffer() else {
            pendingShiftY = reading.shiftY
            return
        }

        // Mask pass
        let prev = masks[current]
        let next = masks[1 - current]
        var mu = MaskUniforms()
        mu.maskWidth = Float(w)
        mu.maskHeight = Float(h)
        mu.dt = Float(dt)
        mu.rebeadSeconds = input.settings.rebeadSeconds
        mu.clearMode = reset.rawValue
        if case .segment(let a, let b) = input.brush {
            mu.brushMode = GlassFeature.on.shaderValue
            mu.brush = SIMD4<Float>(Float(a.x), Float(a.y), Float(b.x), Float(b.y))
        }
        mu.wiperArc = reading.wiperArc
        mu.shiftY = reading.shiftY
        mu.wiperX = reading.wiperX
        mu.lineStartX = reading.lineStartX
        mu.lineRect = reading.lineRect
        mu.wiperMode = reading.stamp.shaderValue
        let wetness = GlassMetrics.wetness(rain: input.settings.rain, fog: input.fog)
        mu.wetness = wetness
        mu.dripClock = Float(clock.truncatingRemainder(dividingBy: GlassMetrics.dripClockPeriod))
        switch (input.settings.lineWiper, input.motion, reading.ridge) {
        case (.on, .animated, .on): mu.waterMode = GlassWater.deposit.rawValue
        case (.on, .animated, .off): mu.waterMode = GlassWater.settle.rawValue
        case (.off, _, _), (_, .still, _): mu.waterMode = GlassWater.off.rawValue
        }
        // Another line, or moving left on this one (a seek back): nothing was crossed.
        if let last = lastWiper, last.line == reading.line {
            mu.wiperPrevX = min(last.x, reading.wiperX)
        } else {
            mu.wiperPrevX = reading.wiperX
        }
        switch reading.stamp {
        case .on: lastWiper = (reading.line, reading.wiperX)
        case .off: lastWiper = nil
        }
        // Switch wipe: prevAngle = angle on the first frame of a pass (or after a direction change), so only glass crossed counts.
        mu.sweepMode = reading.sweep.shaderValue
        mu.sweepAngle = reading.sweepAngle
        mu.sweepDirection = reading.sweepDirection.rawValue
        switch reading.sweep {
        case .on:
            if let last = lastSweep, last.direction == reading.sweepDirection {
                mu.sweepPrevAngle = last.angle
            } else {
                mu.sweepPrevAngle = reading.sweepAngle
            }
            lastSweep = (reading.sweepAngle, reading.sweepDirection)
        case .off:
            mu.sweepPrevAngle = reading.sweepAngle
            lastSweep = nil
        }
        if let enc = cmd.makeComputeCommandEncoder() {
            enc.setComputePipelineState(maskPipeline)
            enc.setTexture(prev, index: 0)
            enc.setTexture(next, index: 1)
            enc.setBytes(&mu, length: MemoryLayout<MaskUniforms>.stride, index: 0)
            let g = GlassMetrics.maskThreadgroupSize
            enc.dispatchThreadgroups(MTLSize(width: (w + g - 1) / g, height: (h + g - 1) / g, depth: 1),
                                     threadsPerThreadgroup: MTLSize(width: g, height: g, depth: 1))
            enc.endEncoding()
        }
        current = 1 - current

        // Composite pass
        if let pass = view.currentRenderPassDescriptor, let drawable = view.currentDrawable,
           let enc = cmd.makeRenderCommandEncoder(descriptor: pass) {
            var u = GlassUniforms()
            u.textBand = SIMD4<Float>(input.textBand)
            u.time = Float(clock)
            u.scale = Float(view.drawableSize.height / max(bounds.height, 1))
            u.paneWidth = Float(bounds.width)
            u.paneHeight = Float(bounds.height)
            u.drawableWidth = Float(view.drawableSize.width)
            u.drawableHeight = Float(view.drawableSize.height)
            u.cornerRadius = Float(input.cornerRadius)
            u.rain = input.settings.rain
            u.dropSize = input.settings.dropSize
            u.fog = input.fog
            u.frost = input.settings.frost
            u.tint = input.settings.tint
            u.background = SIMD4(input.settings.hazeBrightness, input.settings.hazeWarmth,
                                 input.settings.surfaceGrain, input.settings.edgeSheen)
            u.beadDarkness = input.settings.beadDarkness
            u.runningDropFrequency = input.settings.runningDropFrequency
            u.motionMode = input.motion.rawValue
            u.transparencyMode = input.transparency.rawValue
            u.wiperArc = reading.wiperArc
            u.glowStrength = reading.glowStrength
            u.glowColor = SIMD4(SIMD3<Float>(input.settings.highlight.glow), 0)
            u.wetness = wetness
            u.wordRect = reading.wordRect
            u.wordMode = reading.glow.shaderValue
            u.lineRect = reading.lineRect
            u.wiperX = reading.wiperX
            u.lineStartX = reading.lineStartX
            u.wiperMode = reading.ridge.shaderValue
            u.sweepMode = reading.sweep.shaderValue
            u.sweepAngle = reading.sweepAngle
            u.sweepDirection = reading.sweepDirection.rawValue
            enc.setRenderPipelineState(renderPipeline)
            enc.setFragmentBytes(&u, length: MemoryLayout<GlassUniforms>.stride, index: 0)
            enc.setFragmentTexture(next, index: 0)
            enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
            enc.endEncoding()
            cmd.present(drawable)
        }
        cmd.commit()
    }
}

/// GlassReadingInput mapped onto shader values. With no reading input every mode is off and
/// shiftY is 0, so both passes behave exactly as in phase 1.
private struct ReadingUniforms {
    var glow: GlassFeature = .off
    var stamp: GlassFeature = .off
    var ridge: GlassFeature = .off
    var wordRect = SIMD4<Float>(repeating: 0)
    var lineRect = SIMD4<Float>(repeating: 0)
    var wiperX: Float = 0
    var lineStartX: Float = 0
    var shiftY: Float = 0
    var line: Int?
    var sweepAngle: Float = 0
    var sweepDirection: GlassSweepDirection = .rightward
    var sweep: GlassFeature = .off
    var wiperArc: Float
    var glowStrength: Float

    init(input: GlassFrameInput) {
        wiperArc = input.settings.wiperArc
        glowStrength = input.settings.glowStrength
        guard let reading = input.reading else { return }
        // A moving effect: never under Reduce Motion.
        if case .blade(let angle, let direction) = reading.sweep, input.motion == .animated {
            sweep = .on
            sweepAngle = Float(angle)
            sweepDirection = direction
        }
        shiftY = Float(reading.shiftY.rounded())
        if let word = reading.wordRect, !word.isEmpty {
            glow = .on
            wordRect = SIMD4<Float>(word)
        }
        if let line = reading.lineRect, !line.isEmpty {
            stamp = .on
            lineRect = SIMD4<Float>(line)
            wiperX = Float(reading.wiperX)
            lineStartX = Float(reading.lineStartX)
            self.line = reading.line
            // The blade and its water are a moving effect: never under Reduce Motion or with the wiper off.
            switch (reading.ridge, input.settings.lineWiper, input.motion) {
            case (.on, .on, .animated): ridge = .on
            default: ridge = .off
            }
        }
    }
}
