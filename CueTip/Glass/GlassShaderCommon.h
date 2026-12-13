// GlassShaderCommon.h
// Shared Metal declarations for the rainy-glass reading pane.
// Included by WipeMask.metal and RainGlass.metal. Not a compiled source on its own.
//
// The uniform structs are mirrored by hand in Glass/GlassUniforms.swift. Field order,
// types and padding must match exactly (MaskUniforms = 96 bytes, GlassUniforms = 144 bytes).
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

// 96 bytes, stride 96, alignment 16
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
    float  sweepX;         // 60  STUB: full-pane sweep front x, pane space; 0 now
    uint   brushMode;      // 64  GLASS_FEATURE_*
    uint   wiperMode;      // 68  GLASS_FEATURE_* (ON while a current line is supplied)
    uint   sweepMode;      // 72  GLASS_FEATURE_* (always OFF: switch wipe is out of scope)
    uint   clearMode;      // 76  GLASS_MASK_*  (CLEAR on first frame / after mask texture (re)creation)
    float  wiperSlant;       // 80  wiper blade lean, pts (default 5): xe = wiperX + wiperSlant*ny; centre at wiperX, top leads
    uint   _pad0;          // 84
    uint   _pad1;          // 88
    uint   _pad2;          // 92
};

// 176 bytes, stride 176, alignment 16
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
    float  sweepX;                // 108  STUB: 0
    uint   motionMode;            // 112  GLASS_MOTION_*
    uint   transparencyMode;      // 116  GLASS_TRANSPARENCY_*
    uint   wordMode;              // 120  GLASS_FEATURE_*: glow behind the current word
    uint   wiperMode;             // 124  GLASS_FEATURE_*: wiper ridge + dark line (mask stamping is MaskUniforms.wiperMode)
    uint   sweepMode;             // 128  GLASS_FEATURE_* (always OFF)
    float  wiperSlant;              // 132  wiper blade lean, pts (default 5); centre sits at wiperX
    float  glowStrength;          // 136  word glow multiplier, 0…2 (default 1)
    uint   _pad2;                 // 140
    float4 background;           // 144  haze brightness, haze warmth, surface grain and edge sheen
    float4 glowColor;            // 160  rgb of the light behind the current word; w unused
};

static_assert(sizeof(MaskUniforms) == 96, "MaskUniforms must be 96 bytes to match GlassUniforms.swift");
static_assert(sizeof(GlassUniforms) == 176, "GlassUniforms must be 176 bytes to match GlassUniforms.swift");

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
