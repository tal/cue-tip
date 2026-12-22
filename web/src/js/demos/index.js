import { onFrame } from '../clock.js';
import { preferences } from '../preferences.js';
import { createReader } from '../reader.js';
import { attachWipe } from '../wipe.js';
import { mountCapture } from './capture.js';
import { mountMedia } from './media.js';
import { mountSpeakable } from './speakable.js';
import { mountTurn } from './turn.js';

/**
 * Every demo gets its [data-demo] element and this kit, so the demo modules import nothing from each other.
 * @typedef {typeof kit & { stage: object | null }} DemoKit
 */

/** Light behind the current word: the app's amber, more saturated. Same as the hero's. */
const AMBER_GLOW = [1, 0.69, 0.27];

// Like GlassFog in GlassUniforms.swift, with the hero's thicker fog: thick while idle, thin while reading, clear on an open card.
const CONDENSATION = 0.62;
const IDLE_FOG_FACTOR = 1.2;
const OPEN_FOG_FACTOR = 0.25;
const REFOG_SECONDS = 0.25;

/** ListenTime.swift's estimate is close to this at normal speed. */
const SECONDS_PER_WORD = 0.38;

/**
 * Builds an element. `on` holds event listeners; every other prop is an attribute.
 * @param {string} tag
 * @param {Record<string, any>} [props]
 * @param {...(Node | string)} children
 */
function h(tag, props = {}, ...children) {
  const element = document.createElement(tag);
  for (const [name, value] of Object.entries(props)) {
    if (name === 'on') for (const [event, handler] of Object.entries(value)) element.addEventListener(event, handler);
    else element.setAttribute(name, value);
  }
  element.append(...children);
  return element;
}

/** Parses trusted markup written in the demo modules (SVG icons and the like). */
function markup(html) {
  const template = document.createElement('template');
  template.innerHTML = html;
  return template.content;
}

/**
 * Runs a demo's script. Its clock only ticks while the demo is on screen, so nobody scrolls down to a finished show.
 *
 * `play` replaces the running script: whatever the old one was waiting for never arrives, so it just stops there.
 * @param {HTMLElement} box
 * @param {() => void} onFirstView  Called once, when enough of the demo is on screen.
 */
function createScene(box, onFirstView) {
  /** @type {'offscreen' | 'onscreen'} */
  let view = 'offscreen';
  /** @type {'unseen' | 'seen'} */
  let history = 'unseen';
  /** @type {Set<{ left: number, resolve: () => void }>} */
  const waits = new Set();
  /** @type {Set<(dt: number, now: number) => void>} */
  const handlers = new Set();
  let current = 0;

  new IntersectionObserver((entries) => {
    const entry = entries[entries.length - 1];
    view = entry.isIntersecting ? 'onscreen' : 'offscreen';
    const enough = Math.min(entry.boundingClientRect.height, entry.rootBounds?.height ?? innerHeight) * 0.4;
    if (history === 'unseen' && entry.intersectionRect.height >= enough) {
      history = 'seen';
      onFirstView();
    }
  }, { threshold: [0, 0.1, 0.2, 0.3, 0.4, 0.5, 0.6] }).observe(box);

  onFrame('update', (dt, now) => {
    if (view === 'offscreen') return;
    for (const wait of waits) {
      wait.left -= dt;
      if (wait.left > 0) continue;
      waits.delete(wait);
      wait.resolve();
    }
    for (const handler of handlers) handler(dt, now);
  });

  return {
    /** @param {(wait: (seconds: number) => Promise<void>, until: <T>(promise: Promise<T>) => Promise<T>) => Promise<void>} script */
    play(script) {
      const id = ++current;
      waits.clear();
      const wait = (seconds) => new Promise((resolve) => {
        if (id === current) waits.add({ left: seconds, resolve });
      });
      const until = (promise) => new Promise((resolve) => {
        promise.then((value) => { if (id === current) resolve(value); });
      });
      script(wait, until);
    },
    stop() {
      current++;
      waits.clear();
    },
    /** Runs every frame while the demo is on screen. */
    onFrame(handler) { handlers.add(handler); },
  };
}

/** CSS cubic-bezier(x1, y1, x2, y2) as a function. */
function bezier(x1, y1, x2, y2) {
  const at = (a, b, t) => ((1 - 3 * b + 3 * a) * t + (3 * b - 6 * a)) * t * t + 3 * a * t;
  return (x) => {
    let low = 0;
    let high = 1;
    for (let i = 0; i < 18; i++) {
      const mid = (low + high) / 2;
      if (at(x1, x2, mid) < x) low = mid; else high = mid;
    }
    return at(y1, y2, (low + high) / 2);
  };
}

/**
 * A number that glides to its target. Glass is drawn by a script, so what it is stuck to must move from a script too:
 * a CSS transition can run a frame ahead of the canvas.
 */
