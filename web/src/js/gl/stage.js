// The WebGL 2 renderer: one canvas behind the page draws the city, the falling rain and every pane of glass.
import { onFrame } from '../clock.js';
import { preferences } from '../preferences.js';
import { GLASS_DEFAULTS, GLASS_GLSL } from './glass.js';
import { MASK_GLSL, WIPER_GLSL } from './mask.js';
import { SCENE_GLSL, WORLD_HEIGHT } from './scene.js';

/**
 * @typedef {{ x: number, y: number, w: number, h: number }} Rect  CSS pixels from the pane's top-left corner, y down
 * @typedef {'moving' | 'resting' | 'hidden'} Wiper
 * @typedef {{ word: Rect | null, line: Rect | null, wiperX: number, wiper: Wiper, shiftY: number }} Reading
 * @typedef {{
 *   fog: number,
 *   textBand: Rect | null,
 *   rebead?: 'slow' | 'fast',
 *   brush: { from: [number, number], to: [number, number] } | null,
 *   glow: [number, number, number],
 *   reading: Reading | null,
 * }} PaneFrame
 * @typedef {{
 *   radius?: number,
 *   mask?: 'wipe' | 'none',
 *   seed?: number,
 *   frame: (dt: number, now: number) => PaneFrame,
 * }} PaneOptions
 * @typedef {{ remove: () => void }} Pane
 * @typedef {{ addPane: (element: Element, options: PaneOptions) => Pane }} Stage
 */

/** Hashes, noise and shapes, named as in the app's shaders. They come before SCENE_GLSL, so the city can use them. */
export const COMMON_GLSL = `
float h11(float p) { p = fract(p * .1031); p *= p + 33.33; p *= p + p; return fract(p); }
float h12(vec2 p) { vec3 p3 = fract(vec3(p.xyx) * .1031); p3 += dot(p3, p3.yzx + 33.33); return fract((p3.x + p3.y) * p3.z); }
vec2 h22(vec2 p) { vec3 p3 = fract(vec3(p.xyx) * vec3(.1031, .1030, .0973)); p3 += dot(p3, p3.yzx + 33.33); return fract((p3.xx + p3.yz) * p3.zy); }
// smoothstep that is also defined for e0 > e1
float ss(float e0, float e1, float x) { float t = clamp((x - e0) / (e1 - e0), 0., 1.); return t * t * (3. - 2. * t); }
// value noise, 0…1
float vnoise(vec2 p) {
  vec2 i = floor(p), f = p - i;
  f = f * f * (3. - 2. * f);
  return mix(mix(h12(i), h12(i + vec2(1, 0)), f.x), mix(h12(i + vec2(0, 1)), h12(i + vec2(1, 1)), f.x), f.y);
}
// signed distance to a rounded box: b is half its size, r its corner radius
float sdRB(vec2 p, vec2 b, float r) { vec2 q = abs(p) - b + r; return length(max(q, 0.)) + min(max(q.x, q.y), 0.) - r; }
`;

const HEADER = `#version 300 es
precision highp float;
precision highp int;
precision highp sampler2D;
`;

const FULL_VERTEX = `${HEADER}
void main() { gl_Position = vec4(vec2(gl_VertexID == 1 ? 3 : -1, gl_VertexID == 2 ? 3 : -1), 0, 1); }`;

const QUAD_VERTEX = `${HEADER}
uniform vec4 uQuad;     // canvas space
uniform vec2 uCanvas;   // canvas size in CSS pixels
void main() {
  vec2 corner = vec2(gl_VertexID & 1, gl_VertexID >> 1);
  gl_Position = vec4((uQuad.xy + corner * uQuad.zw) / uCanvas * 2.0 - 1.0, 0, 1);
}`;

const CITY_FRAGMENT = `${HEADER}${COMMON_GLSL}${SCENE_GLSL}
uniform vec3 uView;   // xy: the texture's bottom-left corner in the world. z: world units per texel.
uniform float uTime;
out vec4 outColor;
void main() { outColor = vec4(max(city(uView.xy + gl_FragCoord.xy * uView.z, uTime, uView.z), 0.0), 1.0); }`;

