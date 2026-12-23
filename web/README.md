# cue-tip website

A static page in `src/`: HTML, CSS and JavaScript modules. No build step, no runtime dependencies, no third-party requests.

```sh
python3 -m http.server 4173 -d web/src   # then open http://localhost:4173
```

It needs a server because browsers block JavaScript modules on `file://`. All paths are relative, so any static host or subfolder works.

## Deploy

Live at <https://cuetip.dev>, served by Cloudflare Workers Static Assets. There is no Worker code: `src/` is uploaded as is.

```sh
npm ci              # installs the cf CLI, the only dev dependency
npx cf auth login   # once per machine
npm run check       # dry run
npm run deploy      # publishes src/ to cuetip.dev
```

`cloudflare.config.ts` sets the account, the Worker name (`cue-tip-web`) and the domain.

`src/_redirects` sends <https://cuetip.dev/download> to the newest GitHub release's zip. Cloudflare applies it, so it does nothing on the local server.

## Rules

| Rule | Detail |
|---|---|
| The city scrolls with the page | No parallax: it moves exactly as far as the text, as if printed on the page. |
| Native scrolling only | No snapping, no wheel or touchmove handlers, no `preventDefault` on scroll keys. Space scrolls the page. The hero pane is `touch-action: pan-y`: sideways drags wipe, vertical swipes scroll. |
| Silent | Nothing makes sound. "Speaking" is only the word highlight advancing. |
| No booleans for state | String unions, documented in JSDoc: `'playing' \| 'paused'`. |
| No external requests | No web fonts, CDNs or analytics. |
| Reduce Motion | Rain, the wiper and card slides hold still. Words still advance, one at a time, with no sweep. |
| Reduce Transparency | Smoked, nearly opaque glass. |
| No JavaScript | The hero shows the whole story and the demos are hidden. |
| No WebGL 2, or only in software | A CSS skyline replaces the city, and nearly opaque panels replace the glass. Everything still works. The same happens when frames stay over 50 ms at the lowest resolution. |
| Loading | The CSS skyline shows until the canvas has drawn its first frame, then the canvas fades in over it. |
| Focus | Buttons that stop working for a moment use `aria-disabled`, never `disabled`, which would throw away keyboard focus. |

## How it fits together

| File | Owns |
|---|---|
| `js/clock.js` | The only `requestAnimationFrame` loop: `update` handlers, then `render`. Stops while the tab is hidden. |
| `js/preferences.js` | Reduce Motion and Reduce Transparency |
| `js/gl/scene.js` | The procedural city, as GLSL |
| `js/gl/stage.js`, `js/gl/glass.js`, `js/gl/mask.js` | WebGL renderer, glass shader, wipe mask |
| `js/reader.js` | Word timing, layout, highlight and scrolling in a reading pane |
| `js/wipe.js` | Pointer drags on the glass |
| `js/demos/*.js` | One module per example section |
| `js/main.js` | Starts everything |
| `index.html`, `css/*.css` | Copy and layout |

### The canvas

- One canvas behind the page draws the city and every pane of glass. The text on the glass is ordinary DOM.
- The canvas is `position: absolute` and moved to `scrollY` every frame, not `fixed`. Browsers scroll before scripts run, so a fixed canvas would lag and the glass would slide around under its text. This way the glass is always stuck to the page, and so is the city. The canvas is taller than the viewport and leans towards the scroll direction, so normal scrolling never uncovers an edge. After a sudden jump the CSS dusk gradient behind it shows for a frame.
- Glass refracts the city only. It can't show page elements behind it, so never lay a pane of glass over other content.

### The city

`js/gl/scene.js` exports `WORLD_HEIGHT` and `SCENE_GLSL`, which defines:

```glsl
uniform vec3 uRoom;   // viewport heights. x: half the window's width, y: the page's side margin, z: what is free around the middle; 0 with one column
uniform float uExtra; // viewport heights of floors added in the middle, so the painting is as tall as the page
// p: viewport heights. x = 0 is the middle of the screen; y = 0 is the bottom of the street, WORLD_HEIGHT + uExtra the top of the page. The canvas overhangs, so paint a little past both ends.
// t: seconds. px: size of one output pixel in the same units, for antialiasing.
vec3 city(vec2 p, float t, float px);
```

