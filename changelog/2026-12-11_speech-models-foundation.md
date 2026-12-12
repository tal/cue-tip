# Speech models: selector, shared engine interface and Apple fallback

Foundation for several speech models. Cartesia, ElevenLabs and Kokoro are stubs in this change; they fail cleanly and Apple speaks.

## Added

| Area | Change |
| --- | --- |
| Models | `SpeechModel` enum: Inworld (default), Cartesia, ElevenLabs, Kokoro, Apple. Saved under `speechModel`. |
| Voices | Remembered per model. Inworld keeps the old `voice` key, so saved voices carry over. |
| Engines | `SpeechEngine` protocol: audio and word events, word times in seconds from the start of that request's audio. |
| Player | `SpeechPlayer` replaces `MP3StreamPlayer`. `SpeechAudioDecoder` turns MP3 or PCM into 48 kHz mono. |
| Fallback | Apple takes over at the first word not yet delivered. The bar names the model that failed and why. The saved model does not change. If Apple fails too, playback shows the error and stops. |
| UI | Model selector above the voice picker in Settings, the status menu and the floating bar. Key fields for Cartesia and ElevenLabs. A Kokoro download row. |
| Project | FluidAudio pinned to exactly 0.18.6. Helper target split into several files. |

## Learned and corrected

- The old player dropped audio that arrived after the queue ran dry, because the AudioQueue clock kept running. The new player stops its output and starts it again when more audio arrives.
- Apple can send word markers before its first audio buffer. The first version of `AppleSpeech` dropped them, which lost the first word's highlight in some runs. They are now held until the audio format is known.
- Debug needs `ONLY_ACTIVE_ARCH = YES`. Without it the app built for two architectures and the package for one, so `import FluidAudio` failed. Release stays universal.
- `project.pbxproj` has no section markers, so edits that look for them do nothing and report no error.

## Open

- FluidAudio takes the unsigned app from about 2 MB to 37 MB, before the Kokoro model download.
- An unsigned archive succeeds and contains only the app. Signing, notarization and export were not run.
- If a model fails after sending audio whose words it never reported, Apple restarts that chunk, so some speech repeats.
