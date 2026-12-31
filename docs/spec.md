# cue-tip — spec (v1)

Built from `intent.md` plus an interview on 2026-12-09. This document resolves the intent's open questions; where it disagrees with `intent.md`, this spec wins.

## Summary

cue-tip is a menu bar macOS app (macOS 14+, AppKit) that keeps a history of text to listen to, saved on disk. The **yapsody** Claude Code plugin sends each finished turn's last assistant message over a Unix domain socket. cue-tip rewrites it into speakable prose with Claude Haiku as soon as it arrives, and plays it through the selected speech model (Inworld by default) when you choose it. The **voices-in-my-head** floating bar highlights each word using the speech model's word timestamps.

## Decisions

| Area | Decision |
|---|---|
| App shell | Menu bar extra, no Dock icon. The main window opens on demand. |
| Minimum OS | macOS 14 |
| Transport | Unix domain socket owned by the app, protected by file permissions |
| App not running | The hook drops the item silently. It never launches the app or blocks Claude. |
| Hook payload | The last assistant message from the `Stop` event |
| Hook packaging | A **yapsody** Claude Code plugin that bundles the `Stop` hook |
| Same session, new turn | Each turn is a new item, grouped under its session in the sidebar |
| Rewrite model | Claude Haiku, run when the item is enqueued |
| Rewrite modes | Per item: **Full** (translate the format, keep all content) or **Summary**. The user switches between them. |
| Rewrite failure, or still running at Play | Play a rules-based markdown strip of the original and mark the item |
| Speech model | Picker above the voice picker: Inworld (default), Inworld Flash (added 2026-12-12), Cartesia, ElevenLabs, Gemini and Gemini Flash-Lite (added 2026-12-26), Kokoro (on device), Siri (macOS's own Siri voices, through a private API kept in the helper), System Voice (the standard macOS voices; `.apple` in code). The System Voice takes over, with a notice, when the selected model cannot speak. Added 2026-12-11. |
| API keys | Inworld, Cartesia, ElevenLabs, Gemini and Anthropic keys are entered in Settings (each speech key with its model; Gemini and Gemini Flash-Lite share one key) and saved in `~/.config/cue-tip/secrets.toml` (mode `600`; in `UserDefaults` until 2026-12-31). Environment variables and `.env` files work as fallbacks. |
| Persistence | Saved forever to `~/Library/Application Support/<bundle id>/history.json` until the user removes items (added 2026-12-16). |
| Settings | In `~/.config/cue-tip/config.toml`, which the app reads at launch and on `cue-tip config read`, and writes after every change. `UserDefaults` is the app's working copy, and the only home of per-Mac state such as window positions and caches (added 2026-12-31). |
| Auto-play | None by default. Everything waits in the queue. An opt-in **Auto-Advance** setting (off by default) opens the next waiting response when one finishes naturally. A new arrival never auto-opens when idle. |
| Enqueue signal | A short, subtle sound. No notification and no badge. |
| Other sources | Global hotkey to read the selection, clipboard, and a paste box in the window |
| Playback controls | Play/pause, skip and stop, global hotkeys, speed control |
| Voice | Picker (Settings and floating bar), remembered per speech model. Inworld: Aoife (default), Evelyn, Heather, Indi, Joanne, Seraphine, Tahlia, Sarah, or any voice ID typed in Settings → Custom voice (letters, digits, `_`, `-`, up to 128 bytes; the helper checks the same shape instead of an allowlist, added 2026-12-14); `inworld-tts-2`. Inworld Flash: the same voices; `inworld-tts-2-flash`. Added 2026-12-09. |
| Word timing | Word timestamps from the speech model, in seconds from the start of each request's audio |

## Components

### 1. yapsody (Claude Code and Codex plugin)

- Ships as a Claude Code plugin and a Codex plugin (`hooks/hooks.json` and `hooks/codex.json`). One script (`scripts/forward.sh`) handles their hooks and tags each message with `hook`:

| Hook | `hook` | `text` |
| --- | --- | --- |
| `Stop` | `stop` | the last assistant message |
| `Notification`, `permission_prompt` only | `permission` | the notification message, e.g. "Claude needs your permission to use Bash" |
| `PreToolUse`, `AskUserQuestion` only | `question` | each question followed by "Options: A, B, or C." |
| `PermissionRequest` (Codex) | `permission` | "Codex needs your permission" with the reason, else the command or tool |
| `PreToolUse`, `request_user_input` only (Codex) | `question` | as for `AskUserQuestion` |

- `source` is `claude-code` or `codex`.

- Anything from a subagent (`agent_id` set) is not queued.
- The hook reads the hook input JSON and writes one JSON line to the socket. The card's raindrop is coloured by `hook` (amber, coral, pink).
- If the socket is missing or the connection is refused, the hook exits 0 at once and prints nothing. It has a hard timeout of about 1 s and never fails the Claude turn.

**Message (one JSON object, newline-terminated):**

```json
{
  "version": 1,
  "source": "claude-code",
  "hook": "stop",
  "session_id": "…",
  "project_dir": "/Users/…/proj",
  "transcript_path": "…",
  "text": "last assistant message",
  "created_at": "2026-12-09T12:00:00Z"
}
```

### 2. Socket server (in the app)

- The socket path is `~/Library/Containers/by.tal.cue-tip/Data/Library/Application Support/CueTip/cuetip.sock` for the sandboxed build. It sits at the same relative path under the user's Library for an unsandboxed dev build. The plugin tries both.
- The socket file has mode `0600`. Only the user's own processes can connect.
- The app removes a stale socket on launch and unlinks it on quit.
- Each connection carries one message. The app validates `version` and rejects payloads over 1 MB. A missing `hook` means `stop` (older plugins); an unknown one is rejected.
- The app replies with `{"status":"queued"}` or `{"status":"rejected","reason":…}`. The hook ignores the reply.
- A message with a `command` comes from the `cue-tip` command (added 2026-12-31): notifications, reading text, playback, status, windows and config. The reply's `status` is `done`, with a `message`, `state` or `items`, or `rejected`. README → Command line lists the commands.

### 3. History

```swift
enum ItemSource { case claudeCode, codex, selection, clipboard, paste, script }
enum RewriteMode { case full, summary }
enum RewriteState { case pending, ready, failed }
enum PlayState { case unplayed, playing, paused, played }
enum TextVersion { case speakable, original }

struct QueueItem {
  let id: UUID
  let source: ItemSource
  let sessionID: String?      // Claude items only
  var title: String?          // script items only
  let projectName: String?    // last path component of project_dir
  let createdAt: Date
  let original: String
  var rewrites: [RewriteMode: RewriteResult]  // RewriteResult carries RewriteState and text
  var selectedMode: RewriteMode   // default .full
  var playState: PlayState
  var resumeOffset: Int?          // set only while paused partway and not current
}
```

- The History window's sidebar is navigation: **History** (with the unread count) at the top, the **Settings** button at the bottom. The right side shows the selected page.
- The History page has the paste box (full width) above one flat list, newest first. Each row shows the project name (or the source), the time, a short preview and tags (summary, original, rewriting…, rewrite failed, fallback). There is no detail pane: voices-in-my-head shows the text. Mode, version, rewrite retry, copy, read state and removal are in the row's context menu.
- **Read state:** `ReadState` is `.unread` for `.unplayed`/`.playing` and `.read` for `.paused`/`.played`. Read rows are dimmed.
- Clicking a row selects it and plays it. Clicking the current row toggles play/pause; while it is still loading, a click cancels it. The second click of a double-click is ignored. Arrow keys only move the selection. Return plays, Delete removes.
- **Persistence:** `QueueStore(history: .standard)` loads `history.json` (`{version, items}`) at launch and saves after changes (debounced 0.5 s, flushed at quit, written atomically). An unreadable file is moved aside as `history.unreadable-<ts>.json`. On load, `.playing` becomes `.paused` and a pending rewrite becomes failed ("Stopped when cue-tip quit").
- Items loaded at launch (`restoredIDs`) get no response cards and are skipped by Auto-Advance.
- Project colours and thread labels for cards are stored in `UserDefaults` under `responseCards.palette`.
- **Paused partway:** switching to another item while one is playing or paused past the start marks it `.paused` with a `resumeOffset` (a word offset captured before teardown) plus the spoken text it points into. Resuming plays from the offset; if the spoken text changed, it restarts from the top. Explicit stop and failure leave no offset.

### 4. Speakable rewrite

- On enqueue, the app starts the **Full** rewrite with Haiku. **Summary** is generated the first time the user selects it, and the result is cached on the item.
- **Full:** keep all information. Turn tables, lists, paths and inline code into natural spoken prose. Describe long code blocks instead of reading them.
- **Summary:** a short spoken summary of the outcome.
- **Delivery:** both rewrites carry Inworld steering tags such as `[say warmly with an upbeat pace]` and `[reset]`, chosen by Haiku from the meaning of the message. `SpeechMarkup` separates them from the text, so the tags reach Inworld but are never displayed, counted or highlighted. Original and fallback text is spoken without steering. The other speech models get the text without tags, also when the System Voice takes over from Inworld. While Inworld Flash is selected, Haiku is asked for rewrites without tags, because Flash ignores them. Each speech model declares what it supports as one `OutputControl` case (`SpeechService/OutputControl.swift`): `steeringTags` (Inworld), `soundTags` (Inworld Flash), `emotionPresets` (Cartesia, not sent yet) or `none` (ElevenLabs, Gemini, Gemini Flash-Lite, Kokoro, Siri, System Voice; Gemini gets clean text with no cues). Rewrites and speech requests follow that case.
- **Fallback:** if Play is pressed while the rewrite is `pending` or `failed`, play a deterministic markdown strip of the original. The item shows a "fallback" marker.
- The original text is always kept and can be played via **Original**.
- The API call runs in the bundled helper, as Inworld calls do today, so the app never holds keys.

### 5. Playback

- Streaming MP3 from Inworld, via the existing `SpeechService` helper. Since 2026-12-11 every speech model feeds `SpeechPlayer`, which takes MP3 or PCM.
- **Speed control:** 0.75× to 3×. Models with a speed setting (Inworld, Cartesia, ElevenLabs, Kokoro) are asked for as much of it as their range allows; Gemini has none, so it is always asked for 1, and the player (AudioQueue time-pitch) plays each request's audio at the rate divided by the speed it was made at. A change applies at once through the player; requests after it are made at the new speed.
- **Fallback:** when the selected model fails, the System Voice speaks from the first word that had not arrived, and the window shows which model failed and why. The saved model does not change. Stop, skip, pause and seek never trigger it. If the System Voice fails too, playback stops with an error; there is no second fallback.
- **Auto-advance (setting, default off):** with it off, playback stops when the item ends. With it on, a natural finish (not skip or stop) opens the oldest unplayed item, else the oldest paused one. It is driven by its own natural-finish event.
- Changing the item, the text version or the rewrite mode cancels the current stream. This is the current behavior.
- **Global hotkeys (defaults to choose during implementation):**

| Action | Hotkey |
|---|---|
| Play/pause | TBD |
| Skip (stop and mark played) | TBD |
| Stop | TBD |
| Read selection | TBD |
| Read clipboard | TBD |
| Toggle floating bar | TBD |

### 6. voices-in-my-head (floating bar)

- A non-activating, always-on-top panel (`NSPanel` with `.nonactivatingPanel`) that never takes focus.
- **It shows when:**
  - playback starts
  - the toggle hotkey is pressed
- It hides when playback ends, unless the user opened it by hotkey.
- Launching the app again while it is already running opens the history and settings window instead.
- It is draggable and remembers its position between launches (in `UserDefaults`, separate from the queue).
- A trackpad flick (a scroll gesture that ends in momentum, at least 24 pt of finger travel) animates it to the screen corner in that direction, 12 pt from the visible-frame edge. Sideways flips left/right and up/down flips top/bottom, keeping the other side. Over the reading text only sideways flicks count, because up/down scrolls the text there. Mouse wheels never move it. The new corner is saved like a drag.
- It highlights the current word using the speech model's word timestamps, matched against the text being spoken.

### 6a. Response cards

- Glass cards stack at the right edge of the reading pane's screen. The stack shows up to six cards, with up to three of the newest waiting turns per project. A card fades out a set time after its response arrives (45 seconds by default; 15 seconds to 15 minutes, or until opened, in Settings → Playback). The countdown pauses while the Mac is locked or asleep. The response stays in History.
- Cards use the reading pane's rainy-glass shader and settings (`CueTip/Glass/CardGlass.swift`), with an 18pt corner radius, at 30 frames per second. Cards never animate at rest: a card draws only while its fog eases (opening or closing it) and briefly when its settings, size or visibility change, then freezes on its last frame. A tucked card has the paused pane's fog; an open card has the hovered pane's. Cards have no wipe gesture. Reduce Motion and Reduce Transparency apply as in the pane.
- The outer band is coloured by project. The inner band cycles through three colours for successive turns in that project.
- Cards enter tucked and stay 94pt tall. Hover or keyboard focus widens the card to show as many lines of the original response as fit. The glass panel controls peek width (68pt) and expanded card width (340pt).
- Clicking a card loads the response into the pane as before. A finished item's card leaves; the item stays in the store and the History window.
- Paused-partway items can return as peeking cards with "paused · m:ss left" within their original on-screen time.
- Every card has an 18pt × button at its top left, inside the tucked peek. The × is pinned to that spot on screen: as a card slides out it stays put and ends up near the expanded card's top right (card width − peek width + 7pt from the card's left), and the expanded header row stops 8pt short of it. Only while a card enters or leaves does it ride along at the card's left edge. The top-left corner around it (the × plus 6pt, short of the icon) never expands a tucked card; elsewhere a tucked card expands after the pointer rests on it 120 ms (at most 400 ms), and an open card stays open 150 ms after the pointer leaves so moving to the next card hands off at once. Click: clear this card. Press and hold (0.5 s): a menu with Clear This One, Clear All, Clear All and Pause for 5 Minutes. Cleared items stay in the store; playing one again undoes its dismissal. During a pause (wall-clock 5 minutes) arriving responses are cleared on arrival and stay cleared afterwards; the menu bar offers Resume Response Cards. The same three are VoiceOver custom actions.
- Keyboard: ⌃⌥⌘R focuses the newest card; Up/Down move, Return/Space open, Delete clears (focus moves to the next card), Escape gives up focus.

