// The wipe mask: which glass is clear, and the water the line wiper left on it. A port of WipeMask.metal.
//
// One RG texel per CSS pixel of the pane, row 0 at the bottom (pane space is y-up here and in glass.js).
//   r: 0 = beaded glass, 1 = freshly wiped.
//   g: height of the left-over water: thin streaks, a broken bead along both ends of the blade, some drips.
// Every frame reads the previous mask, lets it bead over and dry, then stamps in the wiper and the finger.

/** The line wiper's geometry, shared by the mask and the glass. Needs COMMON_GLSL. */
export const WIPER_GLSL = `
// The squeegee swings on an arm pivoted far below the pane, under its middle, so the glass only shows a shallow
// piece of the circle. ARC is that piece's height over the pane's width. Wiping and water are clipped to the line
// plus a margin, so the lines above and below stay fogged.
const float WIPER_MARGIN = 7.0;
const float ARC = 16.0;

float wiperHalfLength(vec4 line) { return line.w * 0.5 + WIPER_MARGIN + ARC * 0.5; }
float wiperArm(float paneW) { return paneW * paneW / (8.0 * ARC); }

// q in blade coordinates. x: distance ahead of the blade (negative = already wiped). y: along the blade from its middle.
vec2 wiperSpace(vec2 q, vec4 line, float wiperX, float paneW) {
  float e = q.y - (line.y + line.w * 0.5) - ARC * 0.5;
  float R = wiperArm(paneW);
  vec2 d = vec2(q.x - paneW * 0.5, R + e);
  float along = (d.x * d.x + 2.0 * R * e + e * e) / (length(d) + R);   // length(d) - R without cancellation
  float bx = wiperX - paneW * 0.5;
  vec2 blade = vec2(bx, sqrt(max(R * R - bx * bx, 1.0))) / R;
  return vec2(d.x * blade.y - d.y * blade.x, along);
}

// How far q is inside the glass the blade sweeps, negative outside.
float wiperReach(vec2 q, vec2 b, vec4 line) {
  float toEnd = wiperHalfLength(line) - abs(b.y);
  float toSlab = min(q.y - (line.y - WIPER_MARGIN), line.y + line.w + WIPER_MARGIN - q.y);
  return min(toEnd, toSlab);
}

// The part of the blade on the glass, in its own y: (lower end, upper end).
vec2 wiperEnds(vec4 line, float wiperX, float paneW) {
  float hl = wiperHalfLength(line);
  float R = wiperArm(paneW);
  float bx = wiperX - paneW * 0.5;
  float pathY = line.y + line.w * 0.5 + ARC * 0.5 - bx * bx / (R + sqrt(max(R * R - bx * bx, 0.0)));
  return vec2(max(-hl, line.y - WIPER_MARGIN - pathY), min(hl, line.y + line.w + WIPER_MARGIN - pathY));
}

// Water gathered so far on this line, 0…1: how far the blade has come, times how wet the glass is.
float wiperLoad(float wiperX, float paneW, float wetness) {
  return sqrt(clamp(wiperX / max(paneW, 1.0), 0.0, 1.0)) * wetness;
}
`;

export const MASK_GLSL = `
uniform sampler2D uPrev;
uniform vec2 uSize;        // mask size in texels
uniform float uDt;
uniform float uBeadOver;   // how much of the wiped glass beads over this frame
uniform float uDry;        // seconds of drying to apply this frame
uniform float uStep;       // smallest step an 8-bit mask can hold; 0 for a half-float mask
uniform float uShiftY;     // whole pixels the text moved up
uniform float uDripClock;
uniform float uWetness;
uniform int uWater;        // 0 none, 1 run and dry, 2 the moving blade also leaves more
uniform int uWiperMode;    // 1 while there is a current line
uniform vec4 uLine;
uniform float uWiperX;
uniform float uWiperPrevX;
uniform int uBrushMode;
uniform vec4 uBrush;
out vec4 outColor;

float segment(vec2 p, vec2 a, vec2 b) {
  vec2 pa = p - a, ba = b - a;
  return length(pa - ba * clamp(dot(pa, ba) / max(dot(ba, ba), 1e-4), 0.0, 1.0));
}
vec2 previous(ivec2 at) {
  return at.y >= 0 && at.y < int(uSize.y) ? texelFetch(uPrev, at, 0).rg : vec2(0.0);
}

void main() {
  vec2 q = gl_FragCoord.xy;
  ivec2 source = ivec2(floor(q - vec2(0.0, uShiftY)));
  vec2 prev = previous(source);
  float m = max(prev.r - uBeadOver, 0.0);
  float water = prev.g;
  float wetBefore = 1.0 - ss(0.12, 0.75, m);

  if (uWater == 0) {
    water = 0.0;
  } else {
    // a few narrow columns drip: their water steps down by whole texels and leaves a thinning trail
    float cell = floor(q.x / 9.0);
    float dripX = (cell + 0.25 + 0.5 * h11(cell * 2.9 + 4.0)) * 9.0;
    if (h11(cell * 1.9 + 7.0) < 0.35 && abs(q.x - dripX) < 1.3) {
      float speed = 9.0 + 16.0 * h11(cell * 3.3);
      int fall = int(floor(uDripClock * speed) - floor((uDripClock - uDt) * speed));
      if (fall > 0) water = max(water * 0.93, previous(source + ivec2(0, fall)).g);
    }
    water = max(water * exp(-uDry / 1.4) - uDry * 0.04, 0.0);
  }

  if (uWiperMode == 1) {
    vec2 b = wiperSpace(q, uLine, uWiperX, uSize.x);
    vec2 b0 = wiperSpace(q, uLine, uWiperPrevX, uSize.x);
    float reach = wiperReach(q, b, uLine);
    float band = ss(0.0, 3.0, reach);
    // wiped only behind the blade, so the glass just ahead still counts as wet when the blade gets there
    m = max(m, band * ss(0.0, -1.5, b.x));

    // glass the blade crossed this frame: it takes that glass's water and lets a little slip past
    float crossed = b.x <= 0.0 && b0.x > 0.0 ? 1.0 : 0.0;
    water *= 1.0 - ss(0.0, 1.5, reach) * crossed;
    if (uWater == 2) {
      float load = wiperLoad(uWiperX, uSize.x, uWetness);
      float streak = ss(0.70, 0.95, vnoise(vec2(q.x / 46.0, b.y / 1.7 + 31.0)));
      float film = band * streak * 0.30 * uWetness * wetBefore;
      // water squeezed out at the blade's ends, more at the lower one, broken into beads
      float lower = q.y < uLine.y + uLine.w * 0.5 ? 1.0 : 0.0;
      float end = exp(-(reach / 1.5) * (reach / 1.5));
      float lumps = ss(0.30, 0.75, vnoise(vec2(q.x / 5.0, lower > 0.5 ? 11.0 : 3.0)));
      float edge = end * lumps * mix(0.45, 0.9, lower) * (0.35 + 0.65 * load) * uWetness;
      water = max(water, crossed * max(film, edge));
    }
  }

  if (uBrushMode == 1) {
    float finger = ss(23.0, 16.0, segment(q, uBrush.xy, uBrush.zw));
    m = max(m, finger);
    water *= 1.0 - finger;
  }

  vec2 result = vec2(m, water);
  // an 8-bit mask rounds small decays back up; rounding down lets it reach zero
  if (uStep > 0.0) result = floor(result / uStep + 0.02) * uStep;
  outColor = vec4(result, 0.0, 1.0);
}
`;
