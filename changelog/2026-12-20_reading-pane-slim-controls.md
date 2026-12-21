# Reading pane: slimmer bottom bar

- Removed the skip and stop buttons and the voice picker from the reading pane's bottom bar (`FloatingBarController`).
- The bar now shows play/pause, the status label and the speed controls (− / rate / +). The play/pause button still switches its icon with playback state.
- You can still pick a voice in Speech settings (`SpeechSettingsView`).
- Without the stop button, closing the pane (the X or the toggle hotkey) is the way to stop reading. See `2026-12-20_reading-pane-close-button.md`.
- The model picker's disabled tooltip said "Stop reading…", which pointed at the removed stop button. It now says to change the model once the item finishes, or to close the pane to stop reading.
- Deleted code that only the removed controls used: `skipClicked`, `stopClicked`, `voicePicked` and `addOtherVoices`.
