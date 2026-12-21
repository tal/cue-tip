// WipeMask.metal
// Persistent "wiped glass" mask for the rainy-glass pane, ported from rainglass.html FS_MASK.
//
// One rg16Float texel per pane point.
//   r: 0 = beaded glass, 1 = freshly wiped.
//   g: height of the water the line wiper left behind: thin streaks on the wiped glass and a broken
//      bead of water along both ends of the blade, some of which runs down.
// Each frame the kernel reads the previous mask (ping-pong), lets it re-bead (linear decay over
// rebeadSeconds) and dry, then stamps in the line wiper (when a line is supplied) and the finger brush.
// The switch wipe (sweepMode) clears the wedge of glass its arcing full-pane blade crossed this frame.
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
    float water = 0.0;
    int rows = int(prevMask.get_height());
    if (srcRow >= 0 && srcRow < rows && gid.x < prevMask.get_width()) {
        float2 prev = prevMask.read(uint2(gid.x, uint(srcRow))).rg;
        m = prev.r;
        water = prev.g;
    }

    // 3. Re-bead: a fully wiped texel decays from 1 to 0 over rebeadSeconds.
    m = max(m - u.dt / max(u.rebeadSeconds, 0.1), 0.0);
    float wetBefore = 1.0 - ss(0.12, 0.75, m);   // glass that still holds beads or fog

    // 3b. Left-over water. Some narrow columns drip: their water steps down by whole texels (no blur) and leaves a
    //     thinning trail. Under Reduce Motion or with the line wiper off there is none.
    if (u.waterMode == GLASS_WATER_OFF) {
        water = 0.0;
    } else {
        float cell = floor(q.x / 9.0);
        float dripX = (cell + 0.25 + 0.5 * h11(cell * 2.9 + 4.0)) * 9.0;
        if (h11(cell * 1.9 + 7.0) < 0.35 && abs(q.x - dripX) < 1.3) {
            float speed = 9.0 + 16.0 * h11(cell * 3.3);
            // dripClock wraps; at the wrap a column may step once too few or too many.
            int fall = int(floor(u.dripClock * speed) - floor((u.dripClock - u.dt) * speed));
            int from = srcRow - fall;   // row 0 is the top
            if (fall > 0 && from >= 0 && from < rows) {
                water = max(water * 0.93, prevMask.read(uint2(gid.x, uint(from))).g);
            }
        }
        water = max(water * exp(-u.dt / 1.4) - u.dt * 0.04, 0.0);
    }

    // 4. Line wiper: a squeegee on a long arm (see wiperSpace), clipped to the line and its margin.
    if (u.wiperMode == GLASS_FEATURE_ON) {
        float2 b = wiperSpace(q, u.lineRect, u.wiperX, u.maskWidth, u.wiperArc);
        float2 b0 = wiperSpace(q, u.lineRect, u.wiperPrevX, u.maskWidth, u.wiperArc);
        float reach = wiperReach(q, b, u.lineRect, u.wiperArc);
        float band = ss(0.0, 3.0, reach);
        float fadeIn = ss(u.lineStartX - 18.0, u.lineStartX - 8.0, q.x);
        // Wiped only behind the blade, so glass just ahead still counts as wet when the blade reaches it.
        m = max(m, band * ss(0.0, -1.5, b.x) * fadeIn);

        // Glass the blade crossed this frame, each texel exactly once: it takes that glass's water and lets a
        // little slip past. A blade that has not moved crosses nothing.
        float crossed = (b.x <= 0.0 && b0.x > 0.0) ? fadeIn : 0.0;
        water *= 1.0 - ss(0.0, 1.5, reach) * crossed;
        if (u.waterMode == GLASS_WATER_DEPOSIT) {
            float load = wiperLoad(u.wiperX, u.lineStartX, u.maskWidth, u.wetness);
            float wet = u.wetness * wetBefore;
            // chatter streaks: fine arcs that come and go along the sweep
            float streak = ss(0.70, 0.95, vnoise(float2(q.x / 46.0, b.y / 1.7 + 31.0)));
            float film = band * streak * 0.30 * wet;
            // water squeezed out at the blade's ends, more at the lower one, broken into beads
            float lower = q.y < u.lineRect.y + u.lineRect.w * 0.5 ? 1.0 : 0.0;
            float end = exp(-pow(reach / 1.5, 2.0));
            float lumps = ss(0.30, 0.75, vnoise(float2(q.x / 5.0, lower > 0.5 ? 11.0 : 3.0)));
            float edge = end * lumps * mix(0.45, 0.9, lower) * (0.35 + 0.65 * load) * u.wetness;
            water = max(water, crossed * max(film, edge));
        }
    }

    // 5. Finger wipe: capsule around the segment prev -> cur, about 8pt half-width.
    if (u.brushMode == GLASS_FEATURE_ON) {
        float finger = ss(10.0, 6.0, sdSeg(q, u.brush.xy, u.brush.zw));
        m = max(m, finger);
        water *= 1.0 - finger;
    }

    // 6. Switch wipe: a full-pane blade, either direction. Clears the glass it crossed this frame.
    if (u.sweepMode == GLASS_FEATURE_ON) {
        // A wedge about the pivot, padded by a point of arc either side.
        float2 pivot = sweepPivot(u.maskWidth, u.maskHeight);
        float pad = 1.0 / max(length(q - pivot), 1.0);
        float a = sweepAngleOf(q, pivot);
        float lo = min(u.sweepPrevAngle, u.sweepAngle) - pad;
        float hi = max(u.sweepPrevAngle, u.sweepAngle) + pad;
        if (a >= lo && a <= hi) {
            m = 1.0;
            water = 0.0;
        }
    }

    // 7. Store.
    nextMask.write(float4(m, water, 0.0, 1.0), gid);
}
