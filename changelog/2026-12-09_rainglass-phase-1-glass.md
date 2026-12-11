# Rainy glass, phase 1, on the floating reading pane

Ported the glass look from the `rainglass.html` mockup onto the floating bar as a Metal overlay on top of the real behind-window blur. Text rendering, queue, hook and TTS logic, `HotkeyManager` and `AppCoordinator` are untouched. Nothing was committed.

## What changed

| Area | Change |
|---|---|
| Glass shader | Bead layers (cells 30/16/8), running drops, condensation fog, frost haze, tint, rim and specular light, wiped-glass look, linen grain, edge light, Reduce Transparency "smoked" mode. Output is premultiplied `float4(C, 1-K) * coverage`. |
| Wipe | Finger-wipe mask (`r16Float`, ping-pong) that rebeads over time (default 7 s). Wipe starts after 4 pt of drag. Buttons, scrollers and the grip are excluded; labels count as glass. |
| Pane | Now borderless and non-activating, 560x132, 22 pt continuous corners, rounded `maskImage` so blur and window shadow follow the corners, effect view pinned to `.vibrantDark`. |
| Drag | Top 120x20 pt grip strip moves the window (`GripView`, accepts first mouse). `isMovableByWindowBackground` is off. |
| Playback | Exhaustive switch on `PlaybackStatus`: loading and playing map to playing; paused, idle and failed map to pausedOrIdle (fog is 1.6x denser when paused). Hover over the pane thins fog to 0.35x. |
| Accessibility | Reduce Motion: clock stops (beads freeze) and running drops are hidden. Reduce Transparency: near-opaque smoked glass. Both re-read on `accessibilityDisplayOptionsDidChange`. |
| Power | `MTKView` starts paused, follows window occlusion (seeded on attach), dt is clamped on resume. |
| Tuning | Option-Command-D floating non-activating panel with 8 sliders, Reset and Copy values. Ships in all builds (no `#if DEBUG`). Hotkey is Carbon; registration failure is logged with `NSLog`. |
| Fallback | If there is no Metal device or no `default.metallib`, only the grip is installed and the plain blur remains. |

## View hierarchy

Before:

```
FloatingBarPanel (titled, utility, movable by background)
└─ NSVisualEffectView (12 pt layer corner radius)
   └─ column (labels, scroll view, controls)
```

After:

```
FloatingBarPanel (borderless, non-activating, mouseEventTap forwards left-mouse events)
└─ NSVisualEffectView (.vibrantDark, behindWindow, rounded maskImage, 22 pt continuous corners)
   ├─ RainGlassView (MTKView, hitTest = nil)      <- added by glass.install
   ├─ GripView (top 120x20 pt)                    <- added by glass.install
   └─ column (labels, scroll view, controls)      <- unchanged, added after install so it sits on top
```

## Files

| File | Status | Notes |
|---|---|---|
| `CueTip/Glass/RainGlass.metal` | added | Vertex and fragment shaders; approximations documented at the top |
| `CueTip/Glass/WipeMask.metal` | added | Compute kernel for the mask; wiper and sweep branches are stubs |
| `CueTip/Glass/GlassShaderCommon.h` | added | Shared structs and enums for both `.metal` files (file ref only, found by same-folder `#include`) |
| `CueTip/Glass/GlassUniforms.swift` | added | Swift mirrors of the shader structs, enums, `GlassMetrics` |
| `CueTip/Glass/GlassRenderer.swift` | added | Pipelines, mask textures, clock, per-frame encode |
| `CueTip/Glass/RainGlassView.swift` | added | `MTKView`, hover tracking, occlusion pause |
| `CueTip/Glass/GlassController.swift` | added | Owns glass, grip, settings, tuning panel and hotkey; wipe gesture; fog easing |
| `CueTip/Glass/GlassSettings.swift` | added | Parameters, `UserDefaults` keys `glass.*`, store with observers |
| `CueTip/Glass/GlassTuningPanel.swift` | added | Slider panel, Reset, Copy values |
| `CueTip/Glass/GlassTuningHotkey.swift` | added | Option-Command-D via Carbon |
| `CueTip/Glass/GripView.swift` | added | Drag handle |
| `CueTip/FloatingBarController.swift` | touched | Borderless panel, `mouseEventTap`, rounded mask, `.vibrantDark`, `glass.install(in:textBand:)`, shadow invalidation on show |
| `CueTip.xcodeproj/project.pbxproj` | touched | New `Glass` group, 11 file refs, 10 build files (8 swift, 2 metal) |
| `README.md` | touched | Metal toolchain note and a "Glass tuning panel" section |

