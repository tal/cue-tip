// One pane of rainy glass. A port of RainGlass.metal, except that this one can see what is behind it: the backdrop
// is really blurred, and every drop really bends it. The switch wipe is left out.
//
// Pane space is CSS pixels, y-up, origin at the pane's bottom-left corner. Canvas space is the same, from the
// canvas's bottom-left corner.

/** Tuned values from GlassSettings.swift. */
export const GLASS_DEFAULTS = {
  rain: 0.62,
  dropSize: 0.78,
  frost: 0.15,
  tint: 0.26,
  beadDarkness: 0.8,
  runningDrops: 0.5,
  haze: [0.22, 0.24, 0.27],   // hazeBrightness 0.24, hazeWarmth 0
  grain: 1,
  edgeSheen: 1,
  glowStrength: 1,
  rebeadSeconds: 7,
};

export const GLASS_GLSL = `
uniform vec2 uScale;        // canvas pixels per CSS pixel
uniform vec4 uPane;         // the pane in canvas space
uniform float uRadius;
uniform float uSeed;
uniform float uTime;
uniform float uOpacity;
uniform sampler2D uCity;    // sharp, with mipmaps
uniform sampler2D uSoft;    // blurred
uniform vec4 uCityUV;       // canvas space to city texture: uv = P * xy + zw
uniform float uCityTexels;  // city texels per CSS pixel
uniform sampler2D uMask;
uniform vec2 uMaskSize;     // 0 without a mask
uniform float uFog;
uniform float uWetness;
uniform vec4 uTextBand;     // height 0 without one
uniform int uSmoked;
uniform int uMotion;        // 1 animated, 0 still
uniform int uWordMode;
uniform vec4 uWord;
uniform vec3 uGlow;
uniform int uBladeMode;
uniform vec4 uLine;
uniform float uWiperX;
uniform float uRain, uDropSize, uFrost, uTint, uBeadDarkness, uRunningDrops, uGrain, uEdgeSheen, uGlowStrength;
uniform vec3 uHaze;
out vec4 outColor;

const float LIGHT_KNEE = 0.31, LIGHT_ROOM = 0.13;   // lights behind the glass level off at the sum of the two
const float CLEAR_BLUR = 1.4;   // CSS pixels of blur left in wiped glass

vec3 softAt(vec2 P) { return texture(uSoft, P * uCityUV.xy + uCityUV.zw).rgb; }
vec3 cityAt(vec2 P, float lod) { return textureLod(uCity, P * uCityUV.xy + uCityUV.zw, lod).rgb; }

// One layer of beads; keeps the strongest bead found so far.
// m: coverage, l: distance from the bead's middle (1 = its edge), n: the same as a vector, r: its radius in pixels.
void beads(vec2 q, float cell, float seed, float density, float speed, inout float m, inout float l, inout vec2 n, inout float r) {
  // every bead creeps downward: each column has its own speed and a gentle stop-and-go
  float column = floor(q.x / cell);
  float v = speed * (0.35 + 0.65 * h11(column * 1.7 + seed));
  float yoff = uTime * v + (0.3 * v / 0.8) * sin(uTime * 0.8 + column * 2.3 + seed);
  vec2 g = (q + vec2(0.0, yoff)) / cell;
  vec2 id = floor(g);
  if (h12(id * 2.17 + seed * 1.7) > density) return;
  vec2 c = (h22(id + seed) - 0.5) * 0.32;
  float radius = min(mix(0.10, 0.27, h12(id * 1.31 + seed)) * uDropSize / 0.67, 0.33);
  vec2 d = fract(g) - 0.5 - c;
  d.y *= 0.86;
  float dist = length(d) / radius;
  float a = ss(1.0, 0.80, dist);
  if (a > m) { m = a; n = d / radius; l = dist; r = radius * cell; }
}

void main() {
  vec2 P = gl_FragCoord.xy / uScale;
  vec2 q = P - uPane.xy;
  vec2 size = uPane.zw;
  float sd = sdRB(q - size * 0.5, size * 0.5, uRadius);
  float coverage = ss(0.75, -0.75, sd);
  if (coverage <= 0.0) discard;

  bool masked = uMaskSize.x > 0.0;
  vec2 maskUV = q / max(uMaskSize, 1.0);
  vec2 wiped = masked ? texture(uMask, maskUV).rg : vec2(0.0);
  float clear = wiped.r;
  float clearS = ss(0.12, 0.75, clear);
  float smoked = uSmoked == 1 ? 1.0 : 0.0;

  // ---- where beads live: denser at the edges, sparse behind the text ----
  float ed = min(min(q.x, size.x - q.x), min(q.y, size.y - q.y));
  float edgeW = 1.0 - ss(8.0, min(110.0, 0.3 * size.y), ed);
  float lo = uTextBand.y, hi = uTextBand.y + uTextBand.w;
  float inText = uTextBand.w > 0.0 ? ss(lo - 6.0, lo + 10.0, q.y) * ss(hi + 6.0, hi - 10.0, q.y) : 0.0;
  float density = uRain * mix(mix(0.78, 0.36, inText), 1.0, edgeW) * mix(1.0, edgeW * 0.9, smoked);

  // ---- beads ----
  float m = 0.0, l = 0.0, r = 1.0;
  vec2 n = vec2(0.0);
  vec2 qs = q + floor(uSeed) * vec2(1920.0, 1200.0);   // whole cells in every layer
  beads(qs, 30.0, 1.3, density * 0.55, 7.0, m, l, n, r);
  beads(qs, 16.0, 7.1, density * 0.80, 4.0, m, l, n, r);
  beads(qs, 8.0, 3.7, density * 0.70, 2.0, m, l, n, r);
  m *= mix(1.0, 0.7, inText * (1.0 - edgeW));   // keep beads behind the text faint

  // ---- running drops with thinner, clear trails ----
  float trail = 0.0;
  if (uMotion == 1 && uRain > 0.05) {
    const float COLUMN = 58.0;
    float column = floor(q.x / COLUMN);
    float cx = column + floor(uSeed) * 33.0;
    if (h11(cx * 3.7 + 11.0) < uRain * uRunningDrops) {
      float speed = 26.0 + 70.0 * h11(cx * 1.3 + 2.0);
      float H = size.y + 260.0;
      float headY = size.y + 40.0 - mod(uTime * speed + h11(cx) * H, H);
      float x0 = (column + 0.25 + 0.5 * h11(cx * 5.1)) * COLUMN + sin(q.y * 0.045 + cx * 2.0) * 3.5;
      float dx = q.x - x0, above = q.y - headY;
      float len = 90.0 + 220.0 * h11(cx * 9.0);
      float tw = mix(3.2, 0.6, clamp(above / len, 0.0, 1.0)) * step(0.0, above) * step(above, len);
      trail = ss(tw + 1.0, tw - 0.4, abs(dx)) * step(0.5, tw);
      vec2 hd = vec2(dx, above * 0.82) / 4.5;
      float hl = length(hd);
      float hm = ss(1.0, 0.78, hl);
      if (hm > m) { m = hm; n = hd; l = hl; r = 4.5; }
    }
  }
  m *= 1.0 - clearS;

  // ---- the squeegee's roll of water: one long bead lying along the front of the blade ----
  float lip = 0.0, glint = 0.0;
  if (uBladeMode == 1) {
    vec2 b = wiperSpace(q, uLine, uWiperX, size.x);
    vec2 ends = wiperEnds(uLine, uWiperX, size.x);
    float mid = 0.5 * (ends.x + ends.y), halfSpan = 0.5 * (ends.y - ends.x);
    float load = wiperLoad(uWiperX, size.x, uWetness);
    float low = clamp((mid - b.y) / max(halfSpan, 1.0), -1.0, 1.0);   // gravity: fatter at the lower end
    float wobble = vnoise(vec2(b.y / 6.0 + uTime * 1.5, uWiperX / 22.0));
    float roll = (1.6 + 3.2 * load) * (0.65 + 0.7 * wobble) * (1.0 + 0.35 * low) * ss(0.0, 0.25, uWetness);
    if (roll > 0.05) {
      vec2 d = vec2(b.x - roll, b.y - clamp(b.y, ends.x + roll, max(ends.y - roll, ends.x + roll)));
      float rl = length(d) / roll;
      float rm = ss(1.0, 0.82, rl);
      if (rm > m) { m = rm; n = d / roll; l = min(rl, 1.0); r = roll; }
      float u0 = (d.x / roll + 0.30) / 0.20;
      glint = exp(-u0 * u0) * ss(1.0, 0.5, rl) * (0.35 + 0.65 * wobble) * (0.4 + 0.6 * load);
    }
    lip = ss(ends.x - 1.0, ends.x + 1.0, b.y) * ss(ends.y + 1.0, ends.y - 1.0, b.y) * ss(-2.2, -1.4, b.x) * ss(0.6, -0.2, b.x);
  }

  // ---- the glass itself: tinted, a little frosted, fogged where nobody wiped ----
  vec3 soft = softAt(P);
  vec3 milky = soft * 0.55 + uHaze;
  vec3 col = soft * (1.0 - uTint);
  col = mix(col, milky, uFrost * 0.35);
  float mist = 0.5 + 0.5 * smoothstep(0.25, 0.80, vnoise(q / 1.3) * 0.55 + vnoise(q / 3.7 + 9.0) * 0.45);
  col = mix(col, milky, uFog * (1.0 - clearS) * (1.0 - trail) * 0.56 * mist);
  const vec3 PIGMENT = vec3(0.110, 0.086, 0.155);   // the app's smoked violet
  col = mix(PIGMENT, col, 0.50);

  // wiped glass is clear: the city comes back into focus, with its lights held back so text stays readable over them
  vec3 sharp = cityAt(P, log2(CLEAR_BLUR * uCityTexels));
  sharp *= 1.62 / (1.0 + 2.4 * max(max(sharp.r, max(sharp.g, sharp.b)) - 0.20, 0.0));
  col = mix(col, sharp, clearS * 0.94);
  // no lamp or window gets bright enough to swallow a word in front of it
  float peak = max(col.r, max(col.g, col.b));
  if (peak > LIGHT_KNEE) {
    float held = LIGHT_KNEE + LIGHT_ROOM * (1.0 - exp(-(peak - LIGHT_KNEE) / LIGHT_ROOM));
    col *= held / peak;
    peak = held;
  }
  // water pushed up along the edge of a stroke: uneven, and lit from above
  float edge = ss(0.04, 0.35, clear) * ss(0.80, 0.40, clear);
  if (edge > 0.0) {
    vec2 slope = -vec2(dFdx(clear), dFdy(clear));
    float facing = dot(slope / max(length(slope), 1e-4), vec2(-0.45, 0.89));
    float lumps = 0.35 + 0.65 * ss(0.30, 0.75, vnoise(q / 7.0));
    col *= 1.0 - 0.22 * edge * lumps * (1.0 - smoked);
    col += edge * lumps * (0.05 + 0.13 * max(facing, 0.0)) * (1.0 - smoked);
  }

  // ---- beads: a small upside-down city, a thin dark rim, a faint glint. No plastic shine. ----
  if (m > 0.001) {
    float z = sqrt(max(1.0 - l * l, 0.0));
    const vec3 L = vec3(-0.3522, 0.5535, 0.7547);   // up-left, towards the viewer
    vec2 lightDir = normalize(L.xy);
    // a lens shows a wide view: SPREAD pixels of city squeezed into every pixel of drop, so read a matching mip
    const float SPREAD = 10.0;
    vec2 bend = -n * r * SPREAD * (0.55 + 0.45 * l * l);
    vec3 seen = cityAt(P + bend, log2(SPREAD * uCityTexels));

    seen = mix(col * 1.25, seen, 0.62);
    float rim = ss(0.50, 0.90, l) * (0.55 + 0.25 * n.y + 0.15 * max(dot(n, lightDir), 0.0));
    float rimStrength = clamp(0.85 + (0.80 - uBeadDarkness) * 1.5, 0.15, 0.95);
    seen *= uBeadDarkness * (1.0 - rim * rimStrength) * (1.0 - 0.04 * n.y);
    float spec = pow(max(dot(normalize(vec3(n, z)), L), 0.0), 140.0);
    vec2 cd = n + 0.44 * lightDir;
    seen += spec * 0.13 + exp(-dot(cd, cd) / 0.06) * ss(1.0, 0.85, l) * 0.035;   // glint, and light focused opposite it
    col = mix(col, seen, m * 0.85);
  }

  // water the wiper left behind, lit by its slope
  if (masked && wiped.g > 0.004) {
    vec2 px = 1.0 / uMaskSize;
    float gx = texture(uMask, maskUV + vec2(px.x, 0)).g - texture(uMask, maskUV - vec2(px.x, 0)).g;
    float gy = texture(uMask, maskUV + vec2(0, px.y)).g - texture(uMask, maskUV - vec2(0, px.y)).g;
    float facing = dot(vec2(gx, gy), normalize(vec2(0.35, -0.55)));
    float h = ss(0.0, 0.6, wiped.g);
    col *= 1.0 - clamp(0.16 * h + 0.45 * max(-facing, 0.0), 0.0, 0.6);
    col += max(facing, 0.0) * 0.16 + h * 0.015;
  }

  col *= 1.0 - 0.42 * lip;
  col += glint * 0.20;

  // current word: a bokeh behind it, like a traffic light through the glass
  if (uWordMode == 1) {
    float sw = sdRB(q - (uWord.xy + uWord.zw * 0.5), uWord.zw * 0.5 + vec2(4.0, 0.0), 9.0);
    vec3 halo = uGlow * exp(-max(sw, 0.0) / 16.0) * 0.17 + mix(uGlow, vec3(1.0), 0.15) * ss(2.0, -6.0, sw) * 0.06;
    col += halo * uGlowStrength * (1.0 - 0.85 * ss(0.18, 0.44, peak));   // where a lamp already glows, the word needs the contrast
  }

  // linen grain, so it reads as painted
  float weave = sin(q.x * 2.3 + sin(q.y * 0.7)) * sin(q.y * 2.3 + sin(q.x * 0.6)) * 0.5 + 0.5;
  col *= 1.0 + uGrain * ((weave - 0.5) * 0.05 + (h12(floor(q * 1.2)) - 0.5) * 0.03);

  col = mix(col, vec3(0.075, 0.085, 0.10) + soft * 0.10, smoked * 0.84);

  // edge light and top sheen
  col += uEdgeSheen * (ss(-1.7, 0.0, sd) * 0.22 + ss(size.y - 70.0, size.y, q.y) * 0.035);
  outColor = vec4(clamp(col, 0.0, 1.0), coverage * uOpacity);
}
`;
