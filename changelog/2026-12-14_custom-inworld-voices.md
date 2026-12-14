# Custom Inworld voices

## Asked for
- Add Sarah to the Inworld voices. **She was already there.** Sarah has been in both the app's list and the helper's allowlist since v1 (`bd7f3a8`), so nothing changed.
- A freeform option for typing in any voice.

## Change
| Where | What |
|---|---|
| `SpeechEngine` | New `customVoices: CustomVoiceSupport` (`.accepted(prompt:)` / `.unsupported`) and `customVoice(id:)`. By default an engine supports neither. |
| `InworldSpeech` | Inworld and Inworld Flash take any ID made of letters, digits, `_` and `-`, up to 128 bytes. A listed ID returns the listed voice. |
| `SpeechModel.savedVoice` | A saved ID that isn't in the list is kept as a custom voice, if the engine accepts it, so it survives relaunch. |
| Settings → Speech | A **Custom voice** field under the voice picker for models that accept custom IDs. Return selects the ID; a malformed one shows an error. The picker gets an item for a custom voice that's selected. |
| Floating bar | Unchanged: it already listed the current voice even when the model's list doesn't have it. |
| Helper (`SpeechService/main.swift`) | It checked voices against a fixed allowlist, which would have rejected every custom ID. It now checks the shape instead (`isValidInworldVoiceID`), using the same rule as the app. |

## Verified
- Build succeeded, including the helper.
- Debug helper: `Sarah` and `default-abc__my_clone` get as far as the key check; `bad voice!` → `400 invalid voice ID`.
- Not tested: speaking with a real cloned voice ID; the Settings UI hasn't been looked at in the running app.