## Approximations versus the mockup

| Mockup | Here | Why |
|---|---|---|
| Refraction samples a displaced, inverted backdrop | Each bead darkens the real blur (`beadDarkness`, rim) plus a faked inversion term (darker at top, lighter at bottom); specular and lower-rim light kept | The shader never sees the backdrop without Screen Recording. The shader works on K (scale) and C (add) terms only. |
| Tint is `soft * .74` | Overlay alpha: base K = 1 - tint (default .26) | Affine overlay on the real blur |
| Blur strength slider | `frost` = uniform milky haze (K to .55, grey C) | `NSVisualEffectView` has no blur radius |
| Drop shadow drawn in the page | System window shadow, invalidated on show | The shadow follows the rounded `maskImage` |
| Edge density falloff 8..80 pt (300 pt pane) | End scaled to `min(80, .3 * paneHeight)`, about 40 pt at 132 pt | The pane is much shorter than the mockup |
| `#text` box | `scroll.convert(scroll.bounds, to: glassView)`, re-read every frame | Tracks layout changes |
| Reduce Motion multiplies time by 0 (beads snap to t=0 layout) | Clock stops, beads freeze in place; running drops hidden | Avoids a visible snap |
| Rebead decays an RGBA8 mask in 1/255 steps | `r16Float` mask decays continuously by `dt / rebeadSeconds` | Same look through `ss(.12, .75)` |
| Bead darkness fixed (.80 factor, .6 rim) | One slider drives both: `rimStrength = clamp(.6 + (.80 - beadDarkness) * 1.5, .15, .95)` | Added tuning control |
| No drop-size or running-drop-frequency controls | Both added (bead radius scaled by `dropSize / .67`, clamped to .33; running drops use the frequency instead of .5) | Added tuning controls |
| Pixel constants | Treated as points; `[[position]]` divided by backing scale, `q = float2(pos.x, drawableH - pos.y) / scale` | Retina |
| Clock wraps | Never wrapped (a wrap pops every bead); float precision degrades slowly over many hours | Acceptable trade |

## Stubbed for later phases

- Current-word bokeh glow: `wordMode`, `wordRect`. Code ported, off.
- Line wiper: `wiperMode`, `wiperX`, `lineRect`, blade ridge in the fragment shader and the wiper branch in `WipeMask.metal`. Off.
- Full-pane sweep: `sweepMode`, `sweepX`, mask only. Off.
- Text-scroll mask shift: `shiftY`, always 0.
- All of these are fed from enum-backed uint mode fields (`GlassFeature.off`) and are never switched on in phase 1.

## Learned or corrected

- The named mockup `rainglass-queue.html` did not exist. `rainglass.html` was ported instead.
- Label text colour was dynamic, so it would be unreadable over a dark glass tint. The effect view is pinned to `.vibrantDark` so the pane is always dark.
- The project defines no `DEBUG` flag, so `#if DEBUG` gating for the tuning panel and hotkey would have silently compiled it out everywhere. They ship in all builds by decision.
- A failable `init?(frame:)` cannot coexist with `NSView.init(frame:)`, so `RainGlassView` uses `init?(glassFrame:)`.
- The Metal toolchain is a separate Xcode component (`xcodebuild -downloadComponent MetalToolchain`); documented in the README.
- Verifier corrections applied:
  - Text band re-read every frame, not once.
  - View starts paused and seeds from occlusion state; dt clamped on resume.
  - Grip accepts first mouse and has a 20 pt hit strip.
  - Wipe exclusion only for `NSButton`, `NSScroller` and `GripView` (labels are glass).
  - Running drops hidden under Reduce Motion; no hourly clock wrap.
  - `q` y-flip and scale fixed; premultiplied output formula fixed.
  - `PlaybackStatus` switch is exhaustive with no default.
  - No `acceptsMouseMovedEvents`; hover comes from a tracking area.
