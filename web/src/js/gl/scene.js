// The city behind the page: one tall painting of a rainy avenue at dusk, clouds at the top, wet street at the
// bottom. Layers are drawn front to back and stop once a pixel is covered, so hidden ones cost nothing.
// Needs COMMON_GLSL (h11, h12, h22, ss, sdRB, vnoise) in front of it, and the room the page leaves free in uRoom.

/** The painting's height without extra floors, in viewport heights. `uExtra` adds floors until it is as tall as the page. */
export const WORLD_HEIGHT = 2.08;

export const SCENE_GLSL = /* glsl */ `
uniform float uExtra;            // viewport heights of extra floors, so the painting is as tall as the page
uniform vec3 uRoom;             // x: half the view's width, y: the page's side margin, z: what is free around its middle; 0 with one column
const float city_XC = -.05;     // middle of the avenue
const float city_HOR = .43;     // where the avenue vanishes
const float city_CURB = .27;    // far edge of the cross street
const vec3 city_AMBER = vec3(1., .79, .50);
const vec3 city_CORAL = vec3(1., .43, .33);
const vec3 city_VIOLET = vec3(.58, .56, 1.);
const vec3 city_RED = vec3(1., .20, .13);

float city_box(vec2 p, vec2 lo, vec2 hi, float a) {
  vec2 s = smoothstep(-a, a, min(p - lo, hi - p));
  return s.x * s.y;
}

// Same as vnoise, with a hash that does all four corners at once. Repeats every 71 units.
float city_noise(vec2 p) {
  vec2 i = floor(p), f = p - i;
  f *= f * (3. - 2. * f);
  vec4 q = mod(vec4(i, i + 1.), 71.) + vec4(26., 161., 26., 161.);
  q *= q;
  q = fract(q.xzxz * q.yyww * (1. / 951.135664));
  q.xy = mix(q.xy, q.zw, f.y);
  return mix(q.x, q.y, f.x);
}

float city_gauss(float x, float w) { x /= w; return exp(-x * x); }

float city_seg(vec2 p, vec2 a, vec2 b) {
  vec2 pa = p - a, ba = b - a;
  return length(pa - ba * clamp(dot(pa, ba) / dot(ba, ba), 0., 1.));
}

// Out-of-focus light: a flat disc with a slightly brighter rim, and a soft glow around it.
float city_bokeh(vec2 d, float r, float a) {
  float l = length(d);
  return ss(r + a, r - a, l) * (.62 + .38 * ss(.5, 1., l / r)) + .20 * exp(-l / (r * 1.9));
}

// Where a height would be without the extra floors. The street and the skyline keep their size; the middle stretches.
float city_fold(float y) { return y < .75 ? y : (y > 1. + uExtra ? y - uExtra : .75 + (y - .75) * .25 / (.25 + uExtra)); }

// Mist between the buildings: slate up high, coral behind the skyline, amber down in the avenue.
vec3 city_haze(vec2 p) {
  float x = p.x - city_XC;
  vec3 c = mix(vec3(.205, .215, .325), vec3(.30, .275, .41), ss(.75, 1.45, p.y));
  c = mix(c, vec3(.27, .29, .42), ss(1.6, 2., p.y));
  c = mix(c, vec3(.62, .37, .35), .75 * city_gauss(p.y - 1.50, .22) * (.45 + .55 * city_gauss(x, .75)));
  c = mix(c, vec3(.66, .42, .27), .80 * city_gauss(p.y - .43, .19) * city_gauss(x, .26));
  return c;
}

// Each octave is turned a little, so the clouds do not show the noise's square grid.
float city_cloud(vec2 q) {
  const mat2 TURN = mat2(.86, .50, -.50, .86);
  float n = city_noise(q * .9 + 4.4) * .40;
  q = TURN * q;
  n += city_noise(q * 2.03 + 7.1) * .30;
  q = TURN * q;
  return n + city_noise(q * 4.1 + 3.7) * .18 + city_noise(q * vec2(9.5, 7.) + 1.3) * .12;
}

vec3 city_sky(vec2 p, float t) {
  float x = p.x - city_XC;
  vec3 c = mix(vec3(.40, .34, .50), vec3(.17, .20, .30), ss(1.6, 2.2, p.y));
  c = mix(c, vec3(.84, .47, .38), .92 * city_gauss(p.y - 1.60, p.y > 1.60 ? .27 : .19) * (.55 + .45 * city_gauss(x, .9)));
  c += vec3(.22, .16, .05) * city_gauss(p.y - 1.58, .09) * city_gauss(x + .1, .45);

  // Thin far streaks across the glow, then the heavy deck with a lit belly.
  vec2 q = vec2(p.x * 1.15 - t * .004, p.y * 4.2);
  float bend = city_noise(q * vec2(1.3, .8) + 11.) - .5;
  float streak = city_noise(vec2(p.x * 2.1 + t * .003 + bend, p.y * 19. + bend * .8));
  c = mix(c, vec3(.34, .28, .41), .55 * ss(.50, .80, streak) * ss(1.45, 1.62, p.y) * ss(2.05, 1.8, p.y));
  q += bend * vec2(.5, .22);
  float n = city_cloud(q);
  float under = city_cloud(q - vec2(.06, .34));
  float d = ss(.40, .57, n + (p.y - 1.92) * .55);
  float lit = clamp((n - under) * 3.0 + .10, 0., 1.);
  float low = ss(2.35, 1.65, p.y);
  vec3 body = mix(vec3(.088, .112, .178), vec3(.205, .195, .305), low);
  vec3 rim = mix(vec3(.25, .27, .42), vec3(.74, .43, .42), low * low);
  return mix(c, mix(body, rim, lit * .72), d * (.95 - .20 * low));
}

// Chance that a window is lit now. Each one holds its state for a minute or two, then fades to a new one.
float city_lit(vec2 id, float h, float chance, float t) {
  float c = t / (70. + 80. * h) + h * 53.;
  float n = mod(floor(c), 89.) * 1.7, fade = ss(.975, 1., fract(c));
  float now = step(h12(id + n), chance);
  return fade > 0. ? mix(now, step(h12(id + n + 1.7), chance), fade) : now;
}

float city_tank(vec2 q, float a) {                                    // water tower, about 1 wide and 2 tall
  float body = city_box(q, vec2(-.40, .75), vec2(.40, 1.60), a);
  float roof = ss(a, -a, abs(q.x) - (2.02 - q.y) * 1.05) * ss(1.58 - a, 1.58 + a, q.y);
  float legs = ss(.040 + a, .040 - a, abs(abs(q.x) - .33 + q.y * .06)) * ss(.8, .7, q.y);
  legs = max(legs, ss(.026 + a, .026 - a, abs(q.y - .38)) * step(abs(q.x), .33));
  legs = max(legs, .8 * ss(.026 + a, .026 - a, abs(abs(q.x) - abs(q.y - .38) * .85)) * step(q.y, .75));
  return max(max(body, roof), legs * step(-.6, q.y));
}

// Shops along the pavement: how brightly the one at x is lit, 0 to 1. soft: width of its edges.
float city_shop(float x, float soft) {
  float f = x / .172 + 40.3, k = floor(f);
  f = abs(f - k - .5);
  return step(.40, h11(k * 2.3)) * (.55 + .45 * h11(k * 5.9)) * ss(.45, .45 - soft, f);
}

// One row of buildings, open in the middle where the avenue runs. rgb is not multiplied by a.
// size: building width, floor height, softness. shape: lowest roof, roof variation, half the gap, ground line.
// rise: how much taller the row gets towards the sides. air: how much mist is in front of it.
vec4 city_row(vec2 p, float t, float px, float seed, vec3 size, vec4 shape, float rise, vec3 wall, float air,
              float chance, vec3 haze, inout vec3 glow) {
  float ax = abs(p.x - city_XC);
  float u = ax - shape.z;
  float a = max(size.z, px * .8);
  float F = size.y;
  float folded = city_fold(p.y);
  // Taller buildings that still lean as much at the roof as they did.
  rise *= (shape.x - city_HOR) / (shape.x - city_HOR + uExtra);
  shape.x += uExtra;
  // Facades lean away from the vanishing point: everything above the horizon grows towards the sides.
  float grow = 1. + rise * ax;
  float roof = shape.x + shape.y + F * 2.6;
  if (u < -a - F || p.y < shape.w - a || p.y > city_HOR + (roof - city_HOR) * grow + F * 5.2) return vec4(0.);
  float y = p.y < city_HOR ? p.y : city_HOR + (p.y - city_HOR) / grow;
  float side = p.x > city_XC ? seed : seed + (F > .09 ? 44. : 41.);

  // The building this pixel belongs to, and its nearest neighbour.
  float f = max(u, 0.) / size.x, k = floor(f);
  float j0 = k < .5 ? 0. : h11(k + side) * .55;
  if (f < k + j0) { k -= 1.; j0 = k < .5 ? 0. : h11(k + side) * .55; }
  float j1 = h11(k + 1. + side) * .55;
  float lo = (k + j0) * size.x, hi = (k + 1. + j1) * size.x, w = hi - lo;
  float near = u - lo < hi - u ? k - 1. : k + 1.;
  float edge = min(u - lo, hi - u);
  float s = near < 0. ? 0. : ss(a, -a, edge) * .5;
  float hk = h11(k * 3.3 + side + .5), hn = h11(near * 3.3 + side + .5);
  float top = shape.x + shape.y * hk;
  float topN = shape.x + shape.y * hn;
  float mid = u - (lo + hi) * .5;

  // Many roofs step back once.
  float kind = h11(k * 5.1 + side + 2.);
  float stepH = kind > .45 ? F * (1. + 1.6 * kind) : F * .22;
  float stepW = kind > .45 ? w * .30 : w * .47;
  float cover = ss(-a, a, top - y);
  float upper = ss(-a, a, top + stepH - y) * ss(-a, a, stepW - abs(mid));
  cover = max(cover, upper);
  cover = mix(cover, near < 0. ? 0. : ss(-a, a, topN - y), s);
  if (near < 0.) cover *= ss(-a, a, u);

  // Things on the roof.
  float at = (h11(k + side + 9.) - .5) * stepW * .7;
  float up = p.y - city_HOR - (top + stepH - city_HOR) * (1. + rise * ((lo + hi) * .5 + at + shape.z));
  if (up > -F * .5 && up < F * 5.2) {
    vec2 q = vec2(mid - at, up) / F;
    float b = a / F;
    if (kind > .66 || (k < .5 && seed == 17. && p.x > city_XC)) {
      cover = max(cover, city_tank(q * (F > .09 ? 1.45 : 1.), b * (F > .09 ? 1.45 : 1.)));
    } else if (kind < .20 || (k < .5 && seed == 17.)) {
      float tall = 2.0 + 1.5 * hk;
      float mast = ss(.034 + b, .034 - b, abs(q.x)) * step(q.y, tall);
      mast = max(mast, .9 * ss(.024 + b, .024 - b, abs(q.y - tall * .62)) * step(abs(q.x), .40));
      mast = max(mast, .9 * ss(.024 + b, .024 - b, abs(q.y - tall * .78)) * step(abs(q.x), .24));
      cover = max(cover, mast);
      float l = length(q - vec2(0., tall));
      glow += city_RED * (1. - air * .4) * 1.1 * (ss(.10 + b, .10 - b, l) + .42 * exp(-l * 2.6) * ss(1.7, .5, l) * ss(0., F * .7, edge));
    } else {
      cover = max(cover, city_box(q, vec2(-.8, -.5), vec2(-.1, .45), b));
      cover = max(cover, city_box(q, vec2(.25, -.5), vec2(.50, .80), b));
      cover = max(cover, ss(.02 + b, .02 - b, abs(q.x + .55)) * step(q.y, 1.5) * step(-.5, q.y));
    }
  }
  if (F < .09) cover *= ss(shape.w - a, shape.w + F * 1.6, p.y);        // far rows sink into the mist, not into a straight line
  if (cover < .003) return vec4(0.);

  // Wall: uneven paint, a pale wet edge on the roof, darker towards the seams.
  float grain = city_noise(p * vec2(38., 11.) + seed) * .6 + city_noise(p * vec2(9., 70.) + seed) * .4;
  vec3 c = wall * (.80 + .42 * mix(h11(k + side + 6.), h11(near + side + 6.), s) + (grain - .5) * .34);
  float roofY = abs(mid) < stepW ? top + stepH : top;
  c += haze * .16 * ss(F * .10, 0., abs(roofY - y - F * .05));
  c *= .82 + .18 * ss(0., F * .5, edge);

  // Windows.
  float style = h11(k * 7.7 + side + 4.);
  float winW = F * (style < .35 ? .62 : (style < .7 ? .86 : 1.25));
  vec2 pane = style < .35 ? vec2(.27, .31) : (style < .7 ? vec2(.29, .27) : vec2(.44, .20));
  float inner = w - F * .7;
  float cols = max(floor(inner / winW), 1.);
  vec2 g = vec2((mid + cols * winW * .5) / winW, (top - F * .35 - y) / F);
  vec2 id = floor(g), q = fract(g) - .5;
  bool body = g.y > 0. && g.x > 0. && g.x < cols;
  bool block = g.y < 0. && kind > .45 && y < top + stepH - F * .45 && abs((id.x + .5 - cols * .5) * winW) + pane.x * winW < stepW - F * .1;
  float base = F > .09 ? .475 : shape.w + F * .4;                       // only whole windows above the shops
  if ((body || block) && top - F * (id.y + 1.25) > base) {
    q.y = -q.y;
    vec2 cell = vec2(winW, F);
    vec2 key = id + vec2(k * 17. + side, side * 3.);
    vec2 rnd = h22(key * 1.31 + 5.);
    float r = rnd.x;
    // Lights gather in patches, so the walls read as homes and not as noise.
    float patch_ = ss(.30, .78, city_noise(key * vec2(.42, .30)));
    // More people are home behind the hero's pane, so its fogged glass has lights to blur.
    float lit = city_lit(key, rnd.y, chance * (.25 + 1.65 * patch_) + .22 * city_gauss(folded - 1.42, .20) * city_gauss(ax, .5), t);
    vec2 e = pane - abs(q);
    vec2 m = smoothstep(-a / cell, a / cell, e);
    float glass = m.x * m.y;
    if (F > .05) {                                                     // sills and ledges, only up close
      c = mix(c, c * .62, ss(.035, .0, abs(q.y + pane.y + .09)) * ss(pane.x + .09, pane.x + .05, abs(q.x)));
      c += haze * .09 * ss(.022, .0, abs(q.y + pane.y + .045)) * ss(pane.x + .09, pane.x + .05, abs(q.x));
      if (style > .55) c += haze * .07 * ss(.03, 0., abs(q.y - .48));
    }
    vec3 tone = r < .07 ? vec3(.60, .66, .98) : mix(vec3(1., .56, .34), city_AMBER, ss(.07, .6, r));
    if (glass > 0.) {
      float shade = .50 + .50 * ss(-pane.y, pane.y, q.y + (r - .5) * .3);
      float curtain = r > .62 ? 1. - .55 * ss(.35, .75, abs(q.x) / pane.x) : 1.;
      curtain *= r < .33 ? 1. - .6 * ss(.0, .06, q.y - pane.y * (r * 4. - .5)) : 1.;
      float bar = style < .7 ? 1. - .45 * ss(.05 + a / winW, .02, abs(q.x)) : 1. - .3 * ss(.03, .0, abs(abs(q.x) - .16));
      vec3 dark = mix(c * .66, haze * .62, .38 + .30 * ss(-pane.y, pane.y, q.y));
      c = mix(c, mix(dark, tone * shade * curtain * bar * (.62 + .38 * rnd.y), lit * .86), glass);
    }
    c += tone * lit * .055 * exp(-dot(q, q) * 5.);                     // spill on the wall
    // A fire escape in front of some of the near ones.
    if (F > .09 && style < .7 && h11(k * 9.1 + side) > .35) {
      float ex = (mid - (h11(k * 2.9 + side) - .5) * w * .3) / (F * .62);
      if (abs(ex) < 1.05 && top - F * (floor(g.y + .22) + .9) > base) {
        float fy = fract(g.y + .22), flip = mod(floor(g.y + .22), 2.) < .5 ? 1. : -1.;
        float e1 = a / F, e2 = a / (F * .62);
        float iron = ss(.018 + e1, .018 - e1, abs(fy - .96));
        iron = max(iron, ss(.010 + e1, .010 - e1, abs(fy - .74)));
        iron = max(iron, .75 * ss(.10 + e2, .10 - e2, abs(fract(ex * 5.) - .5) * .8) * step(.74, fy) * step(fy, .96));
        iron = max(iron, ss(.040 + e1, .040 - e1, abs(fy + .04 - (.5 + .5 * ex * flip))) * step(abs(ex), .8));
        c = mix(c, wall * .50, iron * .85 * ss(1.02, .98, abs(ex)));
      }
    }
  }
  // Shop fronts at street level.
  if (F > .09 && y < .475) {
    float on = city_shop(p.x, .06);
    float fx = fract(p.x / .172 + 40.3), hs = h11(floor(p.x / .172 + 40.3) * 3.1);
    float glassS = ss(.330, .336, y) * ss(.428, .420, y);
    vec3 inside = mix(vec3(1., .60, .36), vec3(1., .82, .58), hs) * (.24 + .40 * ss(.33, .43, y));
    inside *= .76 + .24 * city_noise(vec2(p.x * 40., y * 30.));
    float shelf = .336 + .040 * h11(floor(p.x * 38.)) * ss(.5, .36, abs(fract(p.x * 38.) - .5));
    inside *= 1. - .50 * ss(.004, -.004, y - shelf);                   // things in the window
    inside *= 1. - .55 * ss(.022, .012, abs(fract(fx * 3. + .02) - .5));
    vec2 bulb = vec2(abs(abs(fx - .5) - .20) * .172, y - .404);        // hanging lamps
    inside += vec3(.55, .42, .26) * exp(-dot(bulb, bulb) * 5200.);
    c = mix(c, mix(c * .7 + haze * .10, inside, step(.01, on) * on), glassS * ss(.46, .44, abs(fx - .5)));
    float awn = ss(.418, .422, y) * ss(.452, .446, y) * ss(.485, .47, abs(fx - .5));
    vec3 cloth = mix(vec3(.30, .16, .18), vec3(.19, .17, .30), step(.5, hs));
    cloth *= .82 + .20 * ss(.40, .60, abs(fract(fx * 7.) - .5) * 2.) + on * .35 * ss(.44, .42, y);
    c = mix(c, cloth, awn * .9);
  }
  return vec4(mix(c, haze, clamp(air * (1. + .6 * ss(1.05, .45, folded)), 0., .93)), cover);
}

// The landmark at the end of the avenue.
float city_spire(vec2 p, float a) {
  p.x = abs(p.x - city_XC + .012);
  float c = city_box(p, vec2(-1., .4), vec2(.050, 1.62), a);
  c = max(c, city_box(p, vec2(-1., .4), vec2(.036, 1.71), a));
  c = max(c, city_box(p, vec2(-1., .4), vec2(.022, 1.775), a));
  return max(c, ss(a, -a, p.x - .010 * ss(1.95, 1.77, p.y)) * step(p.y, 1.95));
}

// A neon tube: pale core, coloured body, soft air around it. d: distance to its middle line, l: to the sign's middle.
vec3 city_tube(float d, float l, vec3 c) {
  d = abs(d);
  return (c * .62 + .16) * ss(.0040, .0010, d) + c * (.34 * exp(-d * 105.) + .20 * exp(-l * 13.));
}

float city_drop(vec2 p, float r) {                                    // the app icon's water drop
  p.x = abs(p.x);
  float k = r / (r * 2.15);
  float b = sqrt(1. - k * k);
  float tip = dot(p, vec2(-k, b));
  if (tip < 0.) return length(p) - r;
  if (tip > b * r * 2.15) return length(p - vec2(0., r * 2.15));
  return dot(p, vec2(b, k)) - r;
}

// The signs only hang where the page has no text or controls: in its side margins and between its columns.
const float city_SIGN = .15;    // room a full-size bowl or moon needs
float city_signScale() { return min(uRoom.y / city_SIGN, 1.); }        // below .75 there is no sign
float city_dropScale() { return uRoom.z > 0. ? min(uRoom.z / .066, 1.) : 1.; }   // likewise, below .6
float city_signX() { return uRoom.x - min(uRoom.y * .5, .16); }
// Middle of the drop sign, or x = 9 where it does not fit. High over the avenue it is gone by the time the real icon shows up.
vec2 city_dropAt() {
  if (uRoom.z > 0.) return city_dropScale() > .6 ? vec2(0., 1.11) : vec2(9.);
  return uRoom.y > .070 ? vec2(.036 - uRoom.x, .80) : vec2(9.);
}

void city_neon(vec2 p, float t, float px, inout vec3 c, inout vec3 glow) {
  if (p.y < .40 || p.y > 1.45) return;
  float a = max(.0018, px * .8);
  vec3 plate = vec3(.062, .066, .110);
  // Blade sign: the drop, and under it a waveform turned on its side. Over the avenue it hangs from a wire.
  vec2 at = city_dropAt();
  vec2 q = (p - at) / city_dropScale();
  float l = length(q);
  if (at.y > 1. && abs(p.x - city_XC) < .30) {
    float wire = q.y - .112 - .55 * q.x * q.x;
    c = mix(c, plate, .85 * ss(.0011 + a, .0011 - a, abs(wire)));
    c = mix(c, plate, ss(a, -a, abs(abs(q.x) - .020) - .0012) * step(.09, q.y) * step(wire, 0.));
  }
  if (l < .34) {
    float box = sdRB(q, vec2(.031, .092), .012);
    c = mix(c, plate, ss(a, -a, box) * .96);
    float bars = 1.;
    for (int i = 0; i < 4; i++) {
      float half_ = .005 + .011 * h11(float(i) + 2.) + .003 * sin(t * 1.3 + float(i) * 2.);
      vec2 m = vec2(0., -.018 - .0145 * float(i));
      bars = min(bars, city_seg(q, m - vec2(half_, 0.), m + vec2(half_, 0.)));
    }
    float hum = .94 + .06 * sin(t * 2.1) * sin(t * 3.7 + 1.);
    glow += city_tube(min(abs(city_drop(q - vec2(0., .036), .0165)), bars), l, city_VIOLET) * hum;
    glow += city_VIOLET * .20 * ss(.0035, .0005, abs(box + .005));
  }
  // A bowl with steam.
  float fit = city_signScale();
  q = (p - vec2(-city_signX(), .735)) / fit;
  l = length(q);
  if (l < .34 && fit > .75) {
    c = mix(c, plate * 1.2, .94 * ss(a, -a, sdRB(q - vec2(0., -.003), vec2(.066, .062), .014)));
    float bowl = q.y < 0. ? abs(l - .044) : 1.;
    bowl = min(bowl, city_seg(q, vec2(-.053, .002), vec2(.053, .002)));
    bowl = min(bowl, city_seg(q, vec2(-.018, -.050), vec2(.018, -.050)));
    float sway = .0045 * sin(q.y * 120. - t * .8);
    float steam = min(min(abs(q.x + sway), abs(q.x - .018 + sway)), abs(q.x + .018 + sway));
    steam = max(steam, abs(q.y - .032) - .013);
    glow += city_tube(bowl, l, city_CORAL);
    glow += city_tube(steam, l + .06, city_AMBER) * .6;
  }
  // A moon, and rings for wide screens.
  q = (p - vec2(city_signX(), .945)) / fit;
  l = length(q);
  if (l < .34 && fit > .75) {
    float bite = length(q - vec2(.0195, .010));
    vec2 out_ = q * .036 / max(l, 1e-4) - vec2(.0195, .010);           // nearest points on both circles
    vec2 in_ = (q - vec2(.0195, .010)) * .031 / max(bite, 1e-4) + vec2(.0195, .010);
    float moon = min(length(out_) > .031 ? abs(l - .036) : 1., length(in_) < .036 ? abs(bite - .031) : 1.);
    moon = min(moon, min(length(q - vec2(.0026, .0359)), length(q - vec2(.0306, -.0189))));   // the horns
    c = mix(c, plate * 1.2, .94 * ss(a, -a, sdRB(q, vec2(.056), .014)));
    glow += city_tube(moon, l, city_AMBER) * .8;
  }
  q = p - vec2(-1.10, .98);
  l = length(q);
  if (l < .34) glow += city_tube(min(abs(l - .040), abs(l - .026)), l, city_VIOLET) * .75;
}

// Traffic light: 0 red, 1 amber, 2 green.
int city_signal(float t) {
  float c = mod(t, 31.);
  return c < 15. ? 0 : (c < 27.5 ? 2 : 1);
}

vec3 city_signalColor(int s) {
  return s == 0 ? city_RED : (s == 1 ? vec3(1., .62, .18) : vec3(.30, .85, .66));
}

// A light's long smear on wet asphalt. dx: sideways distance, below: how far under the light's foot.
float city_smear(float dx, float w, float below, float len) {
  w *= 1. + below * 3.;
  return exp(-abs(dx) / w) * exp(-max(below, 0.) / len) * ss(-.006, .012, below);
}

vec3 city_ground(vec2 p, float t, float px, vec3 haze) {
  float x = p.x - city_XC;
  float depth = max(city_HOR - p.y, .002);
  float lat = x / depth;
  float walk = max(ss(1.18, 1.24, abs(lat)) * ss(city_CURB - .003, city_CURB + .002, p.y), 0.);
  vec2 g = vec2(p.x * 7. / (depth + .12), 1. / (depth + .05));
  float rough = city_noise(g * vec2(3., 9.));
  float pool = ss(.42, .70, city_noise(g * vec2(.55, 1.1) + 3.));
  vec3 c = mix(vec3(.082, .092, .135), vec3(.135, .14, .20), ss(0., .28, p.y));
  c *= .90 + .20 * rough;
  c = mix(c, vec3(.155, .152, .205) * (.94 + .12 * rough), walk);
  c += vec3(.032, .036, .062) * pool * (1. - walk);                      // puddles hold some sky

  c = mix(c, haze * .85, exp(-depth * 34.));                           // the far end is lost in the mist

  // Wet paint: a zebra crossing in front of the avenue.
  float z = ss(.236, .240, p.y) * ss(.268, .264, p.y) * step(abs(lat), 1.11);
  c += vec3(.10, .10, .13) * z * ss(.32, .28, abs(fract(lat * 3.6) - .5)) * (.6 + .4 * rough);
  // Curb.
  c += vec3(.10, .09, .11) * ss(.0035, 0., abs(p.y - city_CURB)) * ss(1.16, 1.22, abs(lat));

  // Reflections: soft smears, broken into dashes by the ripples.
  float ripple = city_noise(vec2(p.x * 17., p.y * 170. + t * .8)) - .5;
  float slow = city_noise(vec2(p.x * 5. + 4., p.y * 46. - t * .35)) - .5;
  float wx = p.x + (ripple * .012 + slow * .014) * (.4 + 3. * depth);
  float dash = .30 + .85 * ss(-.32, .34, ripple + slow * .6);
  float wet = dash * (.60 + .60 * pool) * mix(1., .40, walk);
  float d = city_CURB + .02 - p.y;
  vec3 r = haze * vec3(1.05, .85, .75) * .62 * exp(-depth * 3.0) * city_gauss(wx - city_XC, .10 + depth * .42);
  r += vec3(1., .70, .46) * .34 * city_shop(wx, .4) * exp(-max(d, 0.) * 8.) * ss(.02, .10, abs(wx - city_XC) - .10);
  r += city_VIOLET * .30 * step(.001, uRoom.z) * city_smear(wx + .07, .024, d, .26);
  r += vec3(.95, .62, .72) * .50 * city_smear(wx - .190, .026, d, .12);
  r += city_CORAL * .34 * step(.75, city_signScale()) * city_smear(wx + city_signX(), .040, d, .24);
  r += city_AMBER * .46 * city_smear(wx + .43, .020, d, .24);
  r += city_AMBER * .46 * city_smear(wx - .74, .020, d, .24);
  r += city_AMBER * .40 * city_smear(abs(wx) - 1.16, .022, d, .24);
  r += city_signalColor(city_signal(t)) * .44 * step(.001, uRoom.z) * city_smear(wx + .135, .014, d, .22);
  return c + r * wet;
}

// Cars on the cross street: a soft dark body between a headlight and a tail light.
void city_lane(vec2 p, float t, float px, float y, float dir, float cell, float r, float seed,
               inout vec3 c, inout vec3 glow) {
  if (p.y > y + r * 6.) return;
  float x = (p.x * dir - t * (.016 + .004 * seed)) / cell + seed * 3.3;
  float id = floor(x), h = h11(mod(id, 211.) * 1.7 + seed * 9.);
  if (h > .74) return;
  float len = r * 8.4;
  float at = mix(.30, .70, fract(h * 13.7)) * cell;
  vec2 q = vec2((x - id) * cell - at, p.y - y);
  if (abs(q.x) > len * 2.4) return;
  float a = r * .5;
  // Lower body and a sloped cabin, blurred together.
  float body = sdRB(q - vec2(0., r * 1.35), vec2(len, r * 1.45), r * 1.1);
  float cab = sdRB(q - vec2(-r * .7, r * 3.5), vec2(len * .56 - (q.y - r * 3.5) * .75, r * 1.75), r * 1.3);
  float m = ss(a, -a, min(body, cab));
  float cabin = ss(a, -a, sdRB(q - vec2(-r * .7, r * 3.65), vec2(len * .49 - (q.y - r * 3.5) * .75, r * .95), r * .6));
  c = mix(c, vec3(.066, .074, .115) + vec3(.03, .03, .05) * ss(0., r * 5., q.y), m * .96);
  c = mix(c, vec3(.17, .155, .20), cabin * .60 * ss(r * .16, r * .34, abs(q.x + r * .9)));
  c += vec3(.20, .18, .25) * ss(a * 1.2, 0., abs(min(body, cab) + a * .7)) * ss(r * 2.2, r * 4.6, q.y) * .6;
  vec2 front = q - vec2(len * .95, r * 1.35), back = q - vec2(-len * .95, r * 1.6);
  glow += vec3(1.12, .90, .58) * city_bokeh(front, r * .95, r * .2);
  glow += city_RED * city_bokeh(back, r * .85, r * .2);
  glow += vec3(1., .82, .55) * .16 * exp(-abs(front.y + r) / (r * 1.3)) * ss(0., r * 2., front.x) * exp(-max(front.x, 0.) / (r * 6.));
  float below = -q.y - r * .3;
  if (below > -r) {
    float wob = (city_noise(vec2(p.x * 20., p.y * 120. + t * 1.1)) - .5) * r * .9 * (1. + below * 8.);
    float dash = .25 + .9 * city_noise(vec2(p.x * 14., p.y * 210. - t));
    glow += vec3(1., .82, .58) * .42 * dash * city_smear(front.x + wob, r * .9, below, .085);
    glow += city_RED * .46 * dash * city_smear(back.x + wob, r * .9, below, .085);
  }
}

// The far corner: shelter, lamps, signal, and somebody waiting.
void city_corner(vec2 p, float t, float px, inout vec3 c, inout vec3 glow) {
  if (p.y > .75 || p.y < .2) return;
  vec3 ink = vec3(.055, .062, .10);
  float a = max(.0016, px * .8);

  // Shelter.
  vec2 q = p - vec2(.15, .292);
  if (q.x > -.12 && q.x < .50) {
    float room = city_box(q, vec2(.0, .012), vec2(.365, .172), a);
    c = mix(c, c * .55 + vec3(.20, .165, .15) * (.55 + .9 * q.y / .17), room * .72);
    c += vec3(.10, .10, .13) * room * ss(.012, 0., abs(fract(q.x * 6. - q.y * 2.3) - .5) - .06) * .35;
    c = mix(c, ink, city_box(q, vec2(.115, .046), vec2(.335, .053), a));
    c = mix(c, ink, max(city_box(q, vec2(.14, .0), vec2(.146, .05), a), city_box(q, vec2(.30, .0), vec2(.306, .05), a)));
    // Someone on the bench, looking at a phone.
    float sit = ss(a, -a, sdRB(q - vec2(.222, .076), vec2(.013, .026), .011));
    sit = max(sit, ss(a, -a, length(q - vec2(.226, .113)) - .0105));
    sit = max(sit, ss(a, -a, city_seg(q, vec2(.222, .055), vec2(.247, .053)) - .0065));
    sit = max(sit, ss(a, -a, city_seg(q, vec2(.247, .053), vec2(.248, .008)) - .0048));
    sit = max(sit, ss(a, -a, city_seg(q, vec2(.224, .09), vec2(.244, .078)) - .0045));
    c = mix(c, ink * 1.1, sit * .96);
    glow += vec3(.55, .65, 1.) * .5 * exp(-length(q - vec2(.249, .083)) * 190.);
    float post = max(city_box(q, vec2(.0, 0.), vec2(.005, .18), a), city_box(q, vec2(.360, 0.), vec2(.365, .18), a));
    post = max(post, city_box(q, vec2(.078, 0.), vec2(.082, .18), a));
    c = mix(c, ink, post);
    c = mix(c, ink, ss(a, -a, sdRB(q - vec2(.182, .180), vec2(.200, .007), .004)));
    c += vec3(.22, .20, .27) * ss(.003, 0., abs(q.y - .1875)) * step(abs(q.x - .182), .197);
    glow += city_AMBER * .55 * ss(.0045, .001, abs(q.y - .1705)) * city_box(q, vec2(.09, 0.), vec2(.35, .2), .01);
    // Lit panel: a small sunset poster.
    vec2 s = q - vec2(.0405, .092);
    float panel = ss(a, -a, sdRB(s, vec2(.0335, .066), .004));
    vec3 art = mix(vec3(.98, .60, .47), vec3(.62, .57, .96), ss(-.045, .06, s.y));
    art = mix(art, vec3(1., .90, .74), ss(.0165, .0140, length(s - vec2(.004, .012))));
    art = mix(art, vec3(.34, .28, .55), ss(.002, -.002, s.y + .026 - .010 * sin(s.x * 90. + 1.)));
    c = mix(c, art * .88, panel);
    glow += vec3(.80, .58, .72) * .17 * exp(-max(sdRB(s, vec2(.034, .066), .004), 0.) * 24.) * (1. - panel);
  }

  // Signal on a mast arm over the avenue.
  // With one column there is always text or a button in front of it, so it is left out.
  if (uRoom.z > 0.) {
  float pole = city_box(p, vec2(-.226, .275), vec2(-.2195, .655), a);
  pole = max(pole, city_box(p, vec2(-.226, .640), vec2(-.125, .645), a));
  pole = max(pole, ss(a, -a, sdRB(p - vec2(-.135, .608), vec2(.0125, .034), .004)));
  c = mix(c, ink, pole);
  int now = city_signal(t);
  vec2 l = p - vec2(-.135, now == 0 ? .630 : (now == 1 ? .608 : .586));
  glow += city_signalColor(now) * (1.0 * ss(.0088, .0062, length(l)) + .34 * exp(-length(l) * 26.));
  }

  // Street lamps. They stand far apart, so only the nearest one matters.
  float lx = p.x < -.80 ? -1.16 : (p.x < .15 ? -.43 : (p.x < .95 ? .74 : 1.16));
  float dir = lx < 0. ? 1. : -1.;
  vec2 d = p - vec2(lx, .665);
  float lamp = city_box(p, vec2(lx - .003 - dir * .05, .275), vec2(lx + .003 - dir * .05, .672), a);
  lamp = max(lamp, ss(a, -a, city_seg(d, vec2(-dir * .05, .006), vec2(0., .010)) - .0024));
  c = mix(c, ink, lamp);
  glow += vec3(1.12, .84, .47) * city_bokeh(d, .0125, .003);
  float down = -d.y;
  if (down > 0.) glow += city_AMBER * .13 * exp(-down * 5.) * ss(1., .1, abs(d.x) / (.012 + down * .42)) * ss(.40, .30, down);
}

// Traffic far down the avenue, and one person crossing with an umbrella.
void city_avenue(vec2 p, float t, float px, inout vec3 c, inout vec3 glow) {
  float x = p.x - city_XC;
  if (abs(x) > .24 || p.y < .16 || p.y > .60) return;
  for (int i = 0; i < 7 && p.y < .47; i++) {
    // Oncoming headlights keep left, tail lights right; each side only needs its own.
    float k = x < 0. ? 0. : 1.;
    float z = fract((float(i) + .37 * k + .3 * fract(float(i) * .37 + k * .71)) / 7. + (k * 2. - 1.) * t * .006);
    float s = 1. / (1. + z * 9.);
    float fade = ss(0., .10, z) * ss(1., .75, z);
    vec2 d = vec2(abs(x) - .079 * s, p.y - city_HOR + .105 * s);
    d.x = abs(d.x) - .020 * s;
    float r = .0095 * s + .0014;
    vec3 tint = k < .5 ? vec3(1., .86, .64) : city_RED;
    glow += tint * fade * (.60 * city_bokeh(d, r, r * .22 + px * .5) + .16 * city_smear(d.x, r * .8, -d.y, .055))
          * ss(0., .012 * s, abs(x));
  }
  // Lamps along both kerbs.
  for (int i = 0; i < 5 && p.y > .42; i++) {
    float s = 1. / (1.15 + float(i) * .85);
    vec2 d = vec2(abs(x) - .165 * s, p.y - city_HOR - .150 * s);
    glow += vec3(1., .72, .38) * .62 * city_bokeh(d, .0068 * s + .0014, .002);
  }

  vec2 q = p - vec2(.012, .250);
  float a = max(.0013, px * .8);
  q.x -= .0012 * sin(t * .7) * q.y * 9.;
  float who = ss(a, -a, sdRB(q - vec2(0., .045), vec2(.0098 + .14 * max(.058 - q.y, 0.), .0275), .008)) * .98;
  who = max(who, ss(a, -a, length(q - vec2(.0015, .0785)) - .0084));
  who = max(who, ss(a, -a, city_seg(q, vec2(-.0045, .025), vec2(-.0055, .0)) - .0040));
  who = max(who, ss(a, -a, city_seg(q, vec2(.0050, .025), vec2(.0068, .002)) - .0040));
  vec2 b = q - vec2(.004, .086);
  float dome = max(length(b * vec2(1., 1.35)) - .040, -b.y + .0045 * abs(sin(b.x * 118.)));
  who = max(who, ss(a, -a, dome));
  who = max(who, ss(a, -a, city_seg(q, vec2(.004, .05), vec2(.004, .121)) - .0012));
  c = mix(c, vec3(.060, .058, .095), who * .97);
  c += vec3(.75, .48, .32) * ss(.0032, 0., abs(dome)) * ss(.01, .03, b.y + .01) * .55;   // light caught on the rim
  glow *= 1. - who * .9;
  // Their own dark reflection.
  float w = .016 + .010 * city_noise(vec2(3., p.y * 160. + t));
  c *= 1. - .55 * ss(w, w * .3, abs(q.x + (city_noise(vec2(1., p.y * 130. - t)) - .5) * .012)) * ss(.002, -.006, q.y) * ss(-.09, -.01, q.y);
}

// p: viewport heights, x = 0 in the middle, y = 0 at the bottom of the street. t: seconds. px: one output pixel.
vec3 city(vec2 p, float t, float px) {
  vec2 f = vec2(p.x, city_fold(p.y));
  vec3 haze = city_haze(f);
  vec3 col = vec3(0.), glow = vec3(0.), over = vec3(0.);
  float left = 1.;                                                     // how much still shows through
  // A slight wobble, so no edge is ruler straight.
  vec2 w = p + .0006 * sin(p.yx * vec2(61., 53.) + 2. * sin(p * vec2(17., 23.)));

  vec3 lamp = vec3(0.);
  vec4 r = city_row(w, t, px, 11., vec3(.300, .105, .0024), vec4(.94, .20, .19, .315), .34,
                    vec3(.078, .092, .140), .10, .30, haze, lamp);
  col += r.rgb * r.a; glow += lamp; left = 1. - r.a;
  if (left > .004) {
    lamp = vec3(0.);
    r = city_row(w, t, px, 17., vec3(.190, .062, .0012), vec4(1.34, .17, .115, .355), .22,
                 vec3(.112, .125, .190), .24, .34, haze, lamp);
    col += left * r.rgb * r.a; glow += left * lamp; left *= 1. - r.a;
  }
  if (left > .004) {
    lamp = vec3(0.);
    r = city_row(w, t, px, 29., vec3(.130, .040, .0013), vec4(1.47, .19, .055, .385), .12,
                 vec3(.17, .17, .255), .44, .36, haze, lamp);
    col += left * r.rgb * r.a; glow += left * lamp; left *= 1. - r.a;
  }
  if (left > .004) {
    lamp = vec3(0.);
    r = city_row(w, t, px, 57., vec3(.085, .026, .0020), vec4(1.55, .19, .012, .41), .06,
                 vec3(.24, .225, .33), .62, .36, haze, lamp);
    col += left * r.rgb * r.a; glow += left * lamp * .6; left *= 1. - r.a;
  }
  if (left > .004) {
    vec3 back;
    if (p.y < city_HOR) back = city_ground(p, t, px, haze);
    else {
      back = f.y > 1.45 ? city_sky(f, t) : haze;
      back = mix(back, mix(haze, vec3(.32, .28, .41), .35), .72 * city_spire(f, max(.0026, px)) * ss(1.0, 1.45, f.y));
    }
    col += left * back;
  }

  if (p.y < .75) {
    float mist = city_gauss(p.y - .40, .045) * city_gauss(p.x - city_XC, .20);
    col = mix(col, haze * vec3(.92, .88, .90), .72 * mist);
    city_avenue(p, t, px, col, over);
    city_corner(p, t, px, col, over);
    city_lane(p, t, px, .168, -1., 1.05, .0125, 1., col, over);
    city_lane(p, t, px, .045, 1., 1.45, .0190, 2., col, over);
  }
  // Warning lights right behind the hero's pane: the red coins in its fogged glass.
  for (int i = 0; i < 3 && f.y > 1.3 && f.y < 1.7; i++) {
    vec2 d = f - (i == 0 ? vec2(-.255, 1.560) : (i == 1 ? vec2(.105, 1.475) : vec2(.330, 1.425)));
    float a = max(.0012, px * .8);
    col = mix(col, vec3(.07, .075, .12), ss(a, -a, abs(d.x) - .0014) * step(d.y, 0.) * step(-.055, d.y));
    over += city_RED * 1.15 * city_bokeh(d, .0062, .0015);
  }
  vec3 sign = vec3(0.);
  // The signs hang again every couple of screens, mirrored in turn.
  float block_ = floor((p.y - .40) / 2.1);
  // With one column the lowest one would hang behind the download steps, so it is left out.
  if (block_ * 2.1 <= uExtra && (block_ > 0. || uRoom.z > 0. || uRoom.y > city_SIGN * .75)) city_neon(vec2(mod(block_, 2.) > .5 ? -p.x : p.x, p.y - max(block_, 0.) * 2.1), t, px, col, sign);
  over += glow + sign;
  col += over * (1. - .35 * col);

  // Soft shoulder, so stacked lights never clip, then dither against banding.
  col = mix(col, 1. - exp(-1.35 * col), ss(.45, 1.1, max(col.r, max(col.g, col.b))));
  return col + (h12(gl_FragCoord.xy) - .5) * (2. / 255.);
}
`;