The stage renders the full city and its blur once per page size (it repaints when the page gets longer, or more than a fifth of a window shorter), with traffic and lights held at a fixed instant. The blur is a disc that favours bright pixels, so lights behind fogged glass turn into round coins. Neon signs hang only in `uRoom`, where the page has no text or controls, and are left out where they do not fit. They repeat every 2.1 windows, mirrored in turn. Only the rain and the glass animate. The skyline is at the top of the page and the street at the bottom; `city_fold` stretches the colours in between. `js/gl/stage.js` exports the hash helpers as `COMMON_GLSL` and puts them before `SCENE_GLSL`.

### Panes of glass

```js
import { createStage } from './gl/stage.js';

const stage = await createStage(canvas, {   // null without fast WebGL 2
  room: () => ({ margin: 128, gap: 64 }),   // CSS px the layout leaves free, for the signs
});
const pane = stage?.addPane(element, {      // its size and position are re-read every frame
  radius: 22,                               // CSS px
  mask: 'wipe',                             // 'wipe' | 'none'
  seed: 3,                                  // different drops per pane
  frame: (dt, now) => ({
    fog: 0.45,                              // 0…1, already eased by the caller
    textBand: { x, y, w, h },               // or null; drops stay sparse behind it
    rebead: 'slow',                         // 'slow' | 'fast'; fast fogs over old wipes at once, for a new text
    brush: { from: [x, y], to: [x, y] },    // or null; this frame's finger stroke, about 40 px wide
    glow: [1, 0.58, 0.2],                   // RGB 0…1, light behind the current word
    reading: {                              // or null
      word: { x, y, w, h },                 // or null, while the text scrolls back to its start
      line: { x, y, w, h },                 // or null; no line, no wiping
      wiperX: 120,
      wiper: 'moving',                      // 'moving' | 'resting' | 'hidden'
      shiftY: 0,                            // whole px the text moved up since the last frame
    },
  }),
});
pane?.remove();
```

All of these are CSS pixels from the pane's top-left corner, y down. The stage converts them for the shaders and skips panes that are far off screen.

- The glass follows the pane's own `opacity`, `visibility` and `transform`. It does not see an ancestor's opacity, so fade the pane itself.
- Move panes from a clock `update` handler, not a CSS transition, or the text can run a frame ahead of the glass.
- `brush` and wiped lines need `mask: 'wipe'`.
- The canvas lowers its resolution when frames get slow, and tries again later.

### Reading panes

```js
import { createReader } from './reader.js';

const reader = createReader(element, {      // element holds .reader-text; the reader fills it with words
  text, loop: 'loop',                       // 'loop' | 'once'
  onFinish: () => {},
});
reader.play(); reader.pause(); reader.setText(text); reader.restart();
reader.speed = 1.5;                         // 1 is normal speaking pace
reader.state;                               // 'playing' | 'paused' | 'finished'
reader.reading();                           // the `reading` object above, or null when finished; call once per frame, from `frame`
reader.textBand();
```

A reader updates itself on the clock's `update` phase and stops advancing while it is off screen. Screen readers get the whole text once, not word by word.

### Wiping

```js
import { attachWipe } from './wipe.js';

const wipe = attachWipe(pane);
wipe.takeBrush();                           // the `brush` above, or null; call once per frame, from `frame`
```

### Where the look differs from the app

| Thing | App | Site | Why |
|---|---|---|---|
| Glass | Smoked violet over whatever is behind it | The same violet, but light enough for blurred city lights to show | There is a city to show |
| Wiped glass | Clear but slightly darker | The city comes back into focus, clearly brighter, with its lights held back so text stays readable | The site can see what is behind the glass, and wiping reveals the scenery |
| Finger | About 16 px | About 40 px | Same reason |
| Fog while reading | 0.45 | 0.62 | Something to wipe |
| Hovering a pane | Clears the fog | Does nothing (cards still clear when they open) | It hid fresh wipes |
| Glow behind the current word | 0.26 | 0.17 | Amber on amber was hard to read here |

## The Speakable sample

The "Speakable" text in the second demo is real output of the app, in `src/js/demos/speakable-text.js`. To change it, edit `tools/speakable-sample/reply.md` and run `tools/speakable-sample.sh`. It needs cue-tip in `/Applications` with an Anthropic key saved, and makes one small API request. The wording differs a little on every run.
