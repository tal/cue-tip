# Review fixes: wipe blade NaN, pane toggle losing place, wipe restart flash

Found by `/code-review` on the working tree.

| Area | Bug | Fix |
|---|---|---|
| `Glass/RainGlass.metal` switch-wipe blade | `pow(x, 2.0)` on negative bases (`ahead - 6`, `ahead - 11`, `ahead + 1`). Metal fast-math `pow` is `exp2(y*log2(x))`, so NaN over most of the pane during pass 1 | Square by multiplying |
| `FloatingBarController.dismiss()` (toggle hotkey, menu bar, close button) | `playback.stop()` defaulted to `.discard`: a paused item went back to `.unplayed` and lost its `resumeOffset` | `playback.stop(.keepAsPaused)`: reading still stops, the item resumes from the same word |
| `ReadingPaneDriver.prepareSwitchWipe` | New text arriving during pass 1 re-snapshotted the live text view, which held the previous, never-shown text. The pane flashed it whole, then wiped it off | While `.takingOff`, keep the current snapshot and pass going; the newest text simply replaces the hidden one |
