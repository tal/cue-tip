# Speech models and the Apple fallback: final pass

This entry covers joining the parts together. Each part has its own entry of the same date: `speech-models-foundation`, `cartesia-elevenlabs-speech`, `kokoro-speech` and `siri-speech`.

## What cue-tip does now

- A speech model picker sits above the voice picker: Inworld (default), Cartesia, ElevenLabs, Kokoro, Siri, Apple.
- Each model remembers its own voice. A saved Inworld voice from before this change is kept.
- When a model fails, Apple reads on from the first word that had not arrived, and the window says why. The saved model does not change.
- Speed is applied by the player, so it works the same for every model.

## Fixed in this pass

| Problem | Fix |
|---|---|
| Core Audio blocks for about 0.5 s when a queue is stopped or disposed. This ran on the main thread, so the highlight froze and skipped words after a stop, switch or seek. The old MP3 player did the same. | `SpeechPlayer.releaseQueue()` pauses the queue and disposes it off the main thread |
| A connection refused with a bare `POSIXError` was shown as "The speech helper failed (status 502)" | The helper reports 503, so the app says the service can't be reached |
| An environment variable left from testing could change which framework the helper loaded for Siri | Removed |

- My own mistake: I emptied `SpeechPlayer.swift` while editing it, and restored it from a copy made just before. The restored file was compared with a second copy before the fix was applied.

## Licenses

- `CueTip/ThirdPartyNotices.txt` ships in the app. It covers FluidAudio and its bundled code, the Kokoro model and its Core ML conversion, and Misaki.
- better-say has no license. It was only a reference; none of its code was copied.

## Checked

The app itself was not launched, because a copy was already in use. Test programs were built from the app's own source files instead.

| Check | Result |
|---|---|
| Clean Debug and Release builds | Pass. One warning, in `AppCoordinator.swift`, which this work did not change |
| Release archive | Contains only `cue-tip.app`; both programs are universal, minimum macOS 14.0; the signature is valid ad hoc and with a development identity plus hardened runtime |
| Scripted engines: late events after a stop, switch, seek or skip; failure in the first and a later chunk; failure while paused; Apple failing too | Pass; no word lost, repeated or out of order |
| Real Kokoro, Apple and Siri: 0.75x, 1x, 2x, stop, skip, seek, pause, resume, two chunks joined, switching Kokoro to Siri | Pass |
| Inworld, Cartesia, ElevenLabs with no key, and with a made-up key and the network blocked | Apple takes over with the right reason |
| Cartesia and ElevenLabs parsers, on fixtures built from the official docs | 51 of 51 |

## Not verified

- No live call to Inworld, Cartesia or ElevenLabs. For Cartesia and ElevenLabs this leaves the audio format, the framing and the start point of word times unconfirmed.
- Nobody listened to the Kokoro or Siri output.
- Only macOS 27.0.1 on Apple silicon was used: not macOS 14 to 26, and not Intel.
- The menus and Settings were not clicked in the running app.
- No Siri voice was downloaded through cue-tip.
- Developer ID signing, export and notarization were not run.

## Known limits

- Siri voices use a private Apple API, which a macOS update can break. Apple then takes over.
- ElevenLabs' default voices expire on 2026-12-31. The list is read from the account, so a saved one may stop working.
- If a model fails after sending audio but before sending its word times, that speech is repeated.
- The next part of a long text loads up to 90 s early, so the fallback notice can appear before the voice changes.
- The app grew from about 2 MB to 37 MB.
- `Package.resolved` in `CueTip.xcodeproj/project.xcworkspace/` is new and must be committed, because it pins FluidAudio.