// Out of focus like a lens, not like a Gaussian: lights swell into round coins instead of fading away.
const BLUR_FRAGMENT = `${HEADER}
uniform sampler2D uSource;
uniform vec2 uSize;
uniform vec2 uRadius;   // of a coin, in uv
uniform float uLod;
out vec4 outColor;
void main() {
  vec2 uv = gl_FragCoord.xy / uSize;
  vec4 sum = vec4(0.0);
  const int TAPS = 180;
  for (int i = 0; i < TAPS; i++) {
    float r = sqrt((float(i) + 0.5) / float(TAPS)), angle = float(i) * 2.399963;
    vec3 c = textureLod(uSource, uv + uRadius * r * vec2(cos(angle), sin(angle)), uLod).rgb;
    float light = max(c.r, max(c.g, c.b));
    float w = (1.0 - smoothstep(0.86, 1.0, r) * 0.8) * (1.0 + 14.0 * light * light * light);
    sum += vec4(c * w, w);
  }
  outColor = vec4(sum.rgb / sum.w, 1.0);
}`;

// The city as seen between the panes, with rain falling in front of it.
const OUTSIDE_FRAGMENT = `${HEADER}${COMMON_GLSL}
uniform vec2 uScale;
uniform sampler2D uCity;
uniform sampler2D uSoft;
uniform vec4 uCityUV;
uniform float uViewBottom;   // canvas space
uniform float uScroll;       // how far the page has scrolled, so the rain moves with it
uniform float uRainTime;
out vec4 outColor;

float streaks(vec2 p, vec2 cell, float speed, float width, float len, float amount, float seed) {
  p.x += p.y * 0.085;   // slant
  float column = floor(p.x / cell.x);
  vec2 k = h22(vec2(column, seed));
  float y = (p.y + uRainTime * speed * (0.85 + 0.3 * k.x)) / cell.y + k.y * 17.0;
  vec2 k2 = h22(vec2(column + seed * 57.0, floor(y)));
  if (k2.x > amount) return 0.0;
  float x = abs(p.x - (column + 0.2 + 0.6 * k.y) * cell.x);
  float along = fract(y) * cell.y / (len * (0.6 + 0.8 * k2.y));   // 0 at the head, 1 at the tail
  return ss(width, width * 0.25, x) * ss(0.0, 0.12, along) * ss(1.0, 0.25, along);
}

void main() {
  vec2 P = gl_FragCoord.xy / uScale;
  vec2 uv = P * uCityUV.xy + uCityUV.zw;
  vec3 col = texture(uCity, uv).rgb;
  vec2 v = vec2(P.x, P.y - uViewBottom);
  float rain = streaks(v - vec2(0, uScroll), vec2(13, 260), 760.0, 0.75, 70.0, 0.42, 1.0) * 0.45
             + streaks(v - vec2(0, uScroll), vec2(29, 420), 1150.0, 0.95, 120.0, 0.40, 2.0) * 0.75
             + streaks(v - vec2(0, uScroll), vec2(83, 760), 1700.0, 1.25, 210.0, 0.38, 3.0);
  // the streaks catch the light around them
  col += rain * (texture(uSoft, uv).rgb * 0.42 + vec3(0.035, 0.040, 0.048));
  col += (h12(gl_FragCoord.xy) - 0.5) / 255.0;   // hides banding in the sky
  outColor = vec4(col, 1.0);
}`;

const SHADOW_FRAGMENT = `${HEADER}${COMMON_GLSL}
uniform vec2 uScale;
uniform vec4 uPane;
uniform float uRadius;
uniform float uOpacity;
out vec4 outColor;
void main() {
  vec2 p = gl_FragCoord.xy / uScale - uPane.xy - uPane.zw * 0.5;
  float wide = max(sdRB(p + vec2(0.0, 16.0), uPane.zw * 0.5 - 6.0, uRadius) + 8.0, 0.0) / 30.0;
  float tight = max(sdRB(p + vec2(0.0, 2.0), uPane.zw * 0.5, uRadius), 0.0) / 5.0;
  outColor = vec4(0.0, 0.0, 0.0, (0.40 * exp(-wide * wide) + 0.20 * exp(-tight)) * uOpacity);
}`;

const GLASS_FRAGMENT = HEADER + COMMON_GLSL + WIPER_GLSL + GLASS_GLSL;
const MASK_FRAGMENT = HEADER + COMMON_GLSL + WIPER_GLSL + MASK_GLSL;

/** How far the shadow reaches past a pane. */
const SHADOW_REACH = 76;
/** The blurred city has one texel per this many CSS pixels. */
const SOFT_STEP = 4;
/** An out-of-focus light behind fogged glass, CSS pixels. */
const COIN_RADIUS = 15;
const CITY_LEVELS = 6;
/** Bounds the rain's clock, so its positions keep sub-pixel precision. Rain can jump there unseen. */
const RAIN_PERIOD = 900;
const DRIP_PERIOD = 256;
/** For a pane that changes its text: the old wipes are gone before they say anything about the new words. */
const FAST_REBEAD_SECONDS = 0.2;

