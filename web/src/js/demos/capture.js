const TITLE = 'Local Man Waits for Bus, Has Entire Character Arc';
const PARAGRAPHS = [
  'The 14 was due at 6:05. By 6:20 he had made peace with it. By 6:40 he had named the puddle.',
  '“Her name is Linda,” he said. Linda declined to comment. Experts say staring into the middle distance in the rain is just meditation with worse shoes.',
  'The bus came at 7:15. It was the wrong bus. He got on anyway, and that is called growth.',
];
const PICKED = 1;
const KEYS = [['⌃', 'Control'], ['⌥', 'Option'], ['⌘', 'Command'], ['S', 'S']];

const CURSOR = `<svg class="fake-cursor" viewBox="0 0 14 20" aria-hidden="true" data-shown="no"><path d="M1 1v15.2l3.6-3.4 2.3 5.4 2.6-1.1-2.3-5.3H12z"/></svg>`;

const HINTS = {
  watch: 'Watch the pros first 👀',
  yours: 'Your turn. Highlight, then press the button.',
  empty: 'Highlight something first, bestie 👆',
};

/**
 * Selected text, read exactly as it is.
 * @param {HTMLElement} root
 * @param {import('./index.js').DemoKit} kit
 */
export function mountCapture(root, kit) {
  const { h, markup, stage } = kit;

  // One span per word, each with its trailing space, so the fake highlight grows like a real one.
  const words = PARAGRAPHS[PICKED].split(/(?<=\s)/).map((word) => h('span', { class: 'pick', 'data-picked': 'no' }, word));
  const paragraphs = PARAGRAPHS.map((text, index) => h('p', {}, ...(index === PICKED ? words : [text])));
  const text = h('div', { class: 'article-text' }, ...[h('h3', {}, TITLE),
    h('p', { class: 'article-meta' }, 'The Daily Drizzle · 4,000 words · since March'), ...paragraphs]
    .flatMap((block) => [block, '\n']));   // the breaks keep words apart when a selection spans blocks
  const article = h('div', { class: 'demo-window article' },
    h('div', { class: 'window-bar' }, h('span', { class: 'window-dots', 'aria-hidden': 'true' }), h('span', { class: 'window-title' }, 'one of your 87 tabs')),
    text);

  const keys = KEYS.map(([glyph]) => h('kbd', { 'data-key': 'up' }, glyph));
  const button = h('button', { class: 'demo-button', type: 'button', on: { click: (event) => readSelection(event) } }, 'Read selection');
  const hint = h('p', { class: 'capture-hint dusk', role: 'status' }, HINTS.watch);
  const controls = h('div', { class: 'capture-row' },
    h('div', { class: 'keycaps', role: 'img', 'aria-label': `Shortcut: ${KEYS.map(([, name]) => name).join(', ')}` }, ...keys),
    hint, button);

  const pane = kit.createPane({
    stage, seed: 37, label: 'Reading pane', idle: 'Waiting for literally any text.', text: PARAGRAPHS[PICKED],
  });

  const body = h('div', { class: 'demo-body capture-body' }, article, controls, pane.element, markup(CURSOR));
  root.append(h('div', { class: 'demo-shell' }, body));
  pane.mount();
  const cursor = body.querySelector('.fake-cursor');

  const cursorX = kit.createGlide(0);
  const cursorY = kit.createGlide(0);
  const glideEase = kit.bezier(0.4, 0, 0.2, 1);
  const pick = (state) => { for (const word of words) word.dataset.picked = state; };
  const press = (state) => { for (const key of keys) key.dataset.key = state; };

  /** Moves the fake pointer to a word's start or end. */
  function aim(word, edge, seconds) {
    const box = body.getBoundingClientRect();
    const rects = word.getClientRects();
    const rect = edge === 'start' ? rects[0] : rects[rects.length - 1];
    if (!rect) return;
    cursorX.to((edge === 'start' ? rect.left : rect.right) - box.left, seconds, glideEase);
    cursorY.to(rect.top + rect.height * 0.55 - box.top, seconds, glideEase);
  }

  const scene = kit.createScene(root, () => scene.play(async (wait, until) => {
    cursorX.jump(body.clientWidth * 0.8);
    cursorY.jump(article.offsetHeight * 0.95);
    await wait(0.6);
    cursor.dataset.shown = 'yes';
    aim(words[0], 'start', 0.9);
    await wait(1.2);
    if (kit.preferences.motion === 'still') {
      pick('yes');
      aim(words[words.length - 1], 'end', 0);
    } else for (const word of words) {
      word.dataset.picked = 'yes';
      aim(word, 'end', 0.09);
      await wait(0.055);
    }
    await wait(0.6);
    for (const key of keys) {
      key.dataset.key = 'down';
      await wait(0.16);
    }
    const reading = pane.read(PARAGRAPHS[PICKED], 'Selection');
    await wait(0.45);
    press('up');
    cursor.dataset.shown = 'no';
    await until(reading);
    await wait(0.6);
    pick('no');
    hint.textContent = HINTS.yours;
  }));
  scene.onFrame((dt) => {
    cursorX.step(dt);
    cursorY.step(dt);
    cursor.style.transform = `translate(${cursorX.value}px, ${cursorY.value}px)`;
  });

  /** The visitor takes over: put the props away. */
  function interrupt() {
    scene.stop();
    pick('no');
    press('up');
    cursor.dataset.shown = 'no';
    if (hint.textContent !== HINTS.yours) hint.textContent = HINTS.yours;
  }

  /** The part of the page's selection that is in the article. A triple click can end just past the last paragraph. */
  function highlighted() {
    const selection = getSelection();
    if (!selection?.rangeCount || selection.isCollapsed) return '';
    if (!text.contains(selection.anchorNode) && !text.contains(selection.focusNode)) return '';
    const range = selection.getRangeAt(0).cloneRange();
    if (!text.contains(range.startContainer)) range.setStart(text, 0);
    if (!text.contains(range.endContainer)) range.setEnd(text, text.childNodes.length);
    return range.toString().replace(/\s+/g, ' ').trim();
  }

  // Tapping the button can drop the selection before the click arrives, so remember it until the next press elsewhere.
  let selected = '';
  document.addEventListener('selectionchange', () => {
    const next = highlighted();
    if (!next) return;
    selected = next;
    interrupt();
  });
  document.addEventListener('pointerdown', (event) => { if (!button.contains(event.target)) selected = ''; });

  function readSelection(event) {
    // Pressing the button mid-show reads what the show has highlighted so far.
    const shown = words.filter((word) => word.dataset.picked === 'yes').map((word) => word.textContent).join('').trim();
    let next = highlighted() || selected || shown;
    interrupt();
    if (!next && event.detail === 0) {
      // Pressed from the keyboard, which has no way to highlight the article: do it for them.
      pick('yes');
      next = PARAGRAPHS[PICKED];
    }
    if (!next) {
      hint.textContent = HINTS.empty;
      return;
    }
    const reading = pane.read(next, 'Selection');
    scene.play(async (wait, until) => {
      press('down');
      await wait(0.35);
      press('up');
      await until(reading);
      pick('no');
    });
  }
}
