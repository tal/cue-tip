# Reading pane: no model picker, tighter top padding

- Removed the speech-model picker from the reading pane's header. You can still pick the model in Speech settings. The header now shows only the item name, the grip and the X.
- Deleted the code that only the pickers used: `refreshVoice`, `modelPicked`, `fill`, `refreshPickerAvailability` and the pop-up `configure`. `.voiceChanged` is now a no-op in `FloatingBarController`.
- The open pane's top padding now matches the collapsed pill.
  - The grip used to sit `outerInset` (18pt) below the top edge. Its bar was 26pt down, twice the pill's 13pt.
  - The new `gripTopInset` (5pt) is used in both states, so the bar is 13pt from the top whether the pane is open or collapsed.
  - The grip no longer shifts when the pane folds or opens.
  - The header and the text above it moved up by 13pt. The text area grew by the same amount.
- Since the inset no longer changes, removed `GlassController.setGripTopInset` and its stored constraint. `install(…, gripTopInset:)` sets the inset once.
- The side and bottom padding stays at `outerInset` (18pt).
