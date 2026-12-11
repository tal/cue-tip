# Rainglass phase 2: reading text on the glass

The floating bar's pane now shows the spoken text over the rainy glass (from `rainglass-queue.html` / `rainglass-design.md`). The text is in Avenir Next. A glow sits behind the current word and a line wiper clears the condensation behind the voice. Clicking a word seeks to it.

## What changed

| Area | Change |
|---|---|
| Pane | 660 x 300 panel; text box 600 x 208 (insets 30/30/30/62); controls bar 38pt tall, 12pt from the bottom |
| Text (`ReadingTextStyle.swift`) | `AvenirNext-Regular`, falls back to the system font, not bundled. 22pt by default; line height 36/22 x size; tracking 0.01em |
| Word looks | Upcoming: white at 74%. Spoken: full white. Current: #ffd08a with an amber glow shadow. 0.25s fades |
| Layout (`WordLayout.swift`) | Word and line rects read once from TextKit 1 and rebuilt only on text, width or size changes. Word indices are `WordAligner.wordRanges(in:)` indices |
| Driver (`ReadingPaneDriver.swift`) | Per-glass-frame tick: current word, fades, and auto-scroll that keeps the spoken line on row 2 (`dt*5` ease, dt capped at 0.05, whole points). Produces `GlassReadingInput`. Wheel scroll pauses auto-follow for 3s. Top and bottom edge fade of 14 and 18pt |
| Glass shaders | Mask stamping by the line wiper, with a tunable arc. Ridge, and a dark line just behind it on the wiped side. Word glow scaled by `glowStrength`. The whole mask shifts by `shiftY` as the text scrolls |
| Glass controller | `readingProvider` (called once per frame), `onClick` (mouse-up without a drag) |
| Playback | `AlignedWord` carries `index` and `end`. Adds `currentWordTiming()` and `restart(fromUTF16Offset:)` (re-synthesis from the clicked word). From idle, `togglePlayPause()` replays the last item |
| Panel | A click makes the non-activating panel key (no app activation); Space toggles play/pause |
| Tuning panel | Adds text size 16–30, upcoming opacity 0.4–1, glow strength 0–2, wiper arc 0–32, and line wiper On/Off (`GlassFeature`, key `glass.lineWiper`). "Copy values" includes them |
| README | Tuning table for the new controls, plus a new "Reading pane" section (click, Space, drag, scroll) |

## Decisions (approved by the user)

- Glow only while playing (off when paused, loading or idle).
- Paused: ridge off, but the cleared band keeps being stamped at the frozen wiper position. Fog returns faster when paused (`pausedFogReturnRate` 6).
- Line wiper Off = each word clears all at once, no ridge (same as Reduce Motion).
- Click a word = seek by re-synthesis and play, from any state. Space from idle or finished replays from the first word.
- Phase 1 drop-size formula and tuned values left alone. Notifications and the switch (sweep) wipe were not built; the sweep uniforms stay stubbed off.

## Review fixes (three reviewers: shader, logic, scope)

| Finding | Fix |
|---|---|
| Idle click and Space-from-idle unreachable: the pane was blanked when playback cleared its text | The pane keeps the last text until a new item starts (`FloatingBarController.refreshText`) |
| Clicking word 0 while playing word 50 showed no feedback until audio arrived | Restarts of the active item are always anchored, including at word 0 (`StreamStart.anchoringFirstWord`) |
| Colour fades re-laid-out text every frame (storage edits invalidate TextKit 1 layout) | The colour is now a layout-manager temporary attribute, set every frame. The shadow is written to storage only at 1/3, 2/3 and the end of each fade |
| Stray keys beeped while the panel was key | Plain keyDowns other than Space are swallowed; ⌘ shortcuts still pass through |
| Wiper swept the anchor word, then swept it again after a seek | Progress is held at 0 while the anchor placeholder (`start == end`) is the current word |
| Replay from idle used the voice of the previous item | Idle and failed replays use the voice picked now; seeks within an active item keep its voice |
| A skipped or unfinished line tail stayed fogged | When the voice moves forward a line, the previous line is stamped to its end for one frame |
| Resting fingers or sideways swipes paused auto-follow | Only `scrollingDeltaY != 0` pauses it |
| Without Metal, fades and scroll lagged a word | Fallback ticks snap the looks and the scroll, and skip the glass input |
| Without Metal, clicks never reached `onClick` | `handleForwarded` uses the effect view's coordinates when there is no glass view |
| A dropped frame lost its `shiftY` | The renderer carries an unapplied shift over to the next frame |
| The uniform layout check was assert-only and checked stride only | Now `precondition`s on stride plus `offset(of:)` checks (brushMode 64, arcDepth 80, motionMode 112, glowStrength 136) |
| Stale 560 x 132 comments in `GlassShaderCommon.h` | Updated to 660 x 300 |

## Approximations

- The current word's look has a single shadow; the mock's second dark shadow is dropped.
- Tracking is 0.01em; the mock uses 0.005em.
- The fades are exact for the colour. The shadow fades in three steps.
- The mask shift applies to the whole pane, as in the mockup, so finger wipes outside the text box scroll with it.

## Not verified at runtime (the app was not launched)

- Everything visual: Avenir Next rendering, glow and wiper pixel alignment with the text, edge-fade direction, and whether the ambient shadow draws.
- That layout-manager temporary foreground colours override the stored colour during fades, and that the three-step shadow looks smooth.
- Space reaching the key panel; swallowed keys not beeping. Whether ⌘ shortcuts behave as expected while the panel is key.
- Click-to-seek end to end, including the restart audio and the replay from idle.
- The previous-line tail stamp (it delays the new line's first stamp by one frame).
- Known gap, not changed: a bar that was shown for playback still hides itself when the item finishes, so Space and click-from-idle need the bar opened with the hotkey (⌃⌥⌘B). Nothing gives keyboard focus back to the user's app; they have to click their own window.

## Follow-up: pane stays up after an item finishes

- `FloatingBarController` no longer hides the pane when playback goes idle. It stays until the user hides it (it still auto-hides after a failure).
- This also makes click-to-seek and Space replay reachable after an item finishes.

## Follow-up: words stay spoken after a full play-through

- Bug: when an item finished, playback cleared its word state and the pane reset every word to the dim upcoming look, so it read as unfinished.
- Fix: `PlaybackController.lastEnding` (`PlaybackEnding` enum) records a play-through; `ReadingPaneDriver` then keeps every word spoken.
- Not confirmed on screen at the time of writing.

## Follow-up: audio cut off before the end

- Bug (pre-existing in `MP3StreamPlayer`): the drain was reported when the audio queue had consumed its last buffer, which is before that audio is heard. Playback was then torn down and the tail was cut, more noticeably at 2x.
- Fix: `finish()` flushes the queue, and the drain is reported only once the playback clock passes the end of the enqueued audio plus 0.2s (or the clock stalls for 1s).
- Checked: a short item still finishes and goes idle, and its words stay white. Not checked by ear.
- Seen and not fixed: with a two-line text the first line sits half under the top fade once the item ends.

## Follow-up: scrolling behaves like a regular text view

- The spoken line is held at the centre of the text area (was the second row). At the start and end the scroll pins to the top and bottom.
- Removed the extra document padding that let the last line scroll up to row two.
- Added an 18pt top and bottom text inset so the first and last lines sit clear of the edge fades when pinned.
- Checked with temporary logging on an 8-sentence item: target was line centre minus half the clip height, clamped to 0 and to the document end.