- Review findings, all real and fixed:
  - Wiper ridge used `pow()` on a negative base (undefined in Metal). Replaced with explicit squares.
  - Tuning panel was never centred on first run, because `setFrameAutosaveName` returns whether the name was accepted, not whether a frame was restored. It now centres when `setFrameUsingName` finds nothing.
  - Hover stayed `.inside` after the bar was hidden with the pointer over it, leaving fog at 0.35x on return. Hover now resets to outside when the window is hidden and is recomputed from the pointer when it is shown.

## How to tune

- Press Option-Command-D to show or hide the tuning panel. It does not take focus.
- Sliders: rain, drop size, condensation, frost (blur), tint, rebead time (1 to 30 s), bead darkness, running drops. Changes apply live and persist in `UserDefaults` under `glass.*`.
- Reset restores defaults (rain .62, drop size .67, condensation .45, frost .15, tint .26, rebead 7 s, bead darkness .80, running drops .5).
- Copy values puts the current values on the pasteboard as Swift constants, to paste back into `GlassSettings`.
- If another app holds Option-Command-D, the panel cannot be opened and the app logs `cue-tip: hotkey ⌥⌘D unavailable (OSStatus ...)`.

## Verification

- `xcodebuild -project CueTip.xcodeproj -scheme cue-tip -configuration Debug -derivedDataPath <scratch>/dd CODE_SIGNING_ALLOWED=NO build` is green; Release is green with the same path. No errors and no Swift warnings. The only output is the usual `appintentsmetadataprocessor` "Metadata extraction skipped" notice.
- `Contents/Resources/default.metallib` (about 26 KB) is present and exports `glassVertex`, `glassFragment` and `wipeMaskUpdate`.
- Spot checks against the contract: view starts paused and follows occlusion, `.vibrantDark` pinned, `glass.install` runs before the column is added, `mouseEventTap` wired, shadow invalidated on show, no `acceptsMouseMovedEvents`.

## NOT verified

- The app was never launched. No runtime behaviour has been observed.
- Visual match to the mockup is unverified. Bead look, fog level, frost and tint defaults are untested by eye, and the faked refraction may read differently from the original.
- Wipe gesture, hover fog, grip drag, hotkey and tuning panel have not been exercised.
- Reduce Motion, Reduce Transparency, occlusion pause and the first-run panel centring have not been checked at runtime.
- The three review fixes were only compile-checked.
- No tests ran: the repo has no test target (schemes are `cue-tip` and `CueTipSpeechService`).
- The no-Metal fallback path (plain blur) has not been exercised.

## Follow-ups after the first build

Review fixes (landed after this entry was first written):

- `RainGlass.metal`: the stubbed wiper ridge used `pow()` with a negative base, which is undefined in Metal. Replaced with explicit squares. The path is off in phase 1.
- `GlassTuningPanel.swift`: the panel never centred on first run, because `setFrameAutosaveName` returns whether the name was accepted, not whether a frame was restored. It now uses `setFrameUsingName` first.
- `RainGlassView.swift`: hover could stay `.inside` after the bar was hidden with the pointer over it. Hover now resets when the window is hidden and is recomputed when it is shown.

First run on a Retina display:

- The condensation speckle looked like chunky pixel blocks. The mockup's `step(.62, h12(floor(q/2.6)))` was ported faithfully, but 2.6pt hard cells are 5px squares at 2x. It is now bilinearly smoothed value noise at 1.3pt with a soft threshold. This is a deliberate departure from the mockup.
- Checked by screenshot: the panel shape, grip, beads, a running drop, the edge highlight and white text all render. Wipe, hover, the tuning panel and the accessibility modes were not tested.
