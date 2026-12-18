# Collapse the reading pane to its grip

- **Double-click the top bar** of the reading pane ("voices-in-my-head") to collapse it to a 100×30pt pill holding only the grip bar, with fully rounded ends (15pt radius) and the bar centred. The name, model pop-up, text and controls are hidden. Double-click anywhere on the pill to open the pane again. The model pop-up keeps its own clicks.
- **Auto-collapse:** after an item finishes or is stopped, the pane collapses after a delay set in **Settings → Playback → Collapse Reading Pane**: 5, 10, 15 (default) or 30 seconds, 1 or 5 minutes, or never. Saved in `UserDefaults` as `readingPane.collapseAfter` (`PaneCollapse` enum).
  - Pausing or starting playback cancels the countdown. If the pointer is over the pane when it runs out, it waits another full delay.
  - The pane opens again when the next item loads or plays.
- **Where it collapses to:** the pane shrinks around the grip and keeps its top edge. If it is within 16pt of a screen edge (flicked panes sit 12pt in), it stays against that edge instead, so a pane in a corner folds into that corner. Opening reverses the same anchoring.
- The resize is animated, or instant under Reduce Motion.
- The saved position is always the open pane's origin, worked out with the same anchoring, so the pane opens in the same place at launch. Clamping to the screen and flick-to-corner now use the pane's current size.
- The header, text and controls live in one container view (`PaneChromeView`), fixed at the open pane's size and kept on the grip. Collapsing hides that one view; the shrinking pane clips it instead of squeezing it, so there are no Auto Layout conflicts and the reading text is never re-measured at the pill's width. Clicks on the container's empty space fall through to the grip and glass.
- The rain glass freezes on its last frame once the pill settles, and runs again when it opens, so a collapsed pane costs no GPU time.
- `GlassController` reads the corner radius from the effect view's layer for the renderer, exposes the glass `animation` (running/frozen) and `hitKind(for:)`, and has `setGripTopInset(_:)` to centre the grip on the pill. The double-click uses the same control test as the wipe gesture, and a header layout guide instead of inset arithmetic.
- Flick-to-corner now shares the collapse's `resize(to:animation:)`, so the frame-source and save-origin steps live in one place.
- The Playback settings pane is 60pt taller to fit the new picker.

## Corrections during the work

- The padding around the bar was halved on request: 28pt on the sides and 13pt above and below. It had been 56pt and 26pt, which made a 156×56 pill. The first try came out 36pt tall, because the content guide's 18pt top and bottom insets set a minimum height. The container view (below) removed that constraint problem for good.
- A `/simplify` pass replaced the first approach: hand-toggled "open-only" constraints and a list of views hidden one by one. It became the container view, reused `VerticalSide` and the flick animation path, and simplified the pill-size formula to `(bar + hit) / 2 + outerInset`.
- The first version collapsed only in height, to a full-width strip that still showed the name and model. On request it now collapses in width too, folds into the corner or edge it sits against, and hides the name and model.
- An early check run seemed to show a bottom-edge pane collapsing to mid-screen. This was a test artifact: `defaults write` had silently rejected a `{x, y}` value without `-string`, so the run used a stale saved position. With the value written correctly, the middle, bottom-edge and bottom-right corner cases all anchor as intended.

## Verification

- Built with `xcodebuild`. For the checks, a temporary, uncommitted launch hook called the same `setPaneSize(.collapsed)` that the double-click uses. The hook was removed and the app rebuilt.
  - The middle case kept the grip centre and the top edge.
  - The bottom-right corner case kept the right and bottom edges.
  - Neither logged Auto Layout conflicts. The final pill measured 100×30 in both. After the `/simplify` pass, a corner run went open → collapsed → open and returned to the same 660×300 frame, with the header and controls laid out as before.
- The double-click gesture itself has not been clicked in the running app yet.

## Fixes from `/code-review`

- **Double-clicking the grip bar did nothing.** The `/simplify` pass had reused the glass's control check, and that check counted the grip as a control. Two things broke: the open pane ignored double-clicks on the bar, and the pill reopened only from the 5pt above or below it. `GlassController.HitKind` now has a separate `.grip` case. The wipe still ignores the grip. A double-click toggles on the grip or the glass, while header buttons and pop-ups keep their clicks. On the pill, a double-click anywhere opens it.
- **An interrupted resize ran stale completions.** A completion could freeze the rain on an open pane, or show the controls on the pill. `resize` now counts generations, so only the latest resize finishes: it switches `frameSource` back, saves the origin and runs its completion.
- **Errors could be hidden on the pill.** A `.failed` status now cancels the collapse countdown and opens the pane, like loading and playing do, so the error in the status line can be read.
- **A frozen pill could show a blank or stretched image.** This happened when it collapsed while hidden, or moved to a screen with a different scale. Replaced the frozen/running passthrough with `GlassController.Activity`. `.still` draws one frame and then freezes. The view's `onFrameStale` (size, scale or visibility change) wakes it for one more frame, as the response cards already did.
- Checked with a temporary hook, since removed, that sent synthetic double-click events through the panel's real `sendEvent` path. It also ran the race and hidden-collapse sequences. All six expectations held, and a pill collapsed while hidden drew its rain once shown. A real, physical double-click still hasn't been tried. Known nit: a resize that interrupts another one anchors from the frame part-way through the animation, so the pane can drift by 1pt.
