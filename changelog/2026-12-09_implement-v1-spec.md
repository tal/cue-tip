# Implement the v1 spec (docs/spec.md): final review pass

Companion to `2026-12-09_v1-implementation.md`, which covers the main build. This entry records the open-item decisions in one place and the fixes from the final review pass.

## What was implemented

| Area | Files |
|---|---|
| Menu bar shell (`.accessory`, `LSUIElement`, lazy main window, relaunch shows the bar) | `AppDelegate.swift`, `AppCoordinator.swift`, `StatusItemController.swift` |
| Unix socket server and Claude Code Stop hook | `SocketServer.swift`, `plugins/yapsody/` |
| In-memory queue grouped by project | `QueueModel.swift`, `QueueStore.swift`, `QueueViewController.swift` |
| Haiku rewrite (Full / Summary) via the bundled helper, plus the markdown-strip fallback | `RewriteService.swift`, `MarkdownStrip.swift`, `SpeechService/main.swift` |
| Streaming playback, chunking, rate, word highlight | `PlaybackController.swift`, `MP3StreamPlayer.swift`, `InworldSpeech.swift`, `WordAligner.swift` |
| Floating bar "voices-in-my-head" | `FloatingBarController.swift` |
| Global hotkeys, selection and clipboard capture | `HotkeyManager.swift`, `TextCapture.swift` |

## Open-item decisions

| Item | Decision |
|---|---|
| Sandbox | Off for the app and the helper. AX and CGEventPost need Accessibility and do not work sandboxed. A helper with `inherit` under an unsandboxed parent traps at launch. `SpeechService.entitlements` stays on disk, unused. |
| Selection reading | AX `kAXSelectedTextAttribute` first. Otherwise a simulated ⌘C, with the pasteboard snapshotted and restored (300 ms wait). Prompts for Accessibility on first use. While untrusted: beep, plus a status line in the bar. |
| Socket path | `~/Library/Application Support/CueTip/cuetip.sock`. Falls back to `/tmp/cuetip-<uid>/` (mode 0700) if the path is 104 bytes or longer. The plugin tries the container path, then Application Support, then /tmp. |
| Socket lifecycle and protocol | Socket mode 0600, a live owner is detected, stale files are unlinked. One message per connection, 2 s deadline, 1 MiB cap, one JSON reply line. |
| Hook sender | A bash wrapper around `/usr/bin/perl` (core modules only). 1 s alarm, always exits 0, skips subagents and empty turns. |
| Hotkeys | Carbon, Ctrl-Opt-Cmd + P / N / . / S / V / B. A key that fails to register shows "(unavailable)" in the menu. No rebinding UI. |
| Speed | Local AudioQueue time-pitch rate, 0.75–2.0× in steps of 0.25. The helper always sends Inworld `speakingRate` 1. |
| Haiku | `claude-haiku-5-5`, called in the helper (op `rewrite`), key from env or `.env`. A truncated or refused rewrite fails, and the item uses the fallback. |
| Helper protocol v2 | stdin JSON envelope `{op, mode?, text}`. stdout NDJSON events `audio`, `words` + `timebase`, `text`, and a terminal `status`. |
| Long text | 3,500-UTF-16 chunks split at paragraph, then sentence, then whitespace. They stream in order through one player, with word times offset by the audio already enqueued. |
| Word timestamps / audio clock | A live probe showed the timebase is `stream`. A harness showed `sampleTime` is in media time at 2×. |
| Play/pause, stop vs skip, cancel rules, enqueue sound, rewrite concurrency | As in the spec decisions: no auto-advance, at most 2 rewrites at once, Tink only for Claude and paste items. |

## Final review pass: fixes

| Finding | Outcome |
|---|---|
| **Major:** the highlight froze after paths or hyphenated compounds | **Fixed.** `WordAligner` used `.byWords`, while Inworld reports whitespace-delimited words. It now splits on whitespace, normalises to lowercase alphanumerics, and drops tokens with no alphanumerics. The highlight is trimmed to the alphanumeric core. Recovery: each consecutive miss widens the search window by 6 tokens (capped at 64), so one TTS expansion ("twenty twenty six" for "2026") cannot stall the chunk. Verified in a scratch harness: the path case, the `state-of-the-art` case and the number-expansion case all track correctly. |
| Playback errors were invisible with the window closed | **Fixed.** The bar now hides on `.idle` only. On `.failed` it stays up with the failure message, then hides after 4 s if it is still showing for playback and still failed. |
| SIGPIPE could kill the app on a helper that had already died; stdin write blocked the main thread | **Fixed.** `signal(SIGPIPE, SIG_IGN)` runs in `AppDelegate.main`. The stdin write and close moved to a global queue. |
| Adding pasted text stopped playback | **Fixed.** `selectionChanged(origin:)` stops playback only for `.user` (table) changes. Programmatic selection (paste box, auto-select on insert or remove) never stops it. |
| The fallback marker was never cleared | **Fixed.** Each play sets the marker from the text actually played (`.usedFallback` or `.none`). `teardown(.restore)` (stop and fail) restores the marker from before the play, together with `playState`. **This changes an earlier decision:** the marker now reflects the most recent completed or skipped play, not "ever used the fallback". |
| Full rewrites risked truncation and timeouts | **Fixed, unverified live.** The helper now streams (`stream: true`, SSE `content_block_delta`/`message_delta`), sets `output_config.effort: "low"`, and raises `max_tokens` to 32,000 for Full and 4,096 for Summary. Timeouts are 90 s idle and 600 s total. A `refusal` stop reason now also fails with 422. |
| SIGTERM and SIGINT left the socket behind | **Fixed.** Dispatch signal sources call `NSApp.terminate`. Verified: launched the built app, sent `kill -TERM`, and the socket was unlinked. |
| The playback rate is persisted, though the spec only lists the bar position | **Kept on purpose.** `playbackRate` in UserDefaults is a user preference, not queue content, and the speed decision asked for it. The queue itself stays in memory only. |

## Verified

- `xcodebuild … CODE_SIGNING_ALLOWED=NO build` → `** BUILD SUCCEEDED **`, with no new warnings in the edited files.
- The aligner harness, as described above.
- SIGTERM unlinks `cuetip.sock`.
- The helper `rewrite` op without `ANTHROPIC_API_KEY` still returns `{"status":428,...}`.

## Unverified / follow-ups

- The streaming Anthropic rewrite has not run against the live API, because `.env` has no `ANTHROPIC_API_KEY`.
- Whether Inworld really splits words on whitespace only, for example for em-dashes with no surrounding spaces. A token such as `foo—bar` would be one token in the text, and it might be two Inworld words. The widening window recovers from this, but that one word won't highlight.
- Everything in the "Not yet verified" list of `2026-12-09_v1-implementation.md`: live 2× speech and highlighting, hotkeys with the window closed, the Accessibility prompt and the ⌘C fallback, the Tink sound, and the fallback marker in the UI.
- The SIGPIPE path was not reproduced against a crashing helper. The fix relies on standard EPIPE semantics.
