# Prevent crashes during speech fallback and text processing

- Word alignment stays within each speech request. A word from the next request can no longer push the fallback offset past the current text.
- Markdown restores inline code in one pass so literal placeholder characters cannot repeatedly expand the text in previews or playback.
- Inworld playback orders saved speech cues and skips invalid UTF-16 offsets. The saved history stays intact.

The standalone regression checks in `Tests/PlaybackTextTests.swift` cover all three cases.
