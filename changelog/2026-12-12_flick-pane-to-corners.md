# Flick the voices-in-my-head pane to a corner

- A trackpad flick on the reading pane animates it to the screen corner in the flick's direction (`FloatingBarController.trackFlick` / `flick`).
  - Sideways flick → flips left/right; up/down flick → flips top/bottom; the other side is kept.
  - A flick = a scroll gesture whose momentum begins after ≥ 24 pt of finger travel; direction is normalised for natural scrolling.
  - Over the reading text, only sideways flicks count, so vertical scrolling of the text still works.
  - Mouse wheels (no gesture phase) never move the pane.
  - Corners sit 12 pt inside the screen's visible frame; the final origin is saved like a drag.
- `FloatingBarPanel` now forwards `.scrollWheel` events to a `scrollTap` without swallowing them.
- README gesture table and spec updated.

## Fix after the first try

- The first build moved nothing: `panel.animator().setFrameOrigin(_:)` doesn't animate or move an `NSWindow`. Now it animates `setFrame(_:display:)`, the window's animatable frame.
- Added `os.Logger` debug lines (subsystem `cue-tip`, category `flick`) for each scroll event, candidate and move.
- Checked with synthetic trackpad gestures (CGEvent scroll phases + momentum): sideways flicks reached the left and right corners, and an up/down flick on the controls row reached the top. Each landed 12 pt in from the visible frame.
