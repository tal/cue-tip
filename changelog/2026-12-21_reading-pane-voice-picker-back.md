# Reading pane: voice picker is back

- Put the voice picker back at the end of the voices-in-my-head bottom bar, after the speed controls (`FloatingBarController`). It was removed on 2026-12-20 (`2026-12-20_reading-pane-slim-controls.md`).
- It works as before: it lists the selected model's voices, puts older Apple voices under **Other Voices**, stays in sync with Settings and plays a short sample of the voice you pick.
- It is off while a response is loading, playing or paused, because a response keeps the voice it started with. The tooltip says so.
- The skip and stop buttons and the model picker stay removed. Models are picked in **Settings → Speech**, and the README no longer says the floating bar has them.
- Restored `SpeechVoice.pickerVoices`, which adds a typed voice ID to the list.
