// WipeMask.metal
// Persistent "wiped glass" mask for the rainy-glass pane, ported from rainglass.html FS_MASK.
//
// One r16Float texel per pane point. 0 = beaded glass, 1 = freshly wiped.
// Each frame the kernel reads the previous mask (ping-pong), lets it re-bead
// (linear decay over rebeadSeconds), and stamps in the finger brush capsule.
// and stamps the line wiper (the cleared band behind the current word) when a line is supplied.
// The sweep input is a stub and stays switched off.
//
// Row convention: Metal row 0 is the TOP of the texture. Pane space is y-up, so
// texel (gid.x, gid.y) covers the pane point q = (gid.x + .5, maskHeight - gid.y - .5).
// RainGlass.metal samples with uv = (q.x / W, 1 - q.y / H), which matches.

#include "GlassShaderCommon.h"

kernel void wipeMaskUpdate(texture2d<float, access::read>  prevMask [[texture(0)]],
                           texture2d<float, access::write> nextMask [[texture(1)]],
                           constant MaskUniforms& u               [[buffer(0)]],
                           uint2 gid                              [[thread_position_in_grid]])
{
    if (gid.x >= nextMask.get_width() || gid.y >= nextMask.get_height()) {
        return;
    }

    // 1. Reset (first frame, or the mask texture was (re)created).
    if (u.clearMode == GLASS_MASK_CLEAR) {
        nextMask.write(float4(0.0, 0.0, 0.0, 1.0), gid);
        return;
    }

    // Pane-space point of this texel (points, y-up).
    float2 q = float2(float(gid.x) + 0.5, u.maskHeight - float(gid.y) - 0.5);

    // 2. Carry the previous mask, shifted with the text. shiftY is whole points, so this is a
    //    plain row offset; rows scrolled in from below start beaded (0).
    float srcY = q.y - u.shiftY;
    int srcRow = int(u.maskHeight - 1.0 - floor(srcY));
    float m = 0.0;
    if (srcRow >= 0 && srcRow < int(prevMask.get_height()) && gid.x < prevMask.get_width()) {
        m = prevMask.read(uint2(gid.x, uint(srcRow))).r;
    }

    // 3. Re-bead: a fully wiped texel decays from 1 to 0 over rebeadSeconds.
    m = max(m - u.dt / max(u.rebeadSeconds, 0.1), 0.0);

    // 4. Line wiper. Mockup FS_MASK block, with a straight leaning squeegee edge instead of the arc.
    if (u.wiperMode == GLASS_FEATURE_ON) {
        float yc = u.lineRect.y + u.lineRect.w * 0.5;
        float hh = u.lineRect.w * 0.5 + 7.0;
        float ny = (q.y - yc) / hh;
        float xe = u.wiperX + u.wiperSlant * ny;
        float band = ss(1.0, 0.78, abs(ny));
        float hx = ss(xe + 1.0, xe - 1.0, q.x) * ss(u.lineStartX - 18.0, u.lineStartX - 8.0, q.x);
        m = max(m, band * hx);
    }

    // 5. Finger wipe: capsule around the segment prev -> cur, about 8pt half-width.
    if (u.brushMode == GLASS_FEATURE_ON) {
        m = max(m, ss(10.0, 6.0, sdSeg(q, u.brush.xy, u.brush.zw)));
    }

    // 6. STUB (later phase): full-pane sweep. Clears everything left of the front.
    if (u.sweepMode == GLASS_FEATURE_ON) {
        m = max(m, ss(u.sweepX + 1.0, u.sweepX - 1.0, q.x));
    }

    // 7. Store.
    nextMask.write(float4(m, 0.0, 0.0, 1.0), gid);
}
