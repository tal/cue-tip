import { onFrame } from './clock.js';
import { createReader } from './reader.js';
import { attachWipe } from './wipe.js';

/** Thicker than the app's 0.45, so there is something to wipe. The demo panes use the same. */
const CONDENSATION = 0.62;
const PAUSED_FOG = 1.2;
const FOG_RATE = 2.5;
/** Fog comes back faster while paused. */
const PAUSED_FOG_RATE = 6;
/** The app's amber, more saturated. */
const GLOW = [1, 0.69, 0.27];
const GLOW_RATE = 6;
const SLOWEST = 0.5;
const FASTEST = 3;
const SPEED_STEP = 0.25;

const ICONS = { pause: 'M4 2h3v12H4zM9 2h3v12H9z', play: 'M4.5 2l9.5 6-9.5 6z' };

/** @param {{ stage: ReturnType<import('./gl/stage.js').createStage> | null }} options */
export function startHero({ stage }) {
  const hero = document.querySelector('.hero');
  const pane = hero.querySelector('.hero-pane');
  const element = pane.querySelector('.reader');
  const button = pane.querySelector('.hero-toggle');
  const icon = button.querySelector('path');

  const reader = createReader(element, { text: element.textContent.trim().replace(/\s+/g, ' '), loop: 'loop' });

  function showState() {
    const next = reader.state === 'playing' ? 'pause' : 'play';
    button.setAttribute('aria-label', next === 'pause' ? 'Pause the story' : 'Play the story');
    icon.setAttribute('d', ICONS[next]);
  }
  button.addEventListener('click', () => {
    if (reader.state === 'playing') reader.pause();
    else reader.play();
    showState();
  });

  const slower = pane.querySelector('.slower');
  const faster = pane.querySelector('.faster');
  const output = pane.querySelector('output');
  let speed = 1;
  function changeSpeed(delta) {
    speed = Math.max(SLOWEST, Math.min(FASTEST, speed + delta));
    reader.speed = speed;
    output.value = `${speed}×`;
    // Not `disabled`: that would drop the keyboard focus of whoever just pressed it.
    slower.setAttribute('aria-disabled', String(speed === SLOWEST));
    faster.setAttribute('aria-disabled', String(speed === FASTEST));
  }
  slower.addEventListener('click', () => changeSpeed(-SPEED_STEP));
  faster.addEventListener('click', () => changeSpeed(SPEED_STEP));

  const close = pane.querySelector('.hero-close');
  const open = hero.querySelector('.hero-open');
  let stateWhenClosed = reader.state;
  /** @param {'open' | 'closed'} next */
  function setPreview(next) {
    hero.dataset.preview = next;
    open.hidden = next === 'open';
    if (next === 'closed') {
      stateWhenClosed = reader.state;
      reader.pause();
    } else if (stateWhenClosed === 'playing') reader.play();
    showState();
    (next === 'open' ? button : open).focus({ preventScroll: true });
  }
  close.addEventListener('click', () => setPreview('closed'));
  open.addEventListener('click', () => setPreview('open'));

  close.hidden = pane.querySelector('.hero-bar').hidden = button.hidden = false;
  reader.play();
  showState();

  if (!stage) return;

  const wipe = attachWipe(pane);
  let fog = CONDENSATION;
  let glow = 1;
  // Eased on the clock, not in the glass's frame, so it is right when the pane scrolls back into view.
  onFrame('update', (dt) => {
    const paused = reader.state !== 'playing';
    const target = CONDENSATION * (paused ? PAUSED_FOG : 1);
    const rate = paused && target > fog ? PAUSED_FOG_RATE : FOG_RATE;
    fog += (target - fog) * Math.min(1, dt * rate);
    glow += ((paused ? 0 : 1) - glow) * Math.min(1, dt * GLOW_RATE);
  });
  stage.addPane(pane, {
    radius: 22,
    mask: 'wipe',
    seed: 3,
    frame: () => ({
      fog,
      textBand: reader.textBand(),
      brush: wipe.takeBrush(),
      glow: GLOW.map((channel) => channel * glow),
      reading: reader.reading(),
    }),
  });
}
