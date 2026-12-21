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

enum GlassMotion: UInt32 {
    case animated = 0, still = 1

    @MainActor static var current: GlassMotion {
        NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? .still : .animated
    }
}

enum GlassTransparency: UInt32 {
    case glass = 0, smoked = 1

    @MainActor static var current: GlassTransparency {
        NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency ? .smoked : .glass
    }
}

enum GlassMaskReset: UInt32 { case keep = 0, clear = 1 }
/// What the wipe mask does with the water the line wiper leaves (GLASS_WATER_* in GlassShaderCommon.h).
enum GlassWater: UInt32 {
    /// None: Reduce Motion or the line wiper is off. Any left over is cleared.
    case off = 0
    /// Left-over water runs and dries; the blade adds none.
    case settle = 1
    /// The moving blade leaves streaks and edge water too.
    case deposit = 2
}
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
    /// The drips' clock wraps at this many seconds, so Float keeps sub-frame precision however long the glass runs.
    static let dripClockPeriod: Double = 256

    /// How wet the glass looks, 0…1, from rain and the eased condensation: how much water the line wiper moves.
    static func wetness(rain: Float, fog: Float) -> Float {
        min(max(rain * 1.2 + fog * 0.6, 0), 1)
    }
}

/// Condensation on a piece of glass, easing towards what its playback phase and hover call for.
struct GlassFog {
    private(set) var level: Float

    init(condensation: Float, phase: GlassPlaybackPhase, hover: GlassHover) {
        level = Self.target(condensation: condensation, phase: phase, hover: hover)
    }

    mutating func advance(dt: Float, condensation: Float, phase: GlassPlaybackPhase, hover: GlassHover) {
        let target = Self.target(condensation: condensation, phase: phase, hover: hover)
        level += (target - level) * min(1, dt * easeRate(towards: target, phase: phase))
    }

    /// Whether the fog is close enough to its target that easing further would not show.
    func isSettled(condensation: Float, phase: GlassPlaybackPhase, hover: GlassHover) -> Bool {
        abs(Self.target(condensation: condensation, phase: phase, hover: hover) - level) < 0.005
    }

    /// Fog clears at the normal rate, but while paused or idle it comes back faster.
    private func easeRate(towards target: Float, phase: GlassPlaybackPhase) -> Float {
        switch phase {
        case .pausedOrIdle where target > level: return GlassMetrics.pausedFogReturnRate
        case .playing, .pausedOrIdle: return GlassMetrics.fogEaseRate
        }
    }

    private static func target(condensation: Float, phase: GlassPlaybackPhase, hover: GlassHover) -> Float {
        let phaseFactor: Float
        switch phase {
        case .playing: phaseFactor = 1
        case .pausedOrIdle: phaseFactor = GlassMetrics.pausedFogFactor
        }
        let hoverFactor: Float
        switch hover {
        case .inside: hoverFactor = GlassMetrics.hoverFogFactor
        case .outside: hoverFactor = 1
        }
        return min(1, condensation * phaseFactor * hoverFactor)
    }
}

/// Per-frame input that GlassController (the pane) or CardGlass (a response card) hands to the renderer.
struct GlassFrameInput {
    var settings: GlassSettings
    var cornerRadius: CGFloat
    var fog: Float
    var motion: GlassMotion
    var transparency: GlassTransparency
    var textBand: CGRect
    var brush: GlassBrushStroke
    /// nil when no reading provider is installed: everything renders exactly as phase 1.
    var reading: GlassReadingInput?
}

/// Which way the switch-wipe blade is travelling. Raw values match GLASS_SWEEP_* in GlassShaderCommon.h.
enum GlassSweepDirection: UInt32 { case rightward = 0, leftward = 1 }

/// The switch wipe: a long blade across the whole pane, swinging about a pivot below it like a windscreen wiper.
/// The angle is in radians from upright, positive toward +x (see GlassSweepGeometry).
enum GlassSweep {
    case none
    case blade(angle: CGFloat, direction: GlassSweepDirection)
}

