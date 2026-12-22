import { onFrame } from './clock.js';
import { preferences } from './preferences.js';

/** @typedef {'playing' | 'paused' | 'finished'} ReaderState */
/** @typedef {'loop' | 'once'} ReaderLoop */
/** @typedef {'upcoming' | 'current' | 'spoken'} WordState */
/** @typedef {'moving' | 'resting' | 'hidden'} WiperState */
/**
 * What playback is doing: speaking a word, holding after the last one, or scrolling back up to start again.
 * @typedef {'speaking' | 'holding' | 'rewinding'} ReaderPhase
 */
/** @typedef {{ x: number, y: number, w: number, h: number }} Rect  CSS px, y down */
/** @typedef {{ word: Rect | null, line: Rect | null, wiperX: number, wiper: WiperState, shiftY: number }} Reading */

/** How far the blade runs ahead of the spoken point, px. */
const WIPER_LEAD = 5;
/** The sweep across a word is done at this share of the word's time. */
const WIPER_SHARE = 0.85;
/** The blade starts and ends each line this far outside the pane, so all of it is off the glass. */
const WIPER_OVERSHOOT = 16;
const SCROLL_RATE = 5;
const END_HOLD_SECONDS = 2.2;

const easeOut = (x) => 1 - (1 - x) ** 2;

