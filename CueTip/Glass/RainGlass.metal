// RainGlass.metal
// Rainy-glass overlay for the floating reading pane, ported from
// /Users/tal/Documents/ideas/tts-reader/code/rainglass.html (FS_FINAL + COMMON).
//
// The view sits inside an NSVisualEffectView (behind-window blur), so the shader never
// sees the backdrop. It draws a premultiplied overlay on top of the real blur instead.
//
// ---------------------------------------------------------------------------------------
// APPROXIMATIONS (vs. the WebGL mockup)
// ---------------------------------------------------------------------------------------
// * Affine glass. Every mockup term is of the form col = soft*K + C, where `soft` is the
//   blurred backdrop. We track scalar K and float3 C and output premultiplied
//   float4(C, 1-K): the compositor then yields soft*K + C over the real blur. Terms that
//   used a tinted backdrop (soft*.10 in smoked glass) keep only their K part.
// * Refraction. The mockup samples a displaced, sharper, inverted backdrop at P+off
//   (blurBg(P+off,7,.8)). Without Screen Recording that is impossible. Each bead instead
//   darkens the real blur beneath it: K = beadDarkness * (1 - rimD*rimStrength), plus a
//   faked inversion term: darker at the bead's top, lighter at its bottom, like an
//   upside-down sky. The rim is heavier on the side facing the light. C holds only a
//   small, faint glint and a fainter caustic opposite it; the mockup's big glint and
//   lower-rim crescent made every drop read as a glossy plastic bead, so they were cut.
//   Lost: true displacement and inverted detail. Kept: the correct colour under the bead.
// * Blur strength. NSVisualEffectView has no blur radius. `frost` is a uniform milky haze
//   (K -> .55, C -> grey) standing in for a "blur" slider.
// * Tint. Mockup soft*.74 becomes base K = 1 - tint (default .26 -> .74). The wiped-glass
//   darkening (.42 in the mockup) is scaled by the same ratio: tintK * (.42/.74).
// * Bead darkness / rim. The mockup's .80 bead factor and .6 rim strength are driven by
//   one slider: rimStrength = clamp(.6 + (.80 - beadDarkness)*1.5, .15, .95).
// * Drop size (not in mockup): bead radius range mix(.10,.27) is scaled by dropSize/.67
//   and clamped to .33 so radius + jitter (<= .16) stays inside the cell. Cells stay 30/16/8.
// * Running drops (frequency not in mockup): `h11(..) < uRain*.5` uses runningDropFrequency
//   instead of .5. Running drops are hidden entirely under Reduce Motion (motion STILL).
// * Reduce Motion. The mockup multiplies time by 0, snapping beads to their t=0 layout.
//   Here the CPU clock simply stops advancing, so beads freeze where they are.
// * Clock. `time` is never wrapped (a wrap would pop every bead). After many hours of
//   continuous animation float precision in t*speed degrades slowly; acceptable.
// * Edge density. The mockup's 8..80pt edge falloff was tuned for a 300pt-tall pane.
//   The falloff end is scaled to the pane: min(80, .3*paneHeight) (~40pt at 132pt).
// * Text band. The mockup's #text box becomes the scroll view's rect in pane space,
//   supplied by the CPU every frame.
// * Drop shadow. Not drawn here; the macOS window shadow is used instead.
// * Corners. Layer cornerRadius clipping plus rounded-box SDF coverage here (AA'd).
// * Rebead. The mockup decays an RGBA8 mask in 1/255 steps; WipeMask.metal decays an
//   r16Float mask continuously by dt/rebeadSeconds. Same look through ss(.12,.75).
// * Units. All mockup px constants are treated as points; [[position]] is divided by the
//   backing scale.
// * Word glow and wiper ridge are driven by the reading pane (wordMode / wiperMode). They are
//   off whenever no reading provider is installed, so the glass then looks exactly like phase 1.
//   Glow is multiplied by glowStrength; the wiper edge is a straight, slightly leaning squeegee line (mockup had a 16pt arc); its lean is a tunable.
// * Dark line. The mockup draws it 3.5pt AHEAD of the ridge (unwiped side). The spec wins here:
//   it sits 3.5pt BEHIND the ridge, on the freshly wiped side.
// * sweepMode has no visual here (it only affects the mask) and stays off.
// ---------------------------------------------------------------------------------------