/// Where the switch-wipe blade pivots, in pane space (glass-view points, y-up). Mirrors sweepPivot and
/// sweepAngleOf in GlassShaderCommon.h.
struct GlassSweepGeometry {
    /// Pane heights below the pane's bottom edge. Must equal GLASS_SWEEP_PIVOT_DEPTH.
    static let pivotDepth: CGFloat = 1.25

    let pivot: CGPoint

    init(pane: CGRect) {
        pivot = CGPoint(x: pane.midX, y: pane.minY - Self.pivotDepth * pane.height)
    }

    /// Angle of a pane point seen from the pivot.
    func angle(of point: CGPoint) -> CGFloat {
        atan2(point.x - pivot.x, point.y - pivot.y)
    }

    /// The point `distance` from the pivot along the blade at `angle`.
    func point(at angle: CGFloat, distance: CGFloat) -> CGPoint {
        CGPoint(x: pivot.x + sin(angle) * distance, y: pivot.y + cos(angle) * distance)
    }
}

/// What the reading pane hands the glass every frame. All geometry is in glass-view coordinates:
/// points, y-up, origin at the bottom-left of RainGlassView (the shader's pane space).
struct GlassReadingInput {
    /// Current word box. nil = no glow.
    var wordRect: CGRect?
    /// Current line box. nil = no wiper stamp (and no blade).
    var lineRect: CGRect?
    /// Where the wiped band starts: the pane's left edge. The mask fades in just left of it, out of sight.
    var lineStartX: CGFloat
    /// X of the wiper blade's centre on the current line (spoken point + wiperLead).
    var wiperX: CGFloat
    /// The blade and the water it pushes (only meaningful while lineRect is non-nil).
    var ridge: GlassFeature
    /// Whole points the text moved up since the previous frame; the wipe mask scrolls with it.
    var shiftY: CGFloat
    /// Index of the line in lineRect. The blade leaves water only on glass it crossed on the same line.
    var line: Int?
    /// The switch wipe's full-pane blade. Independent of lineRect.
    var sweep: GlassSweep

    static let none = GlassReadingInput(wordRect: nil, lineRect: nil, lineStartX: 0, wiperX: 0, ridge: .off, shiftY: 0, line: nil, sweep: .none)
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
    var sweepAngle: Float = 0
    var brushMode: UInt32 = GlassFeature.off.shaderValue
    var wiperMode: UInt32 = GlassFeature.off.shaderValue
    var sweepMode: UInt32 = GlassFeature.off.shaderValue
    var clearMode: UInt32 = GlassMaskReset.keep.rawValue
    var wiperArc: Float = 16
    var wiperPrevX: Float = 0
    var waterMode: UInt32 = GlassWater.off.rawValue
    var dripClock: Float = 0
    var wetness: Float = 0
    var sweepPrevAngle: Float = 0
    var sweepDirection: UInt32 = GlassSweepDirection.rightward.rawValue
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
    var sweepAngle: Float = 0
    var motionMode: UInt32 = GlassMotion.animated.rawValue
    var transparencyMode: UInt32 = GlassTransparency.glass.rawValue
    var wordMode: UInt32 = GlassFeature.off.shaderValue
    var wiperMode: UInt32 = GlassFeature.off.shaderValue
    var sweepMode: UInt32 = GlassFeature.off.shaderValue
    var wiperArc: Float = 16
    var glowStrength: Float = 1
    var lineStartX: Float = 0
    // Haze brightness, haze warmth, surface grain and edge sheen.
    var background = SIMD4<Float>(0.24, 0, 1, 1)
    /// RGB of the light behind the current word; w is unused.
    var glowColor = SIMD4<Float>(repeating: 0)
    var wetness: Float = 0
    var sweepDirection: UInt32 = GlassSweepDirection.rightward.rawValue
    var _pad4: UInt32 = 0
    var _pad5: UInt32 = 0
}

extension SIMD4 where Scalar == Float {
    /// (x, y, w, h)
    init(_ rect: CGRect) {
        self.init(Float(rect.origin.x), Float(rect.origin.y), Float(rect.size.width), Float(rect.size.height))
    }
}
