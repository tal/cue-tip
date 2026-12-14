# Speech models use their own speed setting

## Asked for
- For every model but Apple's, use the model's own speed setting and let the app make up the rest.
- Raise the app's top speed to 3×.

## Ranges
| Model | Setting | Range used | Source |
|---|---|---|---|
| Inworld, Inworld Flash | `audioConfig.speakingRate` | 0.8 – 1.5 | API reference documents 0.5 – 1.5 and recommends above 0.8. Live calls show both models take it. |
| Cartesia (`sonic-3.6`) | `generation_config.speed` | 0.6 – 1.5 | Documented for Sonic-3 and later. It's "guidance, not a strict multiplier", and Professional Voice Clones ignore it. |
| ElevenLabs (`eleven_multilingual_v2`) | `voice_settings.speed` | 0.7 – 1.2 | The API reference gives no bounds. Live calls: 0.6 and 1.3 are rejected with 400. |
| Kokoro | `speed:` (FluidAudio) | 0.5 – 2.0 | No documented bounds; the model divides phoneme lengths by it. Capped at 2 for quality. |
| Apple, Siri | none used | 1 | Siri's private request has `setRate:` with an unknown scale. |

## Change
| Where | What |
|---|---|
| `SpeechEngine` | `speedRange` (nil by default) and `speed(for:)`; `stream` takes a `speed`. |
| `SpeechPlayer` | `beginRequest(speed:)` records the speed of each request's audio. The queue plays at `rate / speed` of the audio being heard, and switches as each request begins. |
| `PlaybackController`, `VoicePreview` | Ask the engine for `speed(for: rate)` on each request. `maxRate` is 3. |
| Helper | Envelope `speed` (0.5 – 2, default 1) is sent as Inworld `speakingRate`, and as Cartesia `generation_config` and ElevenLabs `voice_settings` when it isn't 1. |

## Verified
- Build succeeded, with no warnings in the changed files.
- AudioQueue time-pitch plays at 2.5× and 3×, measured by its clock.
- Player harness: 6 s of audio at speed 1 and then 6 s at speed 1.5, with rate 3, advanced 3.0 and then 2.0 media seconds per second.
- Live requests through the debug helper, audio saved and not played (same two-sentence text; speed-up = length at 1× / length):

  | Model | Asked | Got |
  |---|---|---|
  | Inworld TTS-2 | 0.8 / 1.5 | 0.79 / 1.48 |
  | Inworld Flash | 0.8 / 1.5 | 0.82 / 1.53 |
  | ElevenLabs | 0.7 / 1.2 | 0.73 / 1.28; 0.6 and 1.3 → HTTP 400 |
  | Kokoro (FluidAudio 0.18.6, `af_heart`) | 0.5 / 2 / 3 | 0.49 / 1.92 / 2.25 |

  Word timings tracked the audio at every speed. Kokoro at 3 gains little over 2, which supports the cap at 2.
- Not tested: Cartesia (no key saved), and listening in the app.
