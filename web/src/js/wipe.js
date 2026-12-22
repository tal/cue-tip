/** @typedef {[number, number]} Point  CSS px from the pane's top-left corner, y down */
/** @typedef {{ from: Point, to: Point }} Stroke */

/** Movement needed before a press becomes a wipe, px. */
const START_DISTANCE = 4;
/** A curve may be straightened by this much, px; the finger is about 40 px wide. */
const MAX_DEVIATION = 2.5;
/** Points kept while nobody takes them (the pane is not being drawn). */
const MAX_WAITING = 64;

/** Distance from p to the segment a-b. */
function distanceToSegment(p, a, b) {
  const dx = b[0] - a[0];
  const dy = b[1] - a[1];
  const lengthSquared = dx * dx + dy * dy;
  const t = lengthSquared ? Math.min(1, Math.max(0, ((p[0] - a[0]) * dx + (p[1] - a[1]) * dy) / lengthSquared)) : 0;
  return Math.hypot(p[0] - a[0] - dx * t, p[1] - a[1] - dy * t);
}

/** The furthest point one straight segment from the path's start can reach without cutting a corner. */
function reachOf(path) {
  let reach = 1;
  for (let end = 2; end < path.length; end++) {
    for (let i = 1; i < end; i++) {
      if (distanceToSegment(path[i], path[0], path[end]) > MAX_DEVIATION) return reach;
    }
    reach = end;
  }
  return reach;
}

/**
 * Turns drags on a pane of glass into finger strokes. Only a press that moves wipes; vertical swipes still scroll the
 * page. Presses that start on a button or link are left alone.
 * @param {HTMLElement} element
 */
export function attachWipe(element) {
  /** Strokes not yet drawn, oldest first. The last point of a taken segment stays as the start of the next. */
  let paths = [];
  /** @type {{ kind: 'idle' } | { kind: 'pressed', id: number, start: Point } | { kind: 'wiping', id: number }} */
  let gesture = { kind: 'idle' };

  element.style.touchAction = 'pan-y';
  element.style.userSelect = 'none';
  element.style.webkitUserSelect = 'none';

  /** @returns {Point} */
  const pointIn = (rect, event) => [event.clientX - rect.left, event.clientY - rect.top];

  function add(point) {
    const path = paths.at(-1);
    path.push(point);
    if (path.length > MAX_WAITING) path.splice(1, path.length - 2);
  }

  element.addEventListener('pointerdown', (event) => {
    if (!event.isPrimary || event.button !== 0 || event.target.closest('button, a, input')) return;
    gesture = { kind: 'pressed', id: event.pointerId, start: pointIn(element.getBoundingClientRect(), event) };
  });

  element.addEventListener('pointermove', (event) => {
    if (gesture.kind === 'idle' || event.pointerId !== gesture.id) return;
    const rect = element.getBoundingClientRect();
    if (gesture.kind === 'pressed') {
      const [x, y] = pointIn(rect, event);
      const dx = Math.abs(x - gesture.start[0]);
      const dy = Math.abs(y - gesture.start[1]);
      if (Math.hypot(dx, dy) < START_DISTANCE) return;
      // An upright swipe is about to become a page scroll.
      if (event.pointerType === 'touch' && dy >= dx) return;
      paths.push([gesture.start]);
      gesture = { kind: 'wiping', id: event.pointerId };
      // Keeps the stroke going when the pointer leaves the pane.
      element.setPointerCapture(event.pointerId);
      element.dataset.wipe = 'wiping';
    }
    const steps = event.getCoalescedEvents?.() ?? [];
    for (const step of steps.length ? steps : [event]) add(pointIn(rect, step));
  });

  function end(event) {
    if (gesture.kind === 'idle' || event.pointerId !== gesture.id) return;
    gesture = { kind: 'idle' };
    delete element.dataset.wipe;
  }
  element.addEventListener('pointerup', end);
  element.addEventListener('pointercancel', end);
  // A touch starts out captured by the word under it; losing that one bubbles up here and is not the end.
  element.addEventListener('lostpointercapture', (event) => { if (event.target === element) end(event); });

  return {
    /** The next piece of the stroke, or null. Call once per frame; sharp turns take a frame or two to catch up. */
    takeBrush() {
      while (paths.length) {
        const path = paths[0];
        if (path.length >= 2) {
          const reach = reachOf(path);
          const stroke = { from: path[0], to: path[reach] };
          path.splice(0, reach);
          return stroke;
        }
        // Drawn up to its end. Keep it only while the finger is still on this stroke.
        if (paths.length === 1 && gesture.kind === 'wiping') return null;
        paths.shift();
      }
      return null;
    },
  };
}
