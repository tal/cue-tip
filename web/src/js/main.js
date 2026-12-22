import { onFrame, startClock } from './clock.js';
import { startHero } from './hero.js';

const page = document.documentElement;
const canvas = document.querySelector('.city canvas');

/**
 * Where every example leaves room, in CSS px: beside its columns, and around the middle of the window between them.
 * `gap` is 0 with one column, and 1 with two that leave the middle covered.
 */
function room() {
  const { paddingLeft, columnGap, gridTemplateColumns } = getComputedStyle(document.querySelector('#capture'));
  const margin = parseFloat(paddingLeft);
  const [copy, demo] = gridTemplateColumns.split(' ').map(parseFloat);
  if (!demo) return { margin, gap: 0 };
  // The demo is on the right in some sections and on the left in others, so the free middle is symmetric.
  const half = (copy + parseFloat(columnGap) + demo) / 2;
  return { margin, gap: Math.max(1, 2 * Math.min(half - demo, half - copy)) };
}

/** Loads a part of the page that the rest can live without. */
async function optional(load) {
  try {
    return await load();
  } catch (error) {
    console.warn('cue-tip site: carrying on without', error);
    return null;
  }
}

// Fetched side by side, started in order.
const demosModule = optional(() => import('./demos/index.js'));
const stage = await optional(async () => (await import('./gl/stage.js')).createStage(canvas, { room })) ?? null;
if (stage) {
  // The stage has just drawn its first frame when this runs; until then the CSS city stays up.
  const stop = onFrame('render', () => { page.dataset.webgl = 'on'; stop(); });
  // The stage redraws itself once the browser gives the GPU back; show the plain version until then.
  canvas.addEventListener('webglcontextlost', () => { page.dataset.webgl = 'off'; });
  canvas.addEventListener('webglcontextrestored', () => { page.dataset.webgl = 'on'; });
}

startHero({ stage });
await optional(async () => (await demosModule)?.mountDemos({ stage }));
startClock();
