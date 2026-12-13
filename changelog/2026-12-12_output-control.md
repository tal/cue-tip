# One enum for what a speech model can control

- New `OutputControl` enum (`SpeechService/OutputControl.swift`), shared by the app and the helper. Each `SpeechModel` declares one case in `outputControl`:

| Case | Models |
|---|---|
| `steeringTags` | Inworld |
| `soundTags` | Inworld Flash |
| `emotionPresets` | Cartesia. Declared only: cue-tip does not send an emotion yet. |
| `none` | ElevenLabs (on `eleven_multilingual_v2`), Kokoro, Siri, System Voice |

- It replaces `RewriteDelivery` and the checks for a specific Inworld model in playback. The helper's rewrite request takes `control` instead of `delivery`.
- Behavior is the same: only Inworld is sent steering tags, and only Inworld Flash gets rewrites written without them.
- Rewrites for Flash are now also told to put bracketed text into plain words, because every rewrite goes through the tag parser again.