#include "GlassShaderCommon.h"

struct GlassVertexOut {
    float4 position [[position]];
};

// Full-screen triangle from vertex_id. No vertex buffer.
vertex GlassVertexOut glassVertex(uint vid [[vertex_id]])
{
    const float2 corners[3] = { float2(-1.0, -1.0), float2(3.0, -1.0), float2(-1.0, 3.0) };
    GlassVertexOut out;
    out.position = float4(corners[vid % 3], 0.0, 1.0);
    return out;
}

// One layer of beads; keeps the strongest bead found so far.
// Mockup beads() verbatim, except: time comes from the CPU clock (already frozen under
// Reduce Motion), the radius is scaled by drop size, and the refraction offset is dropped.
static inline void beads(float2 q, float cell, float seed, float dens, float spd,
                         float time, float radiusScale,
                         thread float& m, thread float& l2, thread float2& nrm)
{
    // every bead creeps downward: each column of cells has its own speed and a gentle stop-and-go
    float colId = floor(q.x / cell);
    float v = spd * (0.35 + 0.65 * h11(colId * 1.7 + seed));
    float t = time;
    float yoff = t * v + (0.3 * v / 0.8) * sin(t * 0.8 + colId * 2.3 + seed);
    float2 g = (q + float2(0.0, yoff)) / cell;
    float2 id = floor(g);
    float2 f = fract(g) - 0.5;
    float2 c = (h22(id + seed) - 0.5) * 0.32;
    float r = min(mix(0.10, 0.27, h12(id * 1.31 + seed)) * radiusScale, 0.33);
    float pres = step(h12(id * 2.17 + seed * 1.7), dens);
    float2 d = f - c;
    d.y *= 0.86;
    float l = length(d) / r;
    float a = pres * ss(1.0, 0.80, l);
    if (a > m) {
        m = a;
        nrm = d / r;
        l2 = l;
    }
}