/** A believable time to say one word, with a breath at punctuation. */
function wordSeconds(word) {
  let seconds = 0.16 + 0.052 * word.replace(/[^\p{L}\p{N}_']/gu, '').length;
  if (/[,;:]["'”’)\]]*$/.test(word)) seconds += 0.16;
  if (/[.!?…]["'”’)\]]*$/.test(word)) seconds += 0.38;
  return seconds;
}

/** Top-left of `element` inside `pane`, from layout only, so transforms on either do not matter. */
function offsetWithin(element, pane) {
  let x = 0;
  let y = 0;
  for (let node = element; node && node !== pane; node = node.offsetParent) {
    x += node.offsetLeft;
    y += node.offsetTop;
    const parent = node.offsetParent;
    if (parent) { x += parent.clientLeft; y += parent.clientTop; }
  }
  return { x, y };
}

/**
 * Reads a text silently: highlights it word by word at speaking pace and keeps the current line on the second row.
 * Rectangles are relative to the nearest `.glass` ancestor (or the element itself). Starts paused at the first word.
 *
 * @param {HTMLElement} element Holds `.reader-text`, which the reader fills.
 * @param {{ text: string, loop?: ReaderLoop, onFinish?: () => void }} options `onFinish` is only called with 'once'.
 */
export function createReader(element, { text, loop = 'loop', onFinish }) {
  const flow = element.querySelector('.reader-text');
  const pane = element.closest('.glass') ?? element;

  const spoken = document.createElement('p');
  spoken.className = 'sr-only';
  element.before(spoken);
  flow.setAttribute('aria-hidden', 'true');

  /** @type {{ node: HTMLElement, seconds: number, x: number, y: number, w: number, h: number, line: number }[]} */
  let words = [];
  /** @type {{ first: number, last: number, x: number, y: number, w: number, h: number }[]} */
  let lines = [];

  /** @type {ReaderState} */
  let state = 'paused';
  /** @type {ReaderPhase} */
  let phase = 'speaking';
  /** @type {'fresh' | 'stale'} */
  let layout = 'stale';
  /** @type {'onscreen' | 'offscreen'} */
  let visibility = 'offscreen';

  let speed = 1;
  let index = 0;
  let elapsed = 0;
  let scroll = 0;
  let shownScroll = 0;
  let reportedScroll = 0;
  let lineStep = 0;
  /** @type {'scrolls' | 'fits'} */
  let fit = 'scrolls';
  let box = { x: 0, y: 0, w: 0, h: 0 };
  let flowOrigin = { x: 0, y: 0 };
  let paneWidth = 0;
  /** The line wiped on the last frame. When the voice moves on, it is finished to its end for one frame. */
  let wipedLine = -1;

  function fill(next) {
    spoken.textContent = next;
    flow.textContent = '';
    words = [];
    for (const piece of next.split(/(\s+)/)) {
      if (!piece) continue;
      if (/^\s/.test(piece)) { flow.append(piece); continue; }
      const node = document.createElement('span');
      node.className = 'word';
      node.dataset.state = 'upcoming';
      node.textContent = piece;
      flow.append(node);
      words.push({ node, seconds: wordSeconds(piece), x: 0, y: 0, w: 0, h: 0, line: 0 });
    }
    lines = [];
    layout = 'stale';
  }

  function measure() {
    layout = 'fresh';
    lines = [];
    const origin = offsetWithin(element, pane);
    box = { ...origin, w: element.offsetWidth, h: element.offsetHeight };
    flowOrigin = offsetWithin(flow, pane);
    paneWidth = pane.offsetWidth;
    const { paddingTop, paddingBottom } = getComputedStyle(element);
    const room = element.clientHeight - parseFloat(paddingTop) - parseFloat(paddingBottom);
    fit = flow.offsetHeight > room + 1 ? 'scrolls' : 'fits';
    lineStep = parseFloat(getComputedStyle(flow).lineHeight) || 0;
    words.forEach((word, i) => {
      const { node } = word;
      word.x = node.offsetLeft;
      word.y = node.offsetTop;
      word.w = node.offsetWidth;
      word.h = node.offsetHeight;
      let line = lines.at(-1);
      if (!line || Math.abs(word.y - line.y) > 4) {
        line = { first: i, last: i, x: word.x, y: word.y, w: 0, h: word.h };
        lines.push(line);
      }
      line.last = i;
      line.w = word.x + word.w - line.x;
      line.h = Math.max(line.h, word.h);
      word.line = lines.length - 1;
    });
    wipedLine = -1;
    lineStep ||= lines[0]?.h ?? 0;
    scroll = scrollTarget();
    showScroll();
  }

  function scrollTarget() {
    if (fit === 'fits' || phase === 'rewinding') return 0;
    return Math.max(0, ((words[index]?.line ?? 0) - 1) * lineStep);
  }

  function showScroll() {
    const next = Math.round(scroll);
    if (next === shownScroll) return;
    shownScroll = next;
    flow.style.transform = `translateY(${-next}px)`;
  }

  /** @returns {WordState} */
  function wordState(i) {
    if (state === 'finished' || i < index) return 'spoken';
    return i === index && phase !== 'rewinding' ? 'current' : 'upcoming';
  }

  function paint(from = 0, to = words.length - 1) {
    for (let i = Math.max(0, from); i <= Math.min(words.length - 1, to); i++) {
      const next = wordState(i);
      if (words[i].node.dataset.state !== next) words[i].node.dataset.state = next;
    }
  }

  function goToStart() {
    index = 0;
    elapsed = 0;
    phase = 'speaking';
  }

  function advance(dt) {
    elapsed += phase === 'speaking' ? dt * speed : dt;
    if (phase === 'rewinding') {
      // Wait for the first lines to be back in view before speaking them.
      if (scroll > 1) return;
      scroll = 0;
      goToStart();
      paint(0, 0);
      return;
    }
    if (phase === 'holding') {
      if (elapsed < END_HOLD_SECONDS) return;
      goToStart();
      phase = 'rewinding';
      paint();
      return;
    }
    while (elapsed >= words[index].seconds) {
      if (index < words.length - 1) {
        elapsed -= words[index].seconds;
        index += 1;
        paint(index - 1, index);
        continue;
      }
      if (loop === 'loop') {
        phase = 'holding';
        elapsed = 0;
      } else {
        state = 'finished';
        paint();
        onFinish?.();
      }
      return;
    }
  }

  function update(dt) {
    if (visibility === 'offscreen' || !words.length) return;
    if (layout === 'stale') measure();
    if (state === 'playing') advance(dt);
    const share = preferences.motion === 'still' ? 1 : Math.min(1, dt * SCROLL_RATE);
    scroll += (scrollTarget() - scroll) * share;
    showScroll();
  }

  /** Pane-space rectangle of a word or line at the current scroll. */
  function placed({ x, y, w, h }) {
    return { x: flowOrigin.x + x, y: flowOrigin.y + y - shownScroll, w, h };
  }

  function inView(rect) {
    return rect.y >= box.y - 1 && rect.y + rect.h <= box.y + box.h + 1;
  }

  function sweepProgress() {
    if (preferences.motion === 'still' || phase === 'holding') return 1;
    return easeOut(Math.min(1, elapsed / (words[index].seconds * WIPER_SHARE)));
  }

  /** @returns {Reading | null} */
  function reading() {
    if (!lines.length || state === 'finished') { wipedLine = -1; return null; }
    const shiftY = shownScroll - reportedScroll;
    reportedScroll = shownScroll;

    /** @type {Reading} */
    const nothing = { word: null, line: null, wiperX: 0, wiper: 'hidden', shiftY };
    if (phase === 'rewinding') { wipedLine = -1; return nothing; }

    const wordBox = words[index];
    const lineBox = lines[wordBox.line];
    const word = placed(wordBox);
    const previous = wipedLine;
    wipedLine = wordBox.line;
    if (previous >= 0 && previous < wordBox.line) {
      const line = placed(lines[previous]);
      if (inView(line)) return { word, line, wiperX: paneWidth + WIPER_OVERSHOOT, wiper: 'hidden', shiftY };
    }

    const line = placed(lineBox);
    if (!inView(line)) return nothing;
    // The first word brings the blade in from the pane's edge and the last one takes it out, so lines wipe edge to edge.
    const from = index === lineBox.first ? -WIPER_OVERSHOOT : word.x + WIPER_LEAD;
    const to = index === lineBox.last ? paneWidth + WIPER_OVERSHOOT : word.x + word.w + WIPER_LEAD;
    const progress = sweepProgress();
    /** @type {WiperState} */
    let wiper = state === 'playing' && progress < 1 ? 'moving' : 'resting';
    if (preferences.motion === 'still') wiper = 'hidden';
    return { word, line, wiperX: from + (to - from) * progress, wiper, shiftY };
  }

  function restart() {
    state = 'playing';
    goToStart();
    paint();
  }

  const resizes = new ResizeObserver(() => { layout = 'stale'; });
  resizes.observe(element);
  resizes.observe(flow);
  document.fonts?.ready.then(() => { layout = 'stale'; });
  const sightings = new IntersectionObserver((entries) => {
    visibility = entries.at(-1).isIntersecting ? 'onscreen' : 'offscreen';
  });
  sightings.observe(element);
  onFrame('update', update);

  fill(text);

  return {
    /** Carries on, or starts over if the text was finished. */
    play() {
      if (state === 'finished') restart();
      else { state = 'playing'; paint(index, index); }
    },
    pause() {
      if (state === 'playing') state = 'paused';
    },
    /** 1 is normal speaking pace. */
    set speed(value) { speed = value; },
    restart,
    /** Shows a new text from its first word. Keeps playing if it was; a finished reader becomes paused. */
    setText(next) {
      if (state === 'finished') state = 'paused';
      goToStart();
      fill(next);
    },
    /** @returns {ReaderState} */
    get state() { return state; },
    reading,
    /** The text area, for keeping drops sparse behind it. */
    textBand: () => ({ ...box }),
  };
}