### 7. Other sources

- **Selection hotkey:** reads the selected text from the frontmost app and enqueues it as `.selection`. It then starts playing at once, because the user asked for it explicitly.
- **Clipboard:** a hotkey and a menu bar item enqueue the clipboard text and play it.
- **Paste box:** a full-width text box at the top of the History page with an **Add** button and a **Make speakable with Claude** checkbox (`RewriteChoice.rewrite` / `.skip`). Skipped items have no rewrites and play the stripped original.
- The speakable rewrite applies to every source, except pasted text with the checkbox off.

## Principles (from intent)

- **Optional by default:** nothing plays without the user's action, except the explicit "read selection" and "read clipboard" commands.
- **Never steal focus:** the menu bar app and the non-activating panel never take focus. The hotkeys never activate the window.
- **Readable, not literal:** the Haiku rewrite does the work, with the rules-based strip as the fallback.

## Risks and open items

| Item | Note |
|---|---|
| Sandbox vs. reading the selection | The Accessibility API (`AXUIElement`) is not available to sandboxed apps. Reading the selection may require dropping the sandbox or using a simulated ⌘C plus the pasteboard. Decide before building. |
| Socket path length | `sun_path` is limited to 104 bytes. The container path is close to that limit for long usernames. A short symlink or `$TMPDIR` may be needed. |
| Hotkey defaults | Choose the bindings and check them for conflicts. A settings UI may come later. |
| Speed | Decided (2026-12-14): each model's own speed setting within its range, and local time-stretch for the rest. The player tracks the speed of each request's audio, so a change needs no new request. |
| Key UI | A future Settings pane, probably backed by the Keychain, will replace `.env`. |
| Summary threshold | Summary is on demand only. There is no automatic length threshold in v1. |

## Out of scope for v1

- Auto-play on arrival (Auto-Advance on finish is a setting, see Playback)
- ~~A persistent queue or history~~ (added 2026-12-16)
- ~~A voice picker~~ (added 2026-12-09)
- System notifications and badges (in-app response cards were added 2026-12-10)
- `SubagentStop` items
- A Services menu entry
