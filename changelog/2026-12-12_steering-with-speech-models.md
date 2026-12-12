# Inworld steering alongside the other speech models

- Rebased the speech models onto the Inworld steering tags.
- Only Inworld receives steering tags. Cartesia, ElevenLabs, Kokoro, Siri and Apple get the clean text, also when Apple takes over partway through an Inworld response.
- Tags are now dropped from word timings in `InworldSpeech`, not in `WordAligner`. The other models do say literal `[bracketed]` words, and skipping those in the aligner would have left them without a highlight.
- `SpeechMarkup.swift` got new IDs in the Xcode project, because both branches had used the same two for different files.

## With the menu bar cleanup

- The cleanup moved playback settings out of the menu bar, so the **Speech Model** and **Voice** submenus are gone from it too. Both pickers are in **Settings → Playback** and on the floating bar.
- The Playback settings pane is taller again, to fit the speech model rows and the Glass Tuning row together.