fragment float4 glassFragment(GlassVertexOut in            [[stage_in]],
                              constant GlassUniforms& u    [[buffer(0)]],
                              texture2d<float> wipeMask    [[texture(0)]])
{
    constexpr sampler maskSampler(coord::normalized, filter::linear, address::clamp_to_edge);

    // ---- 1. Coordinates, coverage, wipe mask ----
    float paneW = u.paneWidth;
    float paneH = u.paneHeight;
    float2 q = float2(in.position.x, u.drawableHeight - in.position.y) / max(u.scale, 1e-3);   // pane space, pts, y-up

    float2 hs = float2(paneW, paneH) * 0.5;
    float sd = sdRB(q - hs, hs, u.cornerRadius);
    float coverage = ss(0.75, -0.75, sd);
    if (coverage <= 0.0) {
        return float4(0.0);
    }

    float2 uv = float2(q.x / paneW, 1.0 - q.y / paneH);   // texture row 0 is the top
    float clear = wipeMask.sample(maskSampler, uv).r;
    float clearS = ss(0.12, 0.75, clear);

    float smoked = (u.transparencyMode == GLASS_TRANSPARENCY_SMOKED) ? 1.0 : 0.0;

    // ---- 2. Where beads live: denser at the edges, sparse behind the text ----
    float ed = min(min(q.x, paneW - q.x), min(q.y, paneH - q.y));
    float edgeW = 1.0 - ss(8.0, min(80.0, 0.3 * paneH), ed);
    float lo = u.textBand.y;
    float hi = u.textBand.y + u.textBand.w;
    float inText = ss(lo - 6.0, lo + 10.0, q.y) * ss(hi + 6.0, hi - 10.0, q.y);
    float dens = u.rain * mix(mix(0.62, 0.22, inText), 1.0, edgeW);
    dens *= mix(1.0, edgeW * 0.9, smoked);

    // ---- 3. Three bead layers (cells 30 / 16 / 8) ----
    float t = u.time;
    float radiusScale = u.dropSize / 0.67;
    float m = 0.0, l = 0.0;
    float2 n = float2(0.0);
    beads(q, 30.0, 1.3, dens * 0.55, 7.0, t, radiusScale, m, l, n);
    beads(q, 16.0, 7.1, dens * 0.80, 4.0, t, radiusScale, m, l, n);
    beads(q,  8.0, 3.7, dens * 0.70, 2.0, t, radiusScale, m, l, n);
    m *= mix(1.0, 0.6, inText * (1.0 - edgeW));   // keep beads behind the text faint

    // ---- 4. Running drops with clear (thinner) trails; hidden under Reduce Motion ----
    float trail = 0.0;
    if (u.motionMode == GLASS_MOTION_ANIMATED && u.rain > 0.05) {
        float colW = 58.0;
        float cx = floor(q.x / colW);
        if (h11(cx * 3.7 + 11.0) < u.rain * u.runningDropFrequency) {
            float speed = 26.0 + 70.0 * h11(cx * 1.3 + 2.0);
            float H = paneH + 260.0;
            float headY = paneH + 40.0 - glsl_mod(t * speed + h11(cx) * H, H);
            float x0 = (cx + 0.25 + 0.5 * h11(cx * 5.1)) * colW + sin(q.y * 0.045 + cx * 2.0) * 3.5;
            float dx = q.x - x0;
            float above = q.y - headY;
            float len = 90.0 + 220.0 * h11(cx * 9.0);
            float tw = mix(3.2, 0.6, clamp(above / len, 0.0, 1.0)) * step(0.0, above) * step(above, len);
            trail = ss(tw + 1.0, tw - 0.4, abs(dx)) * step(0.5, tw);
            float2 hd = float2(dx, (q.y - headY) * 0.82) / 4.5;
            float hl = length(hd);
            float hm = ss(1.0, 0.78, hl);
            if (hm > m) {
                m = hm;
                n = hd;
                l = hl;
            }
        }
    }
    m *= 1.0 - clearS;

    // ---- 5. Affine glass: col = soft*K + C ----
    float tintK = 1.0 - u.tint;               // mockup: soft*.74
    float K = tintK;
    float3 C = float3(0.0);
    float3 hazeColor = clamp(float3(u.background.x) + float3(-0.02, 0.0, 0.03)
                             + u.background.y * float3(0.12, 0.01, -0.12), 0.0, 0.45);

    // frost: uniform milky haze, the "blur" stand-in
    float fa = u.frost * 0.35;
    K = mix(K, 0.55, fa);
    C = mix(C, hazeColor, fa);

    // fog / condensation with fine speckle
    float fog = u.fog * (1.0 - clearS) * (1.0 - trail);
    // Mockup: step(.62, h12(floor(q/2.6))) — hard 2.6pt cells, which show as 5px blocks on
    // Retina. Here: bilinearly smoothed value noise at 1.3pt with a soft threshold.
    float2 mp = q / 1.3;
    float2 mi = floor(mp);
    float2 mf = mp - mi;
    mf = mf * mf * (3.0 - 2.0 * mf);
    float mn = mix(mix(h12(mi), h12(mi + float2(1.0, 0.0)), mf.x),
                   mix(h12(mi + float2(0.0, 1.0)), h12(mi + float2(1.0, 1.0)), mf.x), mf.y);
    float mist = smoothstep(0.42, 0.72, mn) * 0.5 + 0.5;
    float f = fog * 0.45 * mist;
    K = mix(K, 0.55, f);
    C = mix(C, hazeColor, f);

    // wiped glass: clear and a bit darker (mockup soft*.42, scaled with the tint)
    float w = clearS * 0.55;
    K = mix(K, tintK * (0.42 / 0.74), w);
    C = mix(C, float3(0.0), w);

    // water edge left by the finger (or the later wiper)
    float rim = ss(0.12, 0.42, clear) * ss(0.85, 0.45, clear);
    C += rim * 0.10 * (1.0 - smoked);

    // ---- 6. Bead shading: clear water, thin dark refractive rim, small faint glint ----
    // Real drops read through their dark edge, not highlights: keep additive light (C) small.
    if (m > 0.001) {
        float z = sqrt(max(1.0 - l * l, 0.0));
        const float3 L = normalize(float3(-0.35, 0.55, 0.75));     // light: up-left, toward viewer
        float2 lightDir = normalize(L.xy);
        float toward = max(dot(n, lightDir), 0.0);                  // 1 facing the light, 0 away
        // rim: heavier at the top and on the lit side; band ends inside the coverage fade
        // (l=.80) so it survives the soft edge
        float rimD = ss(0.50, 0.90, l) * (0.55 + 0.25 * n.y + 0.15 * toward);
        float rimStrength = clamp(0.6 + (0.80 - u.beadDarkness) * 1.5, 0.15, 0.95);
        // faked inversion: slightly darker at the top, lighter at the bottom
        float seenK = u.beadDarkness * (1.0 - rimD * rimStrength) * (1.0 - 0.04 * n.y);
        // small, tight glint
        float spec = pow(max(dot(normalize(float3(n, z)), L), 0.0), 140.0);
        // faint caustic: light focused through the drop lands opposite the glint
        float2 cd = n + 0.44 * lightDir;
        float caustic = exp(-dot(cd, cd) / 0.06) * ss(1.0, 0.85, l);
        float seenC = spec * 0.14 + caustic * 0.035;
        float a = m * 0.85;
        K = mix(K, seenK, a);
        C = mix(C, float3(seenC), a);
    }

    // ---- 7. Reading features (off unless the reading pane supplies a word / line) ----
    // current word: bokeh in the highlight colour behind it, like a traffic light through the glass
    if (u.wordMode == GLASS_FEATURE_ON) {
        float sw = sdRB(q - (u.wordRect.xy + u.wordRect.zw * 0.5), u.wordRect.zw * 0.5 + float2(4.0, 0.0), 9.0);
        C += (u.glowColor.rgb * exp(-max(sw, 0.0) / 16.0) * 0.26
            + mix(u.glowColor.rgb, float3(1.0), 0.15) * ss(2.0, -6.0, sw) * 0.06) * u.glowStrength;
    }
    // wiper blade edge: a bright ridge of pushed water along the slanted squeegee line
    if (u.wiperMode == GLASS_FEATURE_ON) {
        float yc = u.lineRect.y + u.lineRect.w * 0.5;
        float hh = u.lineRect.w * 0.5 + 7.0;
        float ny = (q.y - yc) / hh;
        float xe = u.wiperX + u.wiperSlant * ny;
        float band = ss(1.05, 0.75, abs(ny));
        float ridge = (q.x - xe) / 1.5;
        C += band * exp(-ridge * ridge) * float3(0.32, 0.35, 0.38);
        // dark line just behind the ridge, on the wiped side (spec; the mockup has it ahead)
        float trough = (q.x - xe + 3.5) / 2.4;
        float dark = 1.0 - band * exp(-trough * trough) * 0.22;
        K *= dark;
        C *= dark;
    }
    // sweepMode: no visual in the fragment (mask only).

    // ---- 8. Finish ----
    // linen grain so it reads as painted, not glossy
    float weave = sin(q.x * 2.3 + sin(q.y * 0.7)) * sin(q.y * 2.3 + sin(q.x * 0.6)) * 0.5 + 0.5;
    float g = 1.0 + u.background.z * ((weave - 0.5) * 0.05 + (h12(floor(q * 1.2)) - 0.5) * 0.03);
    K *= g;
    C *= g;

    // Reduce Transparency: near-opaque smoked glass (mockup .075,.085,.10 + soft*.10)
    float s = smoked * 0.84;
    K = mix(K, 0.10, s);
    C = mix(C, float3(0.075, 0.085, 0.10), s);

    // glass edge light + faint top sheen
    C += u.background.w * (ss(-2.5, 0.0, sd) * 0.16 + ss(paneH - 70.0, paneH, q.y) * 0.035);

    // premultiplied: composite over the real blur gives soft*K + C
    return float4(clamp(C, 0.0, 1.0), clamp(1.0 - K, 0.0, 1.0)) * coverage;
}
