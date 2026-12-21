# Click pauses first, then seeks

## Changed
- `ReadingPaneDriver.click(at:)`: a click on the reading text while playing now **pauses** instead of seeking.
- A click while the audio is loading does nothing, matching Space and the play/pause button (review finding: it used to seek again, so a fast tap to pause right after a seek re-seeked).
- The next click (paused, idle or failed) keeps the old behaviour: seek to the clicked word and play.
- A click while paused that misses every word resumes from where it stopped.
- README controls table updated to match.

## Notes
- Clicks outside the text area (header strip, controls) are unchanged, so the header's double-click collapse doesn't pause playback.
