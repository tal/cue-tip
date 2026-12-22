// Tuned defaults from GlassSettings.swift, ResponseCardView.swift and ResponseStackController.swift.
const CARD_WIDTH = 340;
const CARD_HEIGHT = 94;
const PEEK = 68;
const GAP = 10;
const SLIDE_SECONDS = 0.7;
const REFLOW_SECONDS = 0.45;
const HOVER_REST_MS = 120;
const COLLAPSE_GRACE_MS = 150;

// Project colours are what the app gives these names (ProjectPalette.swift).
const PROJECTS = {
  moss: { name: 'moss-garden', short: 'MG', color: '#ff8a66' },
  rain: { name: 'rain-check', short: 'RC', color: '#7966ff' },
};

const REPLIES = {
  claude: {
    project: PROJECTS.moss, thread: 'thread 1', turnColor: '#ff6fa3', kind: 'response', agent: 'Claude response',
    preview: 'The sprinklers now check the forecast before they turn on. I also found a test called test_final_FINAL_2. We don\'t talk about it.',
    spoken: 'The sprinklers now check the forecast before they turn on. I also found a test called test final final two. We don\'t talk about it.',
  },
  codex: {
    project: PROJECTS.rain, thread: 'thread 1', turnColor: '#ff6fa3', kind: 'response', agent: 'Codex response',
    preview: 'Renamed 42 variables called data. One of them was load-bearing, so I put it back and walked away slowly.',
    spoken: 'I renamed forty two variables called data. One of them was load bearing, so I put it back and walked away slowly.',
  },
  permission: {
    project: PROJECTS.rain, thread: 'thread 2', turnColor: '#4f9dff', kind: 'permission', agent: 'Codex permission request',
    preview: 'Codex needs your permission: this pushes straight to main. On a Friday.',
    spoken: 'Codex needs your permission. This pushes straight to main. On a Friday.',
  },
};

const PROMPT = 'make the sprinklers stop watering in the rain';

const BANDS = `<svg class="card-bands" viewBox="0 0 30 80" preserveAspectRatio="none" aria-hidden="true">
  <path class="band-project" d="M0 0H20Q-6 40 20 80H0Z"/><path class="band-turn" d="M22 0Q-4 40 22 80H28Q2 40 28 0Z"/></svg>`;
const DROP = `<svg viewBox="0 0 16 16" aria-hidden="true"><path d="M8 1.5C6 4.6 3.5 7.4 3.5 10a4.5 4.5 0 0 0 9 0c0-2.6-2.5-5.4-4.5-8.5z"/></svg>`;

/**
 * A finished turn becomes a card at the edge of the screen; opening the card reads it.
 * @param {HTMLElement} root
 * @param {import('./index.js').DemoKit} kit
 */
