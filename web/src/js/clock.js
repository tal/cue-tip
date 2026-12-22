/**
 * The page's only requestAnimationFrame loop. Phases run in this order every frame, so text and demo state
 * are settled before the glass is drawn over them.
 * @typedef {'update' | 'render'} FramePhase
 * @typedef {(dt: number, now: number) => void} FrameHandler  dt and now are seconds; dt is at most 0.05
 */

/** @type {Record<FramePhase, Set<FrameHandler>>} */
const handlers = { update: new Set(), render: new Set() };
let last = 0;
let request = 0;

function tick(ms) {
  request = requestAnimationFrame(tick);
  const now = ms / 1000;
  const dt = Math.min(0.05, Math.max(0, now - last));
  last = now;
  for (const handler of handlers.update) handler(dt, now);
  for (const handler of handlers.render) handler(dt, now);
}

function sync() {
  cancelAnimationFrame(request);
  if (document.visibilityState === 'hidden') return;
  last = performance.now() / 1000;
  request = requestAnimationFrame(tick);
}

/**
 * @param {FramePhase} phase
 * @param {FrameHandler} handler
 * @returns {() => void} Unsubscribes.
 */
export function onFrame(phase, handler) {
  handlers[phase].add(handler);
  return () => handlers[phase].delete(handler);
}

export function startClock() {
  document.addEventListener('visibilitychange', sync);
  sync();
}
