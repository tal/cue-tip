// GlassShaderCommon.h
// Shared Metal declarations for the rainy-glass reading pane.
// Included by WipeMask.metal and RainGlass.metal. Not a compiled source on its own.
//
// The uniform structs are mirrored by hand in Glass/GlassUniforms.swift. Field order,
// types and padding must match exactly (MaskUniforms = 112 bytes, GlassUniforms = 192 bytes).
//
// Coordinates: "pane space" is points, y-up, origin at the bottom-left of RainGlassView.
// Rects are float4(x, y, w, h) with (x, y) the bottom-left corner.

#pragma once
#include <metal_stdlib>
using namespace metal;

// Mode constants. These must equal GlassFeature.shaderValue and the rawValues of
// GlassMotion, GlassTransparency and GlassMaskReset.
#define GLASS_FEATURE_OFF          0u
#define GLASS_FEATURE_ON           1u
#define GLASS_MOTION_ANIMATED      0u
#define GLASS_MOTION_STILL         1u
#define GLASS_TRANSPARENCY_GLASS   0u
#define GLASS_TRANSPARENCY_SMOKED  1u
#define GLASS_MASK_KEEP            0u
#define GLASS_MASK_CLEAR           1u
#define GLASS_WATER_OFF            0u
#define GLASS_WATER_SETTLE         1u
#define GLASS_WATER_DEPOSIT        2u
#define GLASS_SWEEP_RIGHT          0u
#define GLASS_SWEEP_LEFT           1u
// The switch wipe's blade swings on an arm pivoted this many pane heights below the pane's bottom edge, centred.
// Must equal GlassSweepGeometry.pivotDepth in GlassUniforms.swift.
#define GLASS_SWEEP_PIVOT_DEPTH    1.25f

// 112 bytes, stride 112, alignment 16
struct MaskUniforms {
    float4 brush;          //  0  prev.xy, cur.xy in pane space; used only when brushMode == ON
    float4 lineRect;       // 16  current line rect in pane space; used only when wiperMode == ON
    float  maskWidth;      // 32  mask texture width in texels (= ceil(pane width pts))
    float  maskHeight;     // 36  mask texture height in texels (= ceil(pane height pts))
    float  dt;             // 40  seconds since last frame, already clamped to <= 0.1
    float  rebeadSeconds;  // 44  seconds for a fully wiped texel to decay from 1 to 0 (default 7)
    float  shiftY;         // 48  whole points the text moved up this frame (0 without a reading provider)
    float  wiperX;         // 52  wiper blade centre x, pane space
    float  lineStartX;     // 56  left edge of the wiped band, pane space
    float  sweepAngle;     // 60  switch wipe: blade angle this frame, radians from upright, + toward +x (sweepPivot)
    uint   brushMode;      // 64  GLASS_FEATURE_*
    uint   wiperMode;      // 68  GLASS_FEATURE_* (ON while a current line is supplied)
    uint   sweepMode;      // 72  GLASS_FEATURE_* (ON while the switch-wipe blade is on screen)
    uint   clearMode;      // 76  GLASS_MASK_*  (CLEAR on first frame / after mask texture (re)creation)
    float  wiperArc;       // 80  bow of the wiper's sweep across the pane, pts (default 16); see wiperSpace
    float  wiperPrevX;     // 84  wiperX of the previous frame; equals wiperX when the blade did not move forward
    uint   waterMode;      // 88  GLASS_WATER_*: OFF clears left-over water (Reduce Motion, Line wiper Off);
                           //     SETTLE lets it run and dry; DEPOSIT also lets the moving blade leave more
    float  dripClock;      // 92  seconds, the glass clock wrapped to GlassMetrics.dripClockPeriod; moves the drips
    float  wetness;        // 96  0…1, how wet the glass is (rain and condensation); scales the water the blade moves
    float  sweepPrevAngle; // 100 sweepAngle of the previous frame; equals sweepAngle on the first frame of a pass
    uint   sweepDirection; // 104 GLASS_SWEEP_*
    uint   _pad2;          // 108
};