// Only the canvas changes resolution under load. Keep the city cache across quality changes.
const QUALITY = [1.5, 1.25, 1, 0.8];
// Estimate the display interval from the fastest consistent frames in each window.
const MAX_INTERVAL = 1 / 60;
/** A sample ends after this many frames or seconds, so slow machines do not wait long for relief. */
const SAMPLE_FRAMES = 50;
const SAMPLE_SECONDS = 0.8;
/** Slower than this at the lowest resolution, three samples in a row, and the CSS city takes over. */
const HOPELESS_SECONDS = 0.05;

const clamp = (x, lo, hi) => Math.min(hi, Math.max(lo, x));

function buildProgram(gl, vertex, fragment) {
  const program = gl.createProgram();
  for (const [type, source] of [[gl.VERTEX_SHADER, vertex], [gl.FRAGMENT_SHADER, fragment]]) {
    const shader = gl.createShader(type);
    gl.shaderSource(shader, source);
    gl.compileShader(shader);
    gl.attachShader(program, shader);
    gl.deleteShader(shader);
  }
  gl.linkProgram(program);
  return program;
}

function uniforms(gl, program) {
  if (!gl.getProgramParameter(program, gl.LINK_STATUS) && !gl.isContextLost()) {
    const logs = gl.getAttachedShaders(program).map((shader) => gl.getShaderInfoLog(shader));
    throw new Error([gl.getProgramInfoLog(program), ...logs].filter(Boolean).join('\n'));
  }
  const at = {};
  const count = gl.getProgramParameter(program, gl.ACTIVE_UNIFORMS) ?? 0;
  for (let i = 0; i < count; i++) {
    const { name } = gl.getActiveUniform(program, i);
    at[name] = gl.getUniformLocation(program, name);
  }
  return { program, at };
}

function makeTarget(gl, format, width, height, levels) {
  const texture = gl.createTexture();
  gl.bindTexture(gl.TEXTURE_2D, texture);
  gl.texStorage2D(gl.TEXTURE_2D, levels, format, width, height);
  gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_MIN_FILTER, levels > 1 ? gl.LINEAR_MIPMAP_LINEAR : gl.LINEAR);
  gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_MAG_FILTER, gl.LINEAR);
  gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_WRAP_S, gl.CLAMP_TO_EDGE);
  gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_WRAP_T, gl.CLAMP_TO_EDGE);
  const framebuffer = gl.createFramebuffer();
  gl.bindFramebuffer(gl.FRAMEBUFFER, framebuffer);
  gl.framebufferTexture2D(gl.FRAMEBUFFER, gl.COLOR_ATTACHMENT0, gl.TEXTURE_2D, texture, 0);
  gl.clearColor(0, 0, 0, 1);
  gl.clear(gl.COLOR_BUFFER_BIT);
  return { texture, framebuffer, width, height };
}

function freeTarget(gl, target) {
  if (!target) return;
  gl.deleteTexture(target.texture);
  gl.deleteFramebuffer(target.framebuffer);
}

function isRenderable(gl, format) {
  const target = makeTarget(gl, format, 4, 4, 1);
  const complete = gl.checkFramebufferStatus(gl.FRAMEBUFFER) === gl.FRAMEBUFFER_COMPLETE;
  freeTarget(gl, target);
  return complete;
}

/** Starts every shader compiling. Drivers do this side by side if nobody asks for a result in between. */
function buildPrograms(gl) {
  return {
    city: buildProgram(gl, FULL_VERTEX, CITY_FRAGMENT),
    blur: buildProgram(gl, FULL_VERTEX, BLUR_FRAGMENT),
    outside: buildProgram(gl, FULL_VERTEX, OUTSIDE_FRAGMENT),
    mask: buildProgram(gl, FULL_VERTEX, MASK_FRAGMENT),
    shadow: buildProgram(gl, QUAD_VERTEX, SHADOW_FRAGMENT),
    glass: buildProgram(gl, QUAD_VERTEX, GLASS_FRAGMENT),
  };
}

/** Waits for the shaders without freezing the page, where the browser can tell. */
async function compiled(gl, programs) {
  const parallel = gl.getExtension('KHR_parallel_shader_compile');
  if (!parallel) return;
  const pending = () => Object.values(programs).some((program) => !gl.getProgramParameter(program, parallel.COMPLETION_STATUS_KHR));
  while (!gl.isContextLost() && pending()) await new Promise((resolve) => { setTimeout(resolve, 10); });
}

