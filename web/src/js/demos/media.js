const SONG = { title: 'Wet Sandwich in D Minor', artist: 'The Soggy Quartet', seconds: 254, start: 71 };
const SPOKEN = 'Hi, I paused the violins so you could hear this. The build passed, the tests passed, and nobody cried. Okay, back to being dramatic.';

/** MediaSettings: the other app comes back about a second after the voice stops. */
const RESUME_DELAY = 1;
const BARS = 5;

const ICONS = `<svg viewBox="0 0 48 24" aria-hidden="true"><path d="M4 3.2v17.6L21 12z"/><path d="M27 3h6v18h-6zM38 3h6v18h-6z"/></svg>`;

const clock = (seconds) => `${Math.floor(seconds / 60)}:${String(Math.floor(seconds % 60)).padStart(2, '0')}`;

/**
 * Music steps aside for the voice, then comes back.
 * @param {HTMLElement} root
 * @param {import('./index.js').DemoKit} kit
 */
export function mountMedia(root, kit) {
  const { h, markup, stage } = kit;

  /** @type {'playing' | 'heldForVoice' | 'pausedByVisitor'} */
  let music = 'playing';
  let position = SONG.start;

  const status = h('p', { class: 'player-status' });
  const elapsed = h('span', {}, clock(position));
  const fill = h('span', { class: 'player-fill' });
  const bars = Array.from({ length: BARS }, () => h('i'));
  const player = h('div', { class: 'demo-window player' },
    h('div', { class: 'player-art', 'aria-hidden': 'true' }, '🥪'),
    h('div', { class: 'player-info' },
      status,
      h('p', { class: 'player-title' }, SONG.title),
      h('p', { class: 'player-artist' }, SONG.artist),
      h('div', { class: 'player-track', 'aria-hidden': 'true' }, fill),
      h('div', { class: 'player-times', 'aria-hidden': 'true' }, elapsed, h('span', {}, clock(SONG.seconds)))),
    h('div', { class: 'equalizer', 'aria-hidden': 'true' }, ...bars));

  const key = h('button', { class: 'media-key', type: 'button', on: { click: () => pressKey() } }, markup(ICONS));
  const owner = h('p', { class: 'key-owner dusk' });
  const again = h('button', { class: 'demo-button', type: 'button', on: { click: () => talk() } }, 'Say it again');
  const controls = h('div', { class: 'media-row' }, key, h('div', { class: 'key-text' }, owner, again));

  const pane = kit.createPane({
    stage, seed: 51, label: 'Reading pane', idle: 'Letting the violins have their moment 🎻', text: SPOKEN,
  });

  root.append(h('div', { class: 'demo-shell' }, h('div', { class: 'demo-body media-body' }, player, controls, pane.element)));
  pane.mount();

  const speaking = () => (pane.state === 'playing' || pane.state === 'paused' ? 'voice' : 'music');

  function sync() {
    status.textContent = {
      playing: 'Now playing',
      heldForVoice: speaking() === 'voice' ? 'Paused. It\'s talking 🤫' : 'Coming right back…',
      pausedByVisitor: 'Paused',
    }[music];
    player.dataset.music = music === 'playing' ? 'playing' : 'paused';
    const target = speaking();
    const running = target === 'voice' ? pane.state === 'playing' : music === 'playing';
    owner.replaceChildren(h('small', {}, 'This key controls'), h('strong', {}, target === 'voice' ? 'the voice 👄' : 'the music 🎻'));
    controls.dataset.target = target;
    key.setAttribute('aria-label', `${running ? 'Pause' : 'Play'} the ${target}`);
    // Not `disabled`: that would drop the keyboard focus of whoever just pressed it.
    again.setAttribute('aria-disabled', String(target === 'voice'));
  }

  function pressKey() {
    if (speaking() === 'voice') {
      if (pane.state === 'playing') pane.pause(); else pane.resume();
    } else {
      // Pressing play in the gap before the music comes back brings it back now.
      music = music === 'playing' ? 'pausedByVisitor' : 'playing';
    }
    sync();
  }

  function talk() {
    if (speaking() === 'music') scene.play(converse);
  }

  async function converse(wait, until) {
    // Music the visitor paused stays paused afterwards, as in the app.
    if (music === 'playing') music = 'heldForVoice';
    const reading = pane.read(SPOKEN, 'moss-garden');
    sync();
    await until(reading);
    sync();
    await wait(RESUME_DELAY);
    if (music === 'heldForVoice') music = 'playing';
    sync();
  }

  const scene = kit.createScene(root, () => scene.play(async (wait, until) => {
    await wait(3.2);
    await converse(wait, until);
  }));

  // Bars bounce on a few unrelated sines and sink when the music stops.
  const levels = bars.map(() => 0.1);
  scene.onFrame((dt, now) => {
    if (music === 'playing') position = (position + dt) % SONG.seconds;
    fill.style.transform = `scaleX(${position / SONG.seconds})`;
    const time = clock(position);
    if (elapsed.textContent !== time) elapsed.textContent = time;
    bars.forEach((bar, index) => {
      const wave = 0.55 + 0.3 * Math.sin(now * (2.1 + index * 0.63) + index * 2) + 0.15 * Math.sin(now * (5.3 - index * 0.4) + index);
      const target = music !== 'playing' ? 0.08 : kit.preferences.motion === 'still' ? 0.55 : wave;
      levels[index] += (target - levels[index]) * Math.min(1, dt * 9);
      bar.style.transform = `scaleY(${levels[index].toFixed(3)})`;
    });
  });
  sync();
}
