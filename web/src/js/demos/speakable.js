import { SAMPLE } from './speakable-text.js';

/** @typedef {'original' | 'speakable'} Version */

// Markdown syntax in the raw reply, so it can be tinted: table rules, bold, headings, pipes, backticks and bullets.
const SYNTAX = /^\|[-|]+\|$|\*\*(.+?)\*\*|^(#+ )(.+)$|[|`]|^- /gm;

/** @param {string} markdown @returns {[kind: 'text' | 'syntax' | 'strong', text: string][]} */
function tint(markdown) {
  const parts = [];
  let position = 0;
  for (const match of markdown.matchAll(SYNTAX)) {
    parts.push(['text', markdown.slice(position, match.index)]);
    const [whole, bold, hashes, heading] = match;
    if (bold) parts.push(['syntax', '**'], ['strong', bold], ['syntax', '**']);
    else if (heading) parts.push(['syntax', hashes], ['strong', heading]);
    else parts.push(['syntax', whole]);
    position = match.index + whole.length;
  }
  parts.push(['text', markdown.slice(position)]);
  return parts.filter(([, text]) => text);
}

/** @type {Record<Version, { button: string, spoken: string, caption: string }>} */
const VERSIONS = {
  original: {
    button: 'Original',
    caption: 'Without cue-tip. A dramatization 💀',
    spoken: 'Hash hash fixed. Pipe route pipe was pipe now pipe. Pipe dash dash dash dash pipe dash dash dash pipe dash dash dash pipe. Pipe backtick slash umbrella backtick pipe five hundred pipe two hundred pipe. Dash patched backtick S R C slash routes slash umbrella dot T S colon forty two backtick.',
  },
  speakable: {
    button: 'Speakable',
    caption: 'With cue-tip. Ahh ☕',
    spoken: SAMPLE.speakable,
  },
};

/**
 * One raw reply, read two ways.
 * @param {HTMLElement} root
 * @param {import('./index.js').DemoKit} kit
 */
export function mountSpeakable(root, kit) {
  const { h, stage } = kit;

  const raw = h('pre', { class: 'raw-body' }, ...tint(SAMPLE.raw).map(([kind, text]) => h('span', { class: `raw-${kind}` }, text)));
  const reply = h('div', { class: 'demo-window raw-reply' },
    h('div', { class: 'window-bar' }, h('span', { class: 'window-dots', 'aria-hidden': 'true' }), h('span', { class: 'window-title' }, 'bus-stop-api · the raw reply')),
    raw);

  const caption = h('p', { class: 'switch-caption dusk' });
  /** @type {Record<Version, HTMLButtonElement>} */
  const buttons = Object.fromEntries(Object.entries(VERSIONS).map(([version, { button }]) =>
    [version, h('button', { type: 'button', on: { click: () => { scene.stop(); choose(version); } } }, button)]));
  const picker = h('div', { class: 'version-row' },
    h('div', { class: 'segmented', role: 'group', 'aria-label': 'Which version to read' }, buttons.original, buttons.speakable),
    caption);

  const pane = kit.createPane({
    stage, seed: 23, label: 'Reading pane', idle: 'Clearing its throat…', text: VERSIONS.original.spoken,
  });

  root.append(h('div', { class: 'demo-shell' }, h('div', { class: 'demo-body speakable-body' }, reply, picker, pane.element)));
  pane.mount();

  /** @param {Version} version */
  function show(version) {
    for (const [name, button] of Object.entries(buttons)) button.setAttribute('aria-pressed', String(name === version));
    caption.textContent = VERSIONS[version].caption;
    root.dataset.version = version;
  }

  /** @param {Version} version */
  function choose(version) {
    show(version);
    return pane.read(VERSIONS[version].spoken, 'bus-stop-api');
  }

  show('original');
  const scene = kit.createScene(root, () => scene.play(async (wait) => {
    await wait(0.8);
    choose('original');
    // Long enough to get the joke, short enough to survive it.
    await wait(7);
    choose('speakable');
  }));
}
