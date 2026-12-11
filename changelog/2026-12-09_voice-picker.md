# Voice picker

## What changed

- **Voice picker in two places**, kept in sync: a "Voice" submenu in the menu bar menu and a small pop-up at the end of the floating bar's control row.
- **Voices:** Aoife (new default), Evelyn, Heather, Indi, Joanne, Seraphine, Tahlia, Sarah. All eight were checked against Inworld's List Voices API; the IDs equal the display names.
- **Preview:** picking a voice speaks "Hi, I'm <name>. This is how I sound." Each preview is one paid Inworld request. No preview while an item is loading, playing or paused.
- **Persistence:** saved in `UserDefaults` under `voice`.
- **One voice per item:** an item that is already playing keeps the voice it started with; the new voice applies from the next item.

## Files

| File | Change |
|---|---|
| `CueTip/Voice.swift` (new) | `Voice` enum and `VoicePreview` |
| `SpeechService/main.swift` | Envelope takes `voice`; allowlist; unknown voice returns 400; missing voice means Aoife |
| `CueTip/InworldSpeech.swift` | `stream(_:voice:onEvent:)` passes the voice to the helper |
| `CueTip/PlaybackController.swift` | `voice`, `selectVoice`, `.voiceChanged` event |
| `CueTip/StatusItemController.swift`, `CueTip/FloatingBarController.swift` | The two pickers |
| `docs/spec.md`, `README.md` | Voice is no longer fixed to Sarah |

## Behaviour change to know about

- The default voice changed from Sarah to Aoife.

## Hook report ("nothing in the queue")

- Not reproduced. The Stop hook fires in a fresh Claude Code session, the socket answers `{"status":"queued"}`, and a test message sent through `on-stop.sh` appeared in the queue window.
- Likely cause: the queue is in memory only, and the app was restarted several times this evening while testing the glass, which empties it. Turns that finish while the app is down are dropped silently by design.

## Verified / not verified

- Verified: build; helper speaks with a named voice, rejects an unknown one, and works with no voice; the bar shows the picker.
- Not verified: how the previews sound, and the menu bar submenu on screen.