// 192 bytes, stride 192, alignment 16
struct GlassUniforms {
    float4 textBand;              //   0  scroll view rect in pane space (x,y,w,h); band = [y, y+h]
    float4 wordRect;              //  16  current word rect, pane space; used only when wordMode == ON
    float4 lineRect;              //  32  current line rect, pane space; used only when wiperMode == ON
    float  time;                  //  48  seconds, CPU-accumulated clock; advances only while motion is ANIMATED; never wrapped
    float  scale;                 //  52  backing scale, pixels per point (drawableHeight / paneHeight)
    float  paneWidth;             //  56  pts (660)
    float  paneHeight;            //  60  pts (300)
    float  drawableWidth;         //  64  px
    float  drawableHeight;        //  68  px
    float  cornerRadius;          //  72  pts (22)
    float  rain;                  //  76  0…1, default .62
    float  dropSize;              //  80  .25…1, default .67 (bead radius scale = dropSize/.67)
    float  fog;                   //  84  EASED condensation 0…1 (CPU applies paused x1.6, hover x.35, easing)
    float  frost;                 //  88  0…1, default .15: uniform milky haze ("blur" stand-in)
    float  tint;                  //  92  0….6, default .26: glass dim; base K = 1 - tint (mockup .74)
    float  beadDarkness;          //  96  .4…1, default .80: brightness multiplier of what a bead shows (mockup .80)
    float  runningDropFrequency;  // 100  0…1, default .5: replaces the .5 in `h11(..) < uRain*.5`
    float  wiperX;                // 104  wiper blade centre x, pane space
    float  sweepAngle;            // 108  switch wipe: blade angle, radians (see sweepPivot)
    uint   motionMode;            // 112  GLASS_MOTION_*
    uint   transparencyMode;      // 116  GLASS_TRANSPARENCY_*
    uint   wordMode;              // 120  GLASS_FEATURE_*: glow behind the current word
    uint   wiperMode;             // 124  GLASS_FEATURE_*: blade and the water it pushes (mask stamping is MaskUniforms.wiperMode)
    uint   sweepMode;             // 128  GLASS_FEATURE_* (ON while the switch-wipe blade is on screen)
    float  wiperArc;              // 132  bow of the wiper's sweep across the pane, pts (default 16); see wiperSpace
    float  glowStrength;          // 136  word glow multiplier, 0…2 (default 1)
    float  lineStartX;            // 140  left edge of the wiped band, pane space
    float4 background;           // 144  haze brightness, haze warmth, surface grain and edge sheen
    float4 glowColor;            // 160  rgb of the light behind the current word; w unused
    float  wetness;              // 176  same as MaskUniforms.wetness
    uint   sweepDirection;       // 180  GLASS_SWEEP_*
    uint   _pad4;                // 184
    uint   _pad5;                // 188
};

static_assert(sizeof(MaskUniforms) == 112, "MaskUniforms must be 112 bytes to match GlassUniforms.swift");
static_assert(sizeof(GlassUniforms) == 192, "GlassUniforms must be 192 bytes to match GlassUniforms.swift");

// ---- Helpers. All `static inline`: this header is included by two .metal files. ----
// Hashes stay in float (never half): they rely on fract() of large products.

// rainglass.html COMMON h11, verbatim.
static inline float h11(float p) {
    p = fract(p * .1031);
    p *= p + 33.33;
    p *= p + p;
    return fract(p);
}

// rainglass.html COMMON h12, verbatim.
static inline float h12(float2 p) {
    float3 p3 = fract(float3(p.xyx) * .1031);
    p3 += dot(p3, p3.yzx + 33.33);
    return fract((p3.x + p3.y) * p3.z);
}

// rainglass.html COMMON h22, verbatim.
static inline float2 h22(float2 p) {
    float3 p3 = fract(float3(p.xyx) * float3(.1031, .1030, .0973));
    p3 += dot(p3, p3.yzx + 33.33);
    return fract((p3.xx + p3.yz) * p3.zy);
}

// GLSL-style smoothstep that is well defined with reversed edges (e0 > e1).
// Metal's smoothstep is undefined for e0 >= e1, and the mockup uses reversed edges a lot.
// Use this INSTEAD of smoothstep everywhere.
static inline float ss(float e0, float e1, float x) {
    float t = clamp((x - e0) / (e1 - e0), 0.0, 1.0);
    return t * t * (3.0 - 2.0 * t);
}

// GLSL mod: result has the sign of y (Metal fmod follows the sign of x).
static inline float glsl_mod(float x, float y) {
    return x - y * floor(x / y);
}

// Rounded-box signed distance. rainglass.html COMMON sdRB, verbatim.
static inline float sdRB(float2 p, float2 b, float r) {
    float2 q = abs(p) - b + r;
    return length(max(q, 0.0)) + min(max(q.x, q.y), 0.0) - r;
}

// Distance to segment a-b. rainglass.html FS_MASK sdSeg, verbatim.
static inline float sdSeg(float2 p, float2 a, float2 b) {
    float2 pa = p - a, ba = b - a;
    float h = clamp(dot(pa, ba) / max(dot(ba, ba), 1e-4), 0.0, 1.0);
    return length(pa - ba * h);
}

