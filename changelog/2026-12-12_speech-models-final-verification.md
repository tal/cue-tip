# Speech models: final verification

An independent pass that tried to break the speech-model work. It found no defect and changed no source file.

## Not recorded elsewhere

- The Cartesia and ElevenLabs helpers share one function, `relaySpeech` in `SpeechService/HelperProtocol.swift`. It sends the request, relays the decoded events and maps the error body to a status. Each vendor keeps only its request and its decoder. The 51 decoder checks pass after this change.

## Checked on 2026-12-12 (macOS 27.0.1, Apple silicon)

| Check | Result |
| --- | --- |
| Clean Debug and Release builds, Release archive (ad hoc signature) | All succeed. The archive holds only `cue-tip.app`, with the helper in `Contents/Helpers`. Both binaries are universal with minimum macOS 14.0. The only code warning is the known one in `AppCoordinator.swift` |
| Playback, fallback and stale-event tests with stand-in engines | All pass: stop, skip, seek, pause and a model switch never start the fallback; a failed chunk is finished by Apple with every word once; Apple failing shows an error once; the saved model is kept; each model keeps its voice; the old `voice` setting is still the Inworld voice |
| Cloud decoder fixtures | 51 of 51 pass |
| Real Kokoro, Apple and Siri engines, sound muted, separate home folder, network blocked | 34 of 34 pass: word times at 0.75x, 1x and 2x, pause, resume, seek, skip, two joined chunks |
| Missing key, no network, Kokoro not downloaded, Siri framework missing | Apple speaks and the reason is shown, for every model |
| Key handling | Keys go to the helper on standard input and appear only in request headers. No log line contains a key. Redirects are refused |
| Vendor docs | The Cartesia and ElevenLabs endpoints, headers, model names and response fields match the public API references |
| Kokoro on macOS 14 | The app uses FluidAudio's legacy Kokoro pipeline, which the package offers from macOS 14. Only its newer pipeline needs macOS 15, and the app does not select it |

## Still unverified

- No request was made to Inworld, Cartesia or ElevenLabs with a key. ElevenLabs stream framing and the sample format of `pcm_24000` are not stated in its API reference.
- Nobody has listened to Kokoro or Siri: the tests measure timing and loudness, not pronunciation.
- No Siri voice download was run. Only macOS 27.0.1 on Apple silicon was tested; macOS 14, 15, 26 and Intel were not.
- The full app was not launched, because a copy was already running. The selector layout in the floating bar, the menu and Settings was read in code, not seen on screen.
- Developer ID signing and notarization were not run.