function createGlide(value) {
  let from = value;
  let target = value;
  let elapsed = 1;
  let duration = 0;
  let ease = (t) => t;
  return {
    get value() { return value; },
    get target() { return target; },
    jump(next) { value = from = target = next; duration = 0; },
    /** Jumps instead under Reduce Motion. */
    to(next, seconds, curve) {
      if (next === target) return;
      if (preferences.motion === 'still') { this.jump(next); return; }
      from = value;
      target = next;
      elapsed = 0;
      duration = seconds;
      ease = curve;
    },
    step(dt) {
      if (value === target) return;
      elapsed += dt;
      value = elapsed >= duration ? target : from + (target - from) * ease(elapsed / duration);
    },
  };
}

/** Eases fog the way the app does. Call `step` once per frame. */
function createFog() {
  let level = CONDENSATION * IDLE_FOG_FACTOR;
  return {
    /**
     * @param {number} dt
     * @param {'playing' | 'idle'} phase
     * @param {'open' | 'closed'} card  An open card clears up, so its text is easy to read.
     */
    step(dt, phase, card) {
      const target = CONDENSATION * (phase === 'idle' ? IDLE_FOG_FACTOR : 1) * (card === 'open' ? OPEN_FOG_FACTOR : 1);
      const rate = phase === 'idle' && target > level ? 6 : 2.5;
      level += (target - level) * Math.min(1, dt * rate);
      return level;
    },
  };
}

/**
 * A small voices-in-my-head pane.
 * @param {{ stage: object | null, seed: number, label: string, idle: string, text: string }} options
 *   `idle` is what the fogged pane says before anything plays; `text` is what it will probably read first.
 */
function createPane({ stage, seed, label, idle, text }) {
  const name = h('span', { class: 'pane-name' }, 'cue-tip');
  const status = h('span', { class: 'pane-status' });
  const readerElement = h('div', { class: 'reader' }, h('div', { class: 'reader-text' }));
  const element = h('div', { class: 'glass demo-pane', role: 'group', 'aria-label': label },
    readerElement,
    h('p', { class: 'pane-idle' }, idle),
    h('div', { class: 'pane-bar', 'aria-hidden': 'true' }, name, status));

  /** @type {'idle' | 'playing' | 'paused' | 'finished'} */
  let state;
  let finish = () => {};

  const setState = (next) => {
    state = next;
    element.dataset.state = next;
    status.textContent = { idle: 'Nothing playing', playing: 'Playing', paused: 'Paused', finished: 'Nothing playing' }[next];
  };
  setState('idle');

  // The reader and the wipe measure the pane, so they are set up once it is in the document.
  let reader;
  let wipe;
  const fog = createFog();
  let light = 0;
  let refog = 0;   // seconds left of fogging over the last text's wipes

  return {
    element,
    get state() { return state; },
    /** Call once, after `element` is in the document. */
    mount() {
      reader = createReader(readerElement, { text, loop: 'once', onFinish: () => { setState('finished'); finish(); } });
      wipe = attachWipe(element);
      stage?.addPane(element, {
        radius: 22,
        mask: 'wipe',
        seed,
        frame: (dt) => {
          refog = Math.max(0, refog - dt);
          light += ((state === 'playing' ? 1 : 0) - light) * Math.min(1, dt * 6);
          return {
            fog: fog.step(dt, state === 'playing' ? 'playing' : 'idle', 'closed'),
            textBand: state === 'idle' ? null : reader.textBand(),
            rebead: refog > 0 ? 'fast' : 'slow',
            brush: wipe.takeBrush(),
            glow: AMBER_GLOW.map((channel) => channel * light),
            reading: state === 'idle' ? null : reader.reading(),
          };
        },
      });
    },
    /**
     * Reads `next` from the top. Resolves when it is done, or never if something else is read first.
     * @returns {Promise<void>}
     */
    read(next, title = 'cue-tip') {
      refog = REFOG_SECONDS;
      name.textContent = title;
      reader.setText(next);
      reader.restart();
      reader.play();
      setState('playing');
      return new Promise((resolve) => { finish = resolve; });
    },
    pause() {
      if (state !== 'playing') return;
      reader.pause();
      setState('paused');
    },
    resume() {
      if (state !== 'paused') return;
      reader.play();
      setState('playing');
    },
    /** Back to the fogged pane with nothing on it. */
    clear() {
      reader.pause();
      finish = () => {};
      name.textContent = 'cue-tip';
      setState('idle');
    },
  };
}

function listenSeconds(text) {
  return Math.max(1, Math.round(text.split(/\s+/).length * SECONDS_PER_WORD));
}

const kit = { h, markup, createScene, createGlide, bezier, createFog, createPane, listenSeconds, preferences, AMBER_GLOW };

const demos = { turn: mountTurn, speakable: mountSpeakable, capture: mountCapture, media: mountMedia };

/** @param {{ stage: object | null }} options `stage` is null without WebGL 2. */
export function mountDemos({ stage }) {
  for (const element of document.querySelectorAll('[data-demo]')) {
    demos[element.dataset.demo]?.(element, { ...kit, stage });
  }
}