/** Everything that lives on the GPU and has to be made again after the context is lost. */
function createResources(gl, programs = buildPrograms(gl)) {
  const halfFloat = gl.getExtension('EXT_color_buffer_float') ?? gl.getExtension('EXT_color_buffer_half_float');
  const pick = (wanted) => (halfFloat && isRenderable(gl, wanted) ? wanted : gl.RGBA8);
  gl.bindVertexArray(gl.createVertexArray());
  gl.disable(gl.DEPTH_TEST);
  gl.blendFuncSeparate(gl.SRC_ALPHA, gl.ONE_MINUS_SRC_ALPHA, gl.ZERO, gl.ONE);
  const resources = { maskFormat: pick(gl.RG16F), cityFormat: pick(gl.RGBA16F) };
  for (const [name, program] of Object.entries(programs)) resources[name] = uniforms(gl, program);
  return resources;
}

/**
 * Starts drawing behind the page on the clock's `render` phase.
 * @param {HTMLCanvasElement} canvas
 * @param {{ room?: () => { margin: number, gap: number } }} [options] `room` is what the page's layout leaves free, in CSS
 *   px: its side margin, and the middle of the window (0 with one column). The city hangs its signs there.
 * @returns {Promise<Stage | null>} null without fast WebGL 2, or if a shader does not compile
 */