export function mountTurn(root, kit) {
  const { h, markup, stage } = kit;
  const slideEase = kit.bezier(0.22, 0.9, 0.26, 1);
  const reflowEase = kit.bezier(0.3, 0.8, 0.3, 1);

  const log = h('div', { class: 'term-log' });
  const tabs = {
    claude: h('span', { class: 'term-tab', 'data-view': 'front', 'data-turn': 'working' }, 'claude'),
    codex: h('span', { class: 'term-tab', 'data-view': 'back', 'data-turn': 'working' }, 'codex'),
  };
  const again = h('button', { class: 'demo-button term-again', type: 'button', 'data-shown': 'no', on: { click: () => start() } }, '↻ Again');
  const terminal = h('div', { class: 'demo-window terminal' },
    h('div', { class: 'window-bar' }, h('span', { class: 'window-dots', 'aria-hidden': 'true' }), tabs.claude, tabs.codex, again),
    log);

  const hint = h('p', { class: 'lane-hint dusk', 'data-shown': 'no' });
  hint.append(markup('<span class="for-mouse">Psst. Click one 👉</span><span class="for-touch">Psst. Tap one 👉</span>'));
  const lane = h('div', { class: 'card-lane', role: 'group', tabindex: '-1', 'aria-label': 'Replies waiting to be read' }, hint);

  const pane = kit.createPane({
    stage, seed: 11, label: 'Reading pane',
    idle: 'Not a peep until you pick a card. Manners 🙏',
    text: REPLIES.claude.spoken,
  });

  root.append(h('div', { class: 'demo-shell' }, h('div', { class: 'demo-body turn-body' }, terminal, lane, pane.element)));
  pane.mount();

  /** @type {ReturnType<typeof createCard>[]} Newest first, top to bottom. */
  let cards = [];
  const scene = kit.createScene(root, () => start());
  scene.onFrame((dt) => {
    for (const card of lane.querySelectorAll('.card')) card.step(dt);
  });

  const cardWidth = () => Math.min(CARD_WIDTH, lane.clientWidth - 12);

  function syncHint() {
    const open = cards.some((card) => card.position === 'expanded');
    hint.dataset.shown = cards.length > 0 && !open ? 'yes' : 'no';
  }

  /** @param {typeof REPLIES.claude} reply */
  function createCard(reply) {
    const length = kit.listenSeconds(reply.spoken);
    const element = h('button', {
      class: 'glass card', type: 'button', 'data-kind': reply.kind, 'data-position': 'tucked',
      style: `--project: ${reply.project.color}; --turn: ${reply.turnColor}`,
      'aria-label': `New ${reply.agent} from ${reply.project.name}, ${length} seconds. Press to read.`,
    });
    element.append(h('span', { class: 'card-face', 'aria-hidden': 'true' },
      markup(BANDS),
      h('span', { class: 'card-lead' }, h('span', { class: 'card-icon' }, markup(DROP)), h('span', { class: 'card-short' }, reply.project.short)),
      h('span', { class: 'card-text' },
        h('span', { class: 'card-head' },
          h('span', { class: 'card-project' }, `${reply.project.name} · ${reply.thread}`),
          h('span', {}, `now · 0:${String(length).padStart(2, '0')}`)),
        h('span', { class: 'card-preview' }, reply.preview))));

    const x = kit.createGlide(cardWidth() + 30);
    const y = kit.createGlide(0);
    const fog = kit.createFog();
    let hoverTimer = 0;

    const place = () => { element.style.transform = `translate(${x.value}px, ${y.value}px)`; };
    const xFor = { offscreen: () => cardWidth() + 30, tucked: () => cardWidth() - PEEK, expanded: () => 0 };

    const card = {
      element, reply,
      /** @type {'offscreen' | 'tucked' | 'expanded'} */
      position: 'offscreen',
      /** @param {'offscreen' | 'tucked' | 'expanded'} position */
      moveTo(position) {
        clearTimeout(hoverTimer);
        if (card.position === position) return;
        card.position = position;
        element.dataset.position = position;
        x.to(xFor[position](), SLIDE_SECONDS, slideEase);
        syncHint();
      },
      slot(index, manner) {
        const top = index * (CARD_HEIGHT + GAP);
        if (manner === 'jump') y.jump(top); else y.to(top, REFLOW_SECONDS, reflowEase);
      },
      refit() { x.jump(xFor[card.position]()); place(); },
    };

    element.step = (dt) => {
      x.step(dt);
      y.step(dt);
      place();
      if (card.position === 'offscreen' && x.value === x.target) { glass?.remove(); element.remove(); }
    };

    // Resting on a card opens it; brushing past does not.
    const later = (position, ms) => {
      clearTimeout(hoverTimer);
      hoverTimer = setTimeout(() => { if (card.position !== 'offscreen') card.moveTo(position); }, ms);
    };
    element.addEventListener('pointerenter', (event) => { if (event.pointerType === 'mouse') later('expanded', HOVER_REST_MS); });
    element.addEventListener('pointerleave', () => { if (!element.matches(':focus-visible')) later('tucked', COLLAPSE_GRACE_MS); });
    element.addEventListener('focus', () => { if (element.matches(':focus-visible')) card.moveTo('expanded'); });
    element.addEventListener('blur', () => later('tucked', 0));
    element.addEventListener('click', () => open(card));

    place();
    lane.append(element);
    const glass = stage?.addPane(element, {
      radius: 18,
      mask: 'none',
      seed: 20 + Math.floor(Math.random() * 60),
      frame: (dt) => ({
        fog: fog.step(dt, 'idle', card.position === 'expanded' ? 'open' : 'closed'),
        textBand: { x: 74, y: 12, w: cardWidth() - 88, h: CARD_HEIGHT - 24 },
        brush: null,
        glow: kit.AMBER_GLOW,
        reading: null,
      }),
    });
    return card;
  }

  function arrive(reply) {
    const card = createCard(reply);
    // Keep Tab order the same as the order on screen: newest first.
    lane.insertBefore(card.element, cards[0]?.element ?? null);
    cards.unshift(card);
    cards.forEach((other, index) => other.slot(index, other === card ? 'jump' : 'glide'));
    card.moveTo('tucked');
  }

  function leave(card) {
    // A keyboard user keeps their place; a mouse click moves nothing.
    const heldFocus = card.element.matches(':focus-visible');
    cards = cards.filter((other) => other !== card);
    card.element.tabIndex = -1;
    card.moveTo('offscreen');
    cards.forEach((other, index) => other.slot(index, 'glide'));
    syncHint();
    // With more cards on their way there is no Again button yet, so the lane they arrive in keeps the place.
    if (heldFocus) (cards[0]?.element ?? (arrivals === 'over' ? again : lane)).focus({ preventScroll: true });
  }

  function open(card) {
    if (!cards.includes(card)) return;
    leave(card);
    pane.read(card.reply.spoken, card.reply.project.name);
    if (cards.length === 0 && arrivals === 'over') again.dataset.shown = 'yes';
  }

  /** @type {'coming' | 'over'} */
  let arrivals = 'coming';

  const line = (kind, text) => {
    const element = h('p', { class: `term-${kind}` }, text);
    log.append(element);
    return element;
  };

  function start() {
    for (const card of [...cards]) leave(card);
    pane.clear();
    log.replaceChildren();
    arrivals = 'coming';
    again.dataset.shown = 'no';
    tabs.claude.dataset.turn = tabs.codex.dataset.turn = 'working';

    scene.play(async (wait) => {
      const prompt = line('prompt', '');
      await wait(0.4);
      if (kit.preferences.motion === 'still') prompt.textContent = PROMPT;
      else for (let i = 1; i <= PROMPT.length; i++) {
        prompt.textContent = PROMPT.slice(0, i);
        await wait(0.028);
      }
      await wait(0.4);
      const thinking = line('thinking', 'Pondering the weather…');
      await wait(0.9);
      thinking.before(h('p', { class: 'term-tool' }, 'Read(sprinkler.ts)'));
      await wait(0.6);
      thinking.before(h('p', { class: 'term-tool' }, 'Update(sprinkler.ts)'), h('p', { class: 'term-result' }, '6 additions, 2 removals'));
      await wait(0.8);
      thinking.before(h('p', { class: 'term-tool' }, 'Bash(npm test)'), h('p', { class: 'term-result' }, '41 passed, 1 is just moody'));
      await wait(0.8);
      thinking.remove();
      line('reply', 'The sprinklers now check the forecast before they turn on.');
      line('result', 'Stop hook: yapsody');
      tabs.claude.dataset.turn = 'done';
      await wait(0.5);
      arrive(REPLIES.claude);
      await wait(3);
      tabs.codex.dataset.turn = 'done';
      await wait(0.4);
      arrive(REPLIES.codex);
      await wait(2.6);
      arrive(REPLIES.permission);
      arrivals = 'over';
      await wait(1);
      again.dataset.shown = 'yes';
    });
  }

  new ResizeObserver(() => { for (const card of cards) card.refit(); }).observe(lane);
}
