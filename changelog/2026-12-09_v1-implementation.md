# v1 implementation (spec in docs/spec.md)

Four units were built in parallel against shared contracts, then integrated into one app.

## What was built

| Unit | Files | Scope |
|---|---|---|
| A | `QueueModel`, `QueueStore`, `SocketServer`, `plugins/` | Queue model and store, Unix socket server, `yapsody` plugin (Stop hook) and `tal-local` marketplace |
| B | `SpeechService/main.swift`, `InworldSpeech`, `RewriteService`, `MarkdownStrip` | Helper protocol v2 (speak + rewrite, NDJSON), Haiku rewrite, deterministic markdown strip fallback |
| C | `MP3StreamPlayer`, `PlaybackController`, `WordAligner`, `FloatingBarController` | Chunked streaming playback, rate 0.75–2×, word highlighting, floating bar |
| D | `AppDelegate`, `AppCoordinator`, `StatusItemController`, `HotkeyManager`, `TextCapture`, `QueueViewController` | Menu bar shell, hotkeys, selection/clipboard capture, main window |

## Integration decisions

- Registered the 12 new Swift files in the app target (file refs `…30–3B`, build files `…40–4B`).
- **Sandbox off:** app `ENABLE_APP_SANDBOX = NO`; removed `CODE_SIGN_ENTITLEMENTS` from both helper configs. `SpeechService.entitlements` stays on disk and in the group.
- **Menu bar app:** `INFOPLIST_KEY_LSUIElement = YES` in Debug and Release. No usage-description keys (Accessibility/CGEventPost need none).
- No Frameworks phase edits: Carbon, ApplicationServices, AudioToolbox and AppKit auto-link via imports.
- Scheme: kept `CUETIP_BACKEND_ENV_FILE`; added `CUETIP_OPEN_WINDOW_AT_LAUNCH=1`, disabled.
- The project built on the first integrated attempt with no Swift errors or warnings.

## Findings verified by units

- **Inworld word timebase is `stream`** (unit B, live probe): word times kept rising across 14 upstream messages (0 → 7.54 s) and never reset. Recorded in `SpeechService/main.swift`.
- **Inworld returns whitespace/empty "words"** (`" "`, `". "`, `""`); the helper passes them through and `WordAligner` must skip them.
- **AudioQueue clock runs in media time** (unit C, scratch harness): at PlayRate 2.0 `sampleTime` advances ~2 media seconds per wall second, so `currentTime = sampleTime / sampleRate` with no integration across rate changes. Paused behavior not checked.
- **The sandboxed helper traps at launch** (exit 133) with `app-sandbox` + `inherit`, which confirmed removing its entitlements.

## Bugs found and fixed during integration

- **Second process stayed alive** when the binary was launched directly while another instance owned the socket. It added a duplicate status item and its hotkeys could not register. `AppCoordinator` now, on `.alreadyOwned`, asks the running instance to reopen (which shows its floating bar, matching the spec's relaunch rule) and quits. `SocketServer.stop()` is a no-op for a non-owner, so the owner's socket is not unlinked.

## Verified at integration

- Build succeeds; `LSUIElement` is in the built Info.plist; the embedded helper runs unsigned without trapping.
- Socket created at `~/Library/Application Support/CueTip/cuetip.sock`, mode `srw-------`, parent dir `drwx------`.
- Hook script: no socket → exit 0, no output, ~10 ms warm; throwaway listener → exactly one valid JSON line (UTF-8 and quotes intact); `agent_id` set → nothing sent.
- Live app: hook payload and a direct message get `queued`; version 99 gets `rejected: unsupported version`.
- `kill -9` then relaunch: stale socket is replaced and serves again. Normal quit unlinks the socket. `SIGTERM` does not unlink (no `applicationWillTerminate`); the next launch cleans it up.
- Helper `rewrite` without `ANTHROPIC_API_KEY` → `{"status":428,"message":"ANTHROPIC_API_KEY is not set"}`.

## Not yet verified (needs UI or keys)

- Tink sound and sidebar item, rewrite "failed" display, fallback marker on Play.
- Live speech at 2×, word highlighting in the bar, bar position persistence.
- Hotkeys with the window closed; Accessibility prompt and ⌘C fallback.
- Anthropic rewrite end to end (`ANTHROPIC_API_KEY` is not in `.env` yet).
