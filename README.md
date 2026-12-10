# cue-tip

A macOS menu bar app that reads Claude Code replies, selections and clipboard text aloud. Requires macOS 14 or later and Xcode 15 or later.

## Build and run

Open `CueTip.xcodeproj`, select the **cue-tip** scheme, and run. Or, without a signing team:

```sh
xcodebuild -project CueTip.xcodeproj -scheme cue-tip -configuration Debug -derivedDataPath build CODE_SIGNING_ALLOWED=NO build
CUETIP_BACKEND_ENV_FILE="$PWD/.env" build/Build/Products/Debug/cue-tip.app/Contents/MacOS/cue-tip
```

- The app has no Dock icon (`LSUIElement`). It lives in the menu bar.
- Launching it again while it runs shows the floating bar instead of starting a second copy.
- Dev aid: the scheme has a disabled `CUETIP_OPEN_WINDOW_AT_LAUNCH=1` variable that opens the main window at launch.

## Keys (`.env`)

The bundled helper (`CueTipSpeechService`) reads keys from its environment, then from `NAME=value` lines in the file named by `CUETIP_BACKEND_ENV_FILE`. The Xcode scheme points at the repository's ignored `.env`. Keep it at mode `600`.

| Key | Used for | Without it |
|---|---|---|
| `INWORLD_API_KEY` | Text-to-speech (Inworld, Sarah, `inworld-tts-2`) with word timestamps | Play fails with "Add INWORLD_API_KEY to .env" |
| `ANTHROPIC_API_KEY` | Speakable rewrite (`claude-haiku-5-5`), full or summary | Rewrite shows failed (428); Play reads a locally stripped version and marks it as a fallback |

## Menu bar

| Item | What it does |
|---|---|
| Play / Pause / Resume | Plays the selected or newest unplayed item |
| Skip | Stops and marks the item played |
| Stop | Stops and restores the item's previous state |
| Read Clipboard / Read Selection | Enqueues the text and plays it at once |
| Show voices-in-my-head | Toggles the floating bar |
| Speed | 0.75× to 2× in 0.25 steps (remembered) |

The main window lists items grouped by Claude session, with a detail pane, a Speakable/Original switch, a paste box with **Add**, and playback controls.

## Hotkeys

All use Control-Option-Command and work with the window closed.

| Action | Keys |
|---|---|
| Play/pause | ⌃⌥⌘P |
| Skip (stop and mark played) | ⌃⌥⌘N |
| Stop | ⌃⌥⌘. |
| Read selection | ⌃⌥⌘S |
| Read clipboard | ⌃⌥⌘V |
| Toggle floating bar | ⌃⌥⌘B |

A hotkey already taken by another app is marked unavailable in the menu.

## Accessibility prompt

Read Selection needs Accessibility access: it reads the selection through the AX API and falls back to a simulated ⌘C (the clipboard is restored afterwards).

- The first press shows the system prompt. Grant access in System Settings → Privacy & Security → Accessibility.
- Until it is granted, the floating bar shows "Grant Accessibility access to cue-tip to read selections".
- Unsigned dev builds get a new identity per build, so access may need re-granting after a rebuild.

## Claude Code plugin (`yapsody`)

The plugin's Stop hook sends each finished main-agent turn to the app over a Unix socket at `~/Library/Application Support/CueTip/cuetip.sock` (mode `600`). The app plays a soft Tink and adds the item. The hook always exits 0 silently, even if the app is not running. Subagent turns are skipped.

- Try it for one session: `claude --plugin-dir /path/to/cue-tip/plugins/yapsody`
- Validate: `claude plugin validate /path/to/cue-tip/plugins/yapsody`
- Install permanently, inside Claude Code:
  ```
  /plugin marketplace add /path/to/cue-tip/plugins
  /plugin install yapsody@tal-local
  ```

## Why the sandbox is off

The app is not sandboxed (`ENABLE_APP_SANDBOX = NO`), and the helper has no entitlements.

- A sandboxed app cannot post synthetic key events (the ⌘C fallback) or read other apps' selections via Accessibility in a useful way.
- The socket must live at a fixed path the hook can find, outside a container.
- A helper with `app-sandbox` + `inherit` entitlements traps at launch (exit 133) under an unsandboxed parent.
