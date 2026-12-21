# New text arrives with a back-and-forth wipe

- When the reading pane gets new text (`ReadingPaneDriver.load(text:)`), a full-pane straight blade sweeps twice:
  - Pass 1 goes left to right and takes the old text off. Old text survives only ahead of (right of) the blade.
  - Pass 2 goes right to left and puts the new text on. New text appears behind the blade.
- Each pass is about 0.55 s with the mockup's easeInOut. The blade runs from -14 pt to pane width + 14 pt and back.
- Both passes clear the glass condensation where the blade crossed (wipe mask 1, water cleared).
- Audio is not delayed. The new text is in the text view immediately, so word indices always match playback; the old text is a snapshot overlay during pass 1.
- Empty pane: pass 1 is skipped, pass 2 only.
- Reduce Motion, or no recent glass frame (Metal missing, occluded, frozen glass, collapsed pane): instant swap and the wipe state is cleared.
- A `load()` during a wipe cancels it (overlay and masks removed) and starts fresh with the currently displayed text as "old".
- While the switch wipe runs the line wiper and word glow are off, so the two blades do not fight. They resume afterwards.

## Files changed

| File | Change |
|---|---|
| `CueTip/Glass/GlassUniforms.swift` | `GlassSweepDirection` and `GlassSweep` enums; `GlassReadingInput.sweep` (last property, `.none` default). `MaskUniforms` gains `sweepPrevX` (offset 100) and `sweepDirection` (104) from old padding; `GlassUniforms` gains `sweepDirection` (180). Sizes unchanged (112 / 192 bytes) |
| `CueTip/Glass/GlassShaderCommon.h` | Same layout in the header, `GLASS_SWEEP_RIGHT` / `GLASS_SWEEP_LEFT`; `static_assert`s untouched |
| `CueTip/Glass/GlassRenderer.swift` | Passes sweep x, previous x, mode and direction to both shaders; sweep stays off under Reduce Motion; tracks the last frame's blade so a pass's first frame or a direction change does not stamp a stale span |
| `CueTip/Glass/WipeMask.metal` | Texels between previous and current blade x (plus 1 pt) get mask 1 and water 0, in either direction |
| `CueTip/Glass/RainGlass.metal` | Blade drawn after the word glow: ridge, spray, highlight, sheen, and a dark rubber bar; light is reduced on smoked glass; clipped to the pane |
| `CueTip/ReadingPaneDriver.swift` | `SwitchWipe` state (`idle`, `takingOff`, `puttingOn`) driven from `glassTick(dt:)` by the clock; `SwitchWipeCurtain` handles the masks; watchdog |
| `README.md` | One line in Reading pane |

## Decisions

- Old text is a snapshot image view (clicks pass through) above the scroll view, not a second text view. The capture ignores layer masks, so the scroll view's top and bottom fade is baked into the image.
- New text is hidden by a horizontal gradient mask on the clip view's layer. The scroll view keeps its own fade mask; the clip view's layer is a sublayer, so both combine instead of replacing each other. The clip view is used because the text view's layer can be as tall as the document.
- Progress comes from `CACurrentMediaTime`, not summed `dt`, so dropped frames do not slow the wipe.
- During the wipe `glassTick` returns `.none` plus `shiftY` and the blade: no `lineRect`, ridge or word glow. Word colours and scrolling keep updating underneath.
- Keeping the glass rendering: no `FloatingBarController` hook was needed. An expanded pane is always `.live`; a collapsing pane hides its chrome at once, which makes `load()` swap instantly. A watchdog (every 0.25 s) ends a wipe if glass frames stop (for example frozen while paused).

## Bugs found in review

| Finding | Fix |
|---|---|
| Collapsing the pane mid-wipe left the blade drawn on the frozen last frame of the pill (the wipe only checked visibility at the start) | `advanceSwitchWipe` ends the wipe and sends no blade when the pane is hidden or its window is not visible |
| Nit, not fixed: if the first rendered frame of a pass is late (slow load of long text), the glass between the starting edge and the blade is not stamped, leaving a thin strip of condensation | Open. Suggested fix: seed `sweepPrevX` from the pass's origin edge, or restamp the pass start after loading |

## Not yet checked

- Builds with `xcodebuild` (exit 0). Not watched in the running app.
- Empty new text still runs both passes. Resizing during the 0.55 s does not move the snapshot. Clicking hidden words during a wipe still seeks.
