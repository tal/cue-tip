import AppKit
import Foundation
import simd

/// On/off switch for glass features and tunables. The String rawValue is what UserDefaults stores;
/// `shaderValue` is what the Metal uniforms carry (GLASS_FEATURE_* in GlassShaderCommon.h).
enum GlassFeature: String {
    case on, off

    var shaderValue: UInt32 {
        switch self {
        case .off: return 0
        case .on: return 1
        }
    }
}

enum GlassMotion: UInt32 { case animated = 0, still = 1 }
enum GlassTransparency: UInt32 { case glass = 0, smoked = 1 }
enum GlassMaskReset: UInt32 { case keep = 0, clear = 1 }
enum GlassHover { case outside, inside }

enum GlassPlaybackPhase {
    case playing, pausedOrIdle

    init(_ status: PlaybackStatus) {
        switch status {
        case .loading, .playing: self = .playing
        case .paused, .idle, .failed: self = .pausedOrIdle
        }
    }
}

/// Pane space (points, y-up, origin bottom-left of the glass view).
enum GlassBrushStroke {
    case idle
    case segment(from: CGPoint, to: CGPoint)
}

enum GlassMetrics {
    static let cornerRadius: CGFloat = 22
    static let gripHitHeight: CGFloat = 20
    static let gripHitWidth: CGFloat = 120
    static let gripBarSize = NSSize(width: 44, height: 4)
    static let gripBarAlpha: CGFloat = 0.28
    static let wipeStartDistance: CGFloat = 4
    static let fogEaseRate: Float = 2.5
    /// Ease rate used while paused or idle and the fog is still rising back towards its target.
    static let pausedFogReturnRate: Float = 6
    static let pausedFogFactor: Float = 1.6
    static let hoverFogFactor: Float = 0.35
    static let maxFrameDelta: Double = 0.1
    static let preferredFramesPerSecond = 60
    static let maskThreadgroupSize = 16
}

/// Per-frame input that GlassController hands to the renderer.
struct GlassFrameInput {
    var settings: GlassSettings
    var fog: Float
    var motion: GlassMotion
    var transparency: GlassTransparency
    var textBand: CGRect
    var brush: GlassBrushStroke
    /// nil when no reading provider is installed: everything renders exactly as phase 1.
    var reading: GlassReadingInput?
}

/// What the reading pane hands the glass every frame. All geometry is in glass-view coordinates:
/// points, y-up, origin at the bottom-left of RainGlassView (the shader's pane space).
struct GlassReadingInput {
    /// Current word box. nil = no glow.
    var wordRect: CGRect?
    /// Current line box. nil = no wiper stamp (and no ridge).
    var lineRect: CGRect?
    /// Where the wiped band starts: the pane's left edge. The mask fades in just left of it, out of sight.
    var lineStartX: CGFloat
    /// X of the wiper blade's centre on the current line (spoken point + wiperLead); top and bottom lean ±wiperSlant.
    var wiperX: CGFloat
    /// Bright ridge + dark line at the wiper edge (only meaningful while lineRect is non-nil).
    var ridge: GlassFeature
    /// Whole points the text moved up since the previous frame; the wipe mask scrolls with it.
    var shiftY: CGFloat

    static let none = GlassReadingInput(wordRect: nil, lineRect: nil, lineStartX: 0, wiperX: 0, ridge: .off, shiftY: 0)
}

// MARK: - Shader struct mirrors (see GlassShaderCommon.h)

struct MaskUniforms {
    var brush = SIMD4<Float>(repeating: 0)
    var lineRect = SIMD4<Float>(repeating: 0)
    var maskWidth: Float = 0
    var maskHeight: Float = 0
    var dt: Float = 0
    var rebeadSeconds: Float = 7
    var shiftY: Float = 0
    var wiperX: Float = 0
    var lineStartX: Float = 0
    var sweepX: Float = 0
    var brushMode: UInt32 = GlassFeature.off.shaderValue
    var wiperMode: UInt32 = GlassFeature.off.shaderValue
    var sweepMode: UInt32 = GlassFeature.off.shaderValue
    var clearMode: UInt32 = GlassMaskReset.keep.rawValue
    var wiperSlant: Float = 5
    var _pad0: UInt32 = 0
    var _pad1: UInt32 = 0
    var _pad2: UInt32 = 0
}

struct GlassUniforms {
    var textBand = SIMD4<Float>(repeating: 0)
    var wordRect = SIMD4<Float>(repeating: 0)
    var lineRect = SIMD4<Float>(repeating: 0)
    var time: Float = 0
    var scale: Float = 2
    var paneWidth: Float = 0
    var paneHeight: Float = 0
    var drawableWidth: Float = 0
    var drawableHeight: Float = 0
    var cornerRadius: Float = 22
    var rain: Float = 0
    var dropSize: Float = 0.67
    var fog: Float = 0
    var frost: Float = 0
    var tint: Float = 0
    var beadDarkness: Float = 0.8
    var runningDropFrequency: Float = 0
    var wiperX: Float = 0
    var sweepX: Float = 0
    var motionMode: UInt32 = GlassMotion.animated.rawValue
    var transparencyMode: UInt32 = GlassTransparency.glass.rawValue
    var wordMode: UInt32 = GlassFeature.off.shaderValue
    var wiperMode: UInt32 = GlassFeature.off.shaderValue
    var sweepMode: UInt32 = GlassFeature.off.shaderValue
    var wiperSlant: Float = 5
    var glowStrength: Float = 1
    var _pad2: UInt32 = 0
    // Haze brightness, haze warmth, surface grain and edge sheen.
    var background = SIMD4<Float>(0.24, 0, 1, 1)
    /// RGB of the light behind the current word; w is unused.
    var glowColor = SIMD4<Float>(repeating: 0)
}

extension SIMD4 where Scalar == Float {
    /// (x, y, w, h)
    init(_ rect: CGRect) {
        self.init(Float(rect.origin.x), Float(rect.origin.y), Float(rect.size.width), Float(rect.size.height))
    }
}