export async function createStage(canvas, { room = () => ({ margin: 0, gap: 0 }) } = {}) {
  const gl = canvas.getContext('webgl2', {
    alpha: false, antialias: false, depth: false, stencil: false, powerPreference: 'high-performance',
    failIfMajorPerformanceCaveat: true,   // software rendering takes over a second per frame; the CSS city is better
  });
  if (!gl) return null;

  let resources;
  try {
    const programs = buildPrograms(gl);
    await compiled(gl, programs);
    resources = createResources(gl, programs);
  } catch (error) {
    console.error('The rain shaders did not compile.', error);
    return null;
  }

  /** @type {'ready' | 'lost'} */
  let context = 'ready';
  const panes = new Set();

  Object.assign(canvas.style, { position: 'absolute', left: '0', top: '0', pointerEvents: 'none' });
  if (getComputedStyle(canvas).zIndex === 'auto') canvas.style.zIndex = '-1';

  // ---- Size. CSS pixels, except pixelWidth and pixelHeight. ----
  const coarsePointer = matchMedia('(pointer: coarse)');
  const size = { width: 0, view: 0, over: 0, height: 0, pixelWidth: 0, pixelHeight: 0, top: 0 };
  let level = 0;

  const maxTexture = gl.getParameter(gl.MAX_TEXTURE_SIZE);
  let city = null;

  function measure() {
    const width = document.documentElement.clientWidth;
    const inner = window.innerHeight;
    // On phones the URL bar comes and goes while scrolling; keep the tall height, so the city does not jump.
    const urlBar = coarsePointer.matches && width === size.width && inner < size.view && inner > size.view * 0.75;
    const view = urlBar ? size.view : inner;
    const over = Math.round(clamp(view * 0.2, 96, 260));
    const bodyBottom = document.body.getBoundingClientRect().bottom + window.scrollY;
    const height = Math.max(view, Math.min(view + 2 * over, Math.floor(bodyBottom)));
    const quality = QUALITY[level];
    const scale = Math.min(window.devicePixelRatio || 1, quality);
    const pixelWidth = Math.max(1, Math.round(width * scale));
    const pixelHeight = Math.max(1, Math.round(height * scale));

    if (pixelWidth !== size.pixelWidth || pixelHeight !== size.pixelHeight || width !== size.width || height !== size.height) {
      canvas.width = pixelWidth;
      canvas.height = pixelHeight;
      canvas.style.width = `${width}px`;
      canvas.style.height = `${height}px`;
    }
    Object.assign(size, { width, view, over, height, pixelWidth, pixelHeight });

    // The city is as tall as the page. Small changes in the page's length do not repaint it.
    const wanted = Math.max(bodyBottom, view * WORLD_HEIGHT);
    const page = city && city.view === view && city.page >= wanted && city.page < wanted + view * 0.2 ? city.page : Math.ceil(wanted);
    const tall = page + 2 * over;
    // Bound both dimensions and the memory used by the half-float texture and its mipmaps.
    const texels = Math.min(window.devicePixelRatio || 1, 1.15, maxTexture / Math.max(width, tall),
      Math.sqrt(8_000_000 / (width * tall)));
    const key = `${width} ${view} ${page} ${texels}`;
    if (city?.key !== key) {
      dropCity();
      city = makeCity(key, texels, tall, page);
      paintCity();
    }
    return bodyBottom;
  }

  // Cache the full camera path, including the canvas overhang.
  let camera = -1;

  function makeCity(key, texels, tall, page) {
    const width = Math.ceil(size.width * texels);
    const height = Math.ceil(tall * texels);
    const levels = Math.min(CITY_LEVELS, 1 + Math.floor(Math.log2(Math.max(width, height))));
    const softWidth = Math.ceil(size.width / SOFT_STEP);
    const softHeight = Math.ceil(tall / SOFT_STEP);
    return {
      key, texels, width, height, page, view: size.view,
      image: makeTarget(gl, resources.cityFormat, width, height, levels),
      soft: makeTarget(gl, resources.cityFormat, softWidth, softHeight, 1),
      bottom: -size.over / size.view,
    };
  }

  function dropCity() {
    if (!city) return;
    freeTarget(gl, city.image);
    freeTarget(gl, city.soft);
    city = null;
  }

  function paintCity() {
    const shader = resources.city;
    const unit = 1 / (size.view * city.texels);
    gl.disable(gl.BLEND);
    gl.useProgram(shader.program);
    gl.bindFramebuffer(gl.FRAMEBUFFER, city.image.framebuffer);
    gl.viewport(0, 0, city.width, city.height);
    gl.uniform3f(shader.at.uView, -0.5 * city.width * unit, city.bottom, unit);
    const { margin, gap } = room();
    gl.uniform3f(shader.at.uRoom, size.width / 2 / size.view, margin / size.view, gap / size.view);
    gl.uniform1f(shader.at.uTime, 40);
    gl.uniform1f(shader.at.uExtra, city.page / size.view - WORLD_HEIGHT);
    gl.drawArrays(gl.TRIANGLES, 0, 3);

    gl.activeTexture(gl.TEXTURE0);
    gl.bindTexture(gl.TEXTURE_2D, city.image.texture);
    gl.generateMipmap(gl.TEXTURE_2D);

    const { program, at } = resources.blur;
    const { soft } = city;
    gl.useProgram(program);
    gl.bindFramebuffer(gl.FRAMEBUFFER, soft.framebuffer);
    gl.viewport(0, 0, soft.width, soft.height);
    gl.uniform1i(at.uSource, 0);
    gl.uniform2f(at.uSize, soft.width, soft.height);
    gl.uniform2f(at.uRadius, COIN_RADIUS * city.texels / city.width, COIN_RADIUS * city.texels / city.height);
    gl.uniform1f(at.uLod, 1);
    gl.drawArrays(gl.TRIANGLES, 0, 3);
  }

  // ---- Masks ----
  function resizeMask(pane, width, height) {
    const old = pane.masks;
    const masks = [0, 1].map(() => makeTarget(gl, resources.maskFormat, width, height, 1));
    if (old) {   // keep what was wiped, measured from the top-left corner like the text
      const w = Math.min(width, old[0].width);
      const h = Math.min(height, old[0].height);
      gl.bindFramebuffer(gl.READ_FRAMEBUFFER, old[0].framebuffer);
      gl.bindFramebuffer(gl.DRAW_FRAMEBUFFER, masks[0].framebuffer);
      gl.blitFramebuffer(0, old[0].height - h, w, old[0].height, 0, height - h, w, height, gl.COLOR_BUFFER_BIT, gl.NEAREST);
      for (const target of old) freeTarget(gl, target);
    }
    pane.masks = masks;
  }

  function updateMask(pane, frame, wetness, motion, dt) {
    const width = Math.max(1, Math.ceil(pane.rect.width - 0.05));
    const height = Math.max(1, Math.ceil(pane.rect.height - 0.05));
    if (pane.masks?.[0].width !== width || pane.masks[0].height !== height) resizeMask(pane, width, height);

    const reading = frame.reading;
    const line = reading?.line ?? null;
    const shift = Math.round(reading?.shiftY ?? 0);
    // On another line, or back to the left, the blade crossed nothing.
    let previousX = reading?.wiperX ?? 0;
    if (line && pane.lastWiper && Math.abs(line.y - (pane.lastWiper.y - shift)) < 1.5) {
      previousX = Math.min(pane.lastWiper.x, previousX);
    }
    pane.lastWiper = line ? { y: line.y, x: reading.wiperX } : null;

    pane.idle += dt;
    const seconds = frame.rebead === 'fast' ? FAST_REBEAD_SECONDS : GLASS_DEFAULTS.rebeadSeconds;
    let step = 0, beadOver = pane.idle / seconds;
    if (resources.maskFormat === gl.RGBA8) {
      // 8 bits cannot hold one frame's decay, so save it up into whole steps.
      step = 1 / 255;
      beadOver = Math.floor(beadOver / step) * step;
      pane.idle -= beadOver * seconds;
    } else {
      pane.idle = 0;
    }

    const { program, at } = resources.mask;
    const [from, to] = pane.masks;
    gl.useProgram(program);
    gl.bindFramebuffer(gl.FRAMEBUFFER, to.framebuffer);
    gl.viewport(0, 0, width, height);
    gl.activeTexture(gl.TEXTURE0);
    gl.bindTexture(gl.TEXTURE_2D, from.texture);
    gl.uniform1i(at.uPrev, 0);
    gl.uniform2f(at.uSize, width, height);
    gl.uniform1f(at.uDt, dt);
    gl.uniform1f(at.uBeadOver, beadOver);
    gl.uniform1f(at.uDry, beadOver * GLASS_DEFAULTS.rebeadSeconds);
    gl.uniform1f(at.uStep, step);
    gl.uniform1f(at.uShiftY, shift);
    gl.uniform1f(at.uDripClock, clock % DRIP_PERIOD);
    gl.uniform1f(at.uWetness, wetness);
    gl.uniform1i(at.uWater, motion === 'still' ? 0 : line && reading.wiper !== 'hidden' ? 2 : 1);
    gl.uniform1i(at.uWiperMode, line ? 1 : 0);
    if (line) {
      gl.uniform4f(at.uLine, line.x, height - line.y - line.h, line.w, line.h);
      gl.uniform1f(at.uWiperX, reading.wiperX);
      gl.uniform1f(at.uWiperPrevX, previousX);
    }
    gl.uniform1i(at.uBrushMode, frame.brush ? 1 : 0);
    if (frame.brush) {
      const { from: a, to: b } = frame.brush;
      gl.uniform4f(at.uBrush, a[0], height - a[1], b[0], height - b[1]);
    }
    gl.drawArrays(gl.TRIANGLES, 0, 3);
    pane.masks = [to, from];
  }

  // ---- Panes ----
  /** The canvas's bottom edge, in CSS pixels down from the top of the viewport. */
  const canvasBottom = () => size.top + size.height - window.scrollY;
  /** The bottom of the viewport in canvas space. */
  const viewBottom = () => canvasBottom() - size.view;

  function setCityUniforms(at) {
    const tall = city.height / city.texels;
    const wide = city.width / city.texels;
    const world = camera - viewBottom() / size.view;   // at the canvas's bottom edge
    gl.uniform4f(at.uCityUV, 1 / wide, 1 / tall, (wide - size.width) / 2 / wide,
      (world - city.bottom) * size.view / tall);
    gl.uniform2f(at.uScale, size.pixelWidth / size.width, size.pixelHeight / size.height);
    gl.uniform1i(at.uCity, 0);
    gl.uniform1i(at.uSoft, 1);
  }

  function drawPane(pane, { frame, rect, opacity, wetness }, motion, smoked) {
    const box = [rect.left, canvasBottom() - rect.bottom, rect.width, rect.height];
    const place = (at, grow) => {
      gl.uniform4f(at.uQuad, box[0] - grow, box[1] - grow, box[2] + 2 * grow, box[3] + 2 * grow);
      gl.uniform2f(at.uCanvas, size.width, size.height);
      gl.uniform4f(at.uPane, ...box);
      gl.uniform1f(at.uRadius, Math.min(pane.radius, rect.width / 2, rect.height / 2));
      gl.uniform1f(at.uOpacity, opacity);
    };
    gl.useProgram(resources.shadow.program);
    gl.uniform2f(resources.shadow.at.uScale, size.pixelWidth / size.width, size.pixelHeight / size.height);
    place(resources.shadow.at, SHADOW_REACH);
    gl.drawArrays(gl.TRIANGLE_STRIP, 0, 4);

    const { program, at } = resources.glass;
    gl.useProgram(program);
    setCityUniforms(at);
    place(at, 0);
    gl.uniform1i(at.uMask, 2);
    gl.activeTexture(gl.TEXTURE2);
    gl.bindTexture(gl.TEXTURE_2D, pane.masks?.[0].texture ?? null);
    gl.uniform2f(at.uMaskSize, pane.masks?.[0].width ?? 0, pane.masks?.[0].height ?? 0);
    gl.uniform1f(at.uSeed, pane.seed);
    gl.uniform1f(at.uTime, clock);
    gl.uniform1f(at.uCityTexels, city.texels);
    gl.uniform1f(at.uFog, frame.fog ?? 0);
    gl.uniform1f(at.uWetness, wetness);
    gl.uniform1i(at.uSmoked, smoked === 'smoked' ? 1 : 0);
    gl.uniform1i(at.uMotion, motion === 'animated' ? 1 : 0);

    const flip = (r) => [r.x, rect.height - r.y - r.h, r.w, r.h];
    const { textBand, reading, glow } = frame;
    gl.uniform4f(at.uTextBand, ...(textBand ? flip(textBand) : [0, 0, 0, 0]));
    const word = reading?.word;
    gl.uniform1i(at.uWordMode, word && glow ? 1 : 0);
    if (word && glow) {
      gl.uniform4f(at.uWord, ...flip(word));
      gl.uniform3f(at.uGlow, ...glow);
    }
    const line = reading?.line;
    const blade = line && reading.wiper !== 'hidden' && motion === 'animated';
    gl.uniform1i(at.uBladeMode, blade ? 1 : 0);
    if (blade) {
      gl.uniform4f(at.uLine, ...flip(line));
      gl.uniform1f(at.uWiperX, reading.wiperX);
    }

    const g = GLASS_DEFAULTS;
    gl.uniform1f(at.uRain, g.rain);
    gl.uniform1f(at.uDropSize, g.dropSize);
    gl.uniform1f(at.uFrost, g.frost);
    gl.uniform1f(at.uTint, g.tint);
    gl.uniform1f(at.uBeadDarkness, g.beadDarkness);
    gl.uniform1f(at.uRunningDrops, g.runningDrops);
    gl.uniform1f(at.uGrain, g.grain);
    gl.uniform1f(at.uEdgeSheen, g.edgeSheen);
    gl.uniform1f(at.uGlowStrength, g.glowStrength);
    gl.uniform3f(at.uHaze, ...g.haze);
    gl.drawArrays(gl.TRIANGLE_STRIP, 0, 4);
  }

  // ---- Resolution follows the frame rate ----
  let samples = [];
  let sampled = 0;            // seconds in `samples`
  let settle = 1;             // seconds to ignore after a start or a change
  let startMedian = 0;        // before the first step down
  let smooth = 0;             // seconds of good frames since the last change
  let retryAfter = 15;        // how many of those it takes to try a sharper step again
  let hopeless = 0;           // samples in a row that were far too slow at the lowest step
  let lastFrame = 0;
  /** @type {'adapting' | 'fixed'} */
  let tuning = 'adapting';

  function startOver() {
    samples = [];
    sampled = 0;
    settle = 1;
    lastFrame = 0;
  }

  // Times frames itself: the clock's dt is capped, so on slow machines every step would look equally slow.
  function watchFrameRate(now) {
    const frame = lastFrame ? now - lastFrame : 0;
    lastFrame = now;
    if (tuning === 'fixed' || !frame) return;
    if (settle > 0) { settle -= frame; return; }
    samples.push(frame);
    sampled += frame;
    if (samples.length < SAMPLE_FRAMES && (sampled < SAMPLE_SECONDS || samples.length < 3)) return;
    const at = (share) => samples[Math.floor(samples.length * share)];
    samples.sort((a, b) => a - b);
    const median = at(0.5);
    const slow = at(0.9) > Math.min(MAX_INTERVAL, at(0.1)) * 1.45;
    const seconds = sampled;
    samples = [];
    sampled = 0;
    if (!slow) {
      hopeless = 0;
      smooth += seconds;
      if (level > 0 && smooth > retryAfter) {
        level--;
        smooth = 0;
        settle = 0.4;
        retryAfter *= 4;   // a page that keeps failing at this step stops flipping between the two
      }
      return;
    }
    smooth = 0;
    startMedian ||= median;
    if (level < QUALITY.length - 1) {
      level = Math.min(QUALITY.length - 1, level + (median > 0.06 ? 3 : median > 0.03 ? 2 : 1));
      settle = 0.4;
    } else if (median > HOPELESS_SECONDS) {
      // Losing the context on purpose is what sends the page to its CSS version. Nothing asks for it back.
      if (++hopeless === 3) gl.getExtension('WEBGL_lose_context')?.loseContext();
    } else {
      // If less work never helped, something else sets the pace (a 30 Hz power saving mode), so stay sharp.
      if (median > startMedian * 0.85) level = 1;
      tuning = 'fixed';
    }
  }

  // ---- Frame ----
  let lastScroll = -1;
  let clock = 40;   // some way into the rain, so the first frame already has running drops

  function render(dt, now) {
    if (context === 'lost') return;
    watchFrameRate(now);
    const { motion, transparency } = preferences;
    if (motion === 'animated') clock += dt;

    const bodyBottom = measure();
    const scroll = window.scrollY;
    // The canvas stays inside the body, so it never makes the page longer.
    const dpr = window.devicePixelRatio || 1;
    // The browser scrolls on while this frame is drawn, so more of the overhang goes on the side it is heading for.
    const step = lastScroll < 0 ? 0 : scroll - lastScroll;
    lastScroll = scroll;
    const lead = clamp(step * 1.5, -size.over, size.over);
    size.top = Math.round(clamp(scroll - size.over + lead, 0, Math.max(0, bodyBottom - size.height)) * dpr) / dpr;
    canvas.style.transform = `translate3d(0, ${size.top}px, 0)`;

    // The city is part of the page: it scrolls exactly as far as the text does.
    camera = (city.page - scroll - size.view) / size.view;
    gl.disable(gl.BLEND);

    // Read the DOM and the panes' state, then update the masks before the canvas is bound.
    const top = size.top - scroll, bottom = top + size.height;
    const visible = [];
    for (const pane of panes) {
      const rect = pane.element.getBoundingClientRect();
      pane.rect = rect;
      if (rect.width < 1 || rect.height < 1 || rect.bottom < top || rect.top > bottom || rect.right < 0 || rect.left > size.width) {
        pane.idle += dt;
        pane.lastWiper = null;
        continue;
      }
      const style = getComputedStyle(pane.element);
      const opacity = style.visibility === 'visible' ? Number(style.opacity) : 0;
      const frame = pane.frame(dt, now);
      const wetness = clamp(GLASS_DEFAULTS.rain * 1.2 + (frame.fog ?? 0) * 0.6, 0, 1);
      if (pane.mask === 'wipe') updateMask(pane, frame, wetness, motion, dt);
      if (opacity > 0.003) visible.push([pane, { frame, rect, opacity, wetness }]);
    }

    gl.bindFramebuffer(gl.FRAMEBUFFER, null);
    gl.viewport(0, 0, size.pixelWidth, size.pixelHeight);
    gl.activeTexture(gl.TEXTURE0);
    gl.bindTexture(gl.TEXTURE_2D, city.image.texture);
    gl.activeTexture(gl.TEXTURE1);
    gl.bindTexture(gl.TEXTURE_2D, city.soft.texture);

    const { program, at } = resources.outside;
    gl.useProgram(program);
    setCityUniforms(at);
    gl.uniform1f(at.uViewBottom, viewBottom());
    gl.uniform1f(at.uScroll, scroll);
    gl.uniform1f(at.uRainTime, clock % RAIN_PERIOD);
    gl.drawArrays(gl.TRIANGLES, 0, 3);

    gl.enable(gl.BLEND);
    for (const [pane, state] of visible) drawPane(pane, state, motion, transparency);
  }

  canvas.addEventListener('webglcontextlost', (event) => {
    event.preventDefault();   // asks the browser to restore it
    context = 'lost';
    city = null;
    for (const pane of panes) pane.masks = null;
  });
  canvas.addEventListener('webglcontextrestored', () => {
    try {
      resources = createResources(gl);
      context = 'ready';
      startOver();
    } catch (error) {
      console.error('The rain could not be restored.', error);
    }
  });
  window.addEventListener('resize', startOver);
  document.addEventListener('visibilitychange', startOver);   // no frames while hidden is not a slow frame

  onFrame('render', render);

  return {
    addPane(element, { radius = 22, mask = 'none', seed = 0, frame }) {
      const pane = { element, radius, mask, seed, frame, rect: null, masks: null, idle: 0, lastWiper: null };
      panes.add(pane);
      return {
        remove() {
          if (!panes.delete(pane) || context === 'lost') return;
          for (const target of pane.masks ?? []) freeTarget(gl, target);
        },
      };
    },
  };
}