// Bilinear value noise, 0…1.
static inline float vnoise(float2 p) {
    float2 i = floor(p);
    float2 f = p - i;
    f = f * f * (3.0 - 2.0 * f);
    return mix(mix(h12(i), h12(i + float2(1.0, 0.0)), f.x),
               mix(h12(i + float2(0.0, 1.0)), h12(i + float2(1.0, 1.0)), f.x), f.y);
}

// ---- Line wiper geometry ----
// The squeegee swings on an arm whose pivot is far below the pane, under its middle, so the glass only shows a
// shallow piece of the circle. `arc` is the height of that piece over the pane's width, which sets the arm's length:
// R = W^2 / (8 arc), about 3400pt for the 660pt pane at 16pt. The path is centred on the line: arc/2 above it in the
// middle, arc/2 below at the pane's edges. Below 0.01pt it is a straight, upright pull.
//
// The blade is long enough that the bow never uncovers the line's ends, but everything it does (wiping, its water,
// its visible part) is clipped to the line and a 7pt margin, so the lines above and below stay fogged.

#define WIPER_MARGIN 7.0

// Half the blade's length: the line, the margin, and the bow.
// Switch wipe: the blade is a ray from this pivot, centred below the pane, at sweepAngle from upright.
static inline float2 sweepPivot(float paneWidth, float paneHeight) {
    return float2(paneWidth * 0.5, -GLASS_SWEEP_PIVOT_DEPTH * paneHeight);
}

// Angle of q seen from the pivot, radians from upright, + toward +x. Comparable with sweepAngle.
static inline float sweepAngleOf(float2 q, float2 pivot) {
    float2 r = q - pivot;
    return atan2(r.x, r.y);
}

static inline float wiperHalfLength(float4 lineRect, float arc) {
    return lineRect.w * 0.5 + WIPER_MARGIN + arc * 0.5;
}

static inline float wiperArmLength(float paneWidth, float arc) {
    return paneWidth * paneWidth / (8.0 * max(arc, 0.01));
}

// q in blade coordinates, pts. x: distance ahead of the blade (negative = already wiped). y: position along the
// blade from its middle, positive towards its upper end.
static inline float2 wiperSpace(float2 q, float4 lineRect, float wiperX, float paneWidth, float arc) {
    float e = q.y - (lineRect.y + lineRect.w * 0.5) - arc * 0.5;
    if (arc < 0.01) {
        return float2(q.x - wiperX, e);
    }
    float R = wiperArmLength(paneWidth, arc);
    float2 d = float2(q.x - paneWidth * 0.5, R + e);            // from the pivot
    float along = (d.x * d.x + 2.0 * R * e + e * e) / (length(d) + R);   // length(d) - R without cancellation
    float bx = wiperX - paneWidth * 0.5;
    float2 blade = float2(bx, sqrt(max(R * R - bx * bx, 1.0))) / R;
    return float2(d.x * blade.y - d.y * blade.x, along);
}

// How far q is inside the glass the blade sweeps, pts (negative outside): the blade's own ends, or the line
// plus its margin, whichever is nearer.
static inline float wiperReach(float2 q, float2 b, float4 lineRect, float arc) {
    float toEnd = wiperHalfLength(lineRect, arc) - abs(b.y);
    float toSlab = min(q.y - (lineRect.y - WIPER_MARGIN), lineRect.y + lineRect.w + WIPER_MARGIN - q.y);
    return min(toEnd, toSlab);
}

// The part of the blade on the glass at wiperX, in its own y (see wiperSpace): (lower end, upper end).
static inline float2 wiperEnds(float4 lineRect, float wiperX, float paneWidth, float arc) {
    float hl = wiperHalfLength(lineRect, arc);
    float yc = lineRect.y + lineRect.w * 0.5;
    float pathY = yc + arc * 0.5;
    if (arc >= 0.01) {
        float R = wiperArmLength(paneWidth, arc);
        float bx = wiperX - paneWidth * 0.5;
        pathY -= bx * bx / (R + sqrt(max(R * R - bx * bx, 0.0)));   // R - sqrt(R^2 - bx^2), the drop of the path
    }
    return float2(max(-hl, lineRect.y - WIPER_MARGIN - pathY),
                  min(hl, lineRect.y + lineRect.w + WIPER_MARGIN - pathY));
}

// Water gathered so far on this line, 0…1: how far the blade has come, times how wet the glass is.
// An approximation: it does not know which glass was already wiped by a finger or the blade.
static inline float wiperLoad(float wiperX, float startX, float paneWidth, float wetness) {
    return sqrt(clamp((wiperX - startX) / max(paneWidth, 1.0), 0.0, 1.0)) * wetness;
}
