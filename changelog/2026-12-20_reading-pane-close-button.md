# Reading pane close button

- Added an `xmark` button to the right end of the expanded reading pane's header strip (`FloatingBarController`).
- Hiding the pane yourself now stops playback (`playback.stop()`) through the new `dismiss()`. That covers the X button, the toggle hotkey and the menu bar toggle.
- The pane hides itself a few seconds after a playback failure. That path still calls plain `hide()` and doesn't call `stop()`.
- `stop()` doesn't trigger auto-advance, which only runs when an item finishes on its own. So the next item doesn't start and reopen the pane.
- The model pop-up now sits to the left of the X instead of against the pane's edge.
- The X is an `NSButton`, so the glass treats it as a control: clicking it doesn't wipe the glass, and a double-click on it doesn't collapse the pane.
