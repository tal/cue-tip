# cue-tip

A macOS menu bar app that reads Claude Code and Codex replies, selections and clipboard text aloud. Requires macOS 14 or later and Xcode 15 or later.

## Build and run

Open `CueTip.xcodeproj`, select the **cue-tip** scheme, and run. Or, without a signing team:

```sh
xcodebuild -project CueTip.xcodeproj -scheme cue-tip -configuration Debug -derivedDataPath build CODE_SIGNING_ALLOWED=NO build
open build/Build/Products/Debug/cue-tip.app
```

- The app has no Dock icon (`LSUIElement`). It lives in the menu bar.
- Launching it again while it runs shows the floating bar instead of starting a second copy.
- Dev aid: the scheme has a disabled `CUETIP_OPEN_WINDOW_AT_LAUNCH=1` variable that opens the main window at launch.
- The floating bar's rainy-glass effect is written in Metal (`CueTip/Glass/*.metal`), so the build needs Xcode's Metal toolchain. If `xcodebuild` reports that the `metal` tool is missing, install it with `xcodebuild -downloadComponent MetalToolchain`. Shaders compile into `cue-tip.app/Contents/Resources/default.metallib`. Without a Metal device at runtime, the bar falls back to the plain blur.

## Glass tuning panel

Open **Settings… → Playback** (in the History window) and click **Glass Tuning…**, or press ⌥⌘D (the default shortcut). The panel floats without taking focus. The Glass section controls rain, drop size, condensation, rebead time, bead darkness, and running drops.

| Background control | Range (default) | Effect |
|---|---|---|
| Frost | 0–1 (0.15) | Amount of uniform frosted haze |
| Backdrop dimming | 0–0.6 (0.26) | How much the glass darkens the blur behind it |
| Haze brightness | 0–0.4 (0.24) | Brightness of the frost and condensation |
| Haze warmth | −1–1 (0) | Cooler or warmer frost and condensation |
| Surface grain | 0–2 (1) | Strength of the fine glass texture |
| Edge sheen | 0–2 (1) | Strength of the rim light and top sheen |

Reading-text controls on the same panel:

| Control | Range (default) | Effect |
|---|---|---|
| Text size (pt) | 14–30 (17) | Avenir Next size, with the font’s natural line height |
| Upcoming opacity | 0.4–1 (0.74) | White opacity of words not yet spoken |
| Glow strength | 0–2 (1) | Glow behind the current word, in the highlight color (only while playing) |
| Wiper arc (pt) | 0–32 (16) | How much the squeegee's sweep bows across the pane. It swings on an arm pivoted far below the glass, so more arc means a shorter arm and a blade that leans more at the edges; 0 is a straight, upright pull. The wiped strip always stays on the spoken line plus a 7pt margin |
| Wiper lead (pt) | −24–24 (5) | How far the squeegee runs ahead of the spoken point |
| Line wiper | On / Off (On) | Off clears each word at once, with no moving squeegee or water (as under Reduce Motion) |

Response-card controls on the same panel:

| Control | Range (default) | Effect |
|---|---|---|
| Peek width (pt) | 30–160 (68) | How much of a tucked card stays on screen (68 keeps the 30pt icon visible) |
| Card width (pt) | 280–440 (340) | Width of an open card |

- Changes apply live and are saved in [config.toml](#config-file) under `[glass]`.
- **Reset** restores the defaults. **Copy values** copies the current values as Swift constants.

## Reading pane

The floating bar shows the spoken text over the glass. The spoken line stays on the second row.

| Action | Result |
|---|---|
| Click the text while playing | Pauses. While the audio is still loading, a click does nothing |
| Click a word when not playing | Re-synthesizes from that word and plays, from paused or after the item finished. A paused click that misses every word resumes |
| Space | Play / pause. When nothing is playing, replays the last item from its first word |
| Drag on the glass | Wipes the condensation |
| Trackpad flick | Sends the pane to the screen corner in that direction: sideways anywhere, up/down outside the reading text |
| Scroll | Reads ahead or back; auto-follow resumes after about 3 seconds |
| Double-click the top bar | Collapses the pane to a small pill holding just the grip bar, or opens it again. On a collapsed pane, a double-click anywhere opens it |

- Clicking the pane makes it take the keyboard (so Space works) without activating cue-tip. Other plain keys are ignored while it has the keyboard; click your own window to type there again.
- After an item finishes or is stopped its text stays in the pane until the next item starts.
- When new text replaces text already showing, a wiper blade swings in an arc (pivoted about 1.25 pane heights below the pane, like a windscreen wiper) taking the old text off left to right, then putting the new text on right to left (about half a second each). Audio is not delayed. Reduce Motion, or glass that is not rendering, swaps the text at once.
- After an item finishes or is stopped, the pane collapses to the grip pill after 15 seconds by default. It shrinks around the grip and keeps its top edge, unless it sits against a screen edge or in a corner: then it folds into that edge or corner. Change this in **Settings → Playback → Collapse Reading Pane** (5 seconds to 5 minutes, or never). It waits while the pointer is over the pane, and opens again when the next item starts.

## Config file

Settings are in `~/.config/cue-tip/config.toml`, and API keys in `~/.config/cue-tip/secrets.toml`. cue-tip creates `config.toml` the first time it opens, with every setting and its choices in comments. **Settings → Playback → Config File** shows any problem with the files, and keys that were ignored.

- A change made in the app is written to the file about half a second later. Comments, key order and settings cue-tip doesn't know stay as they are.
- After editing a file yourself, run `cue-tip config read` or click **Reload**. cue-tip also reads both files when it opens, but it does not watch them.
- A setting left out of `config.toml` has its default value.
- A file with a mistake is not used at all: cue-tip keeps its current settings and reports each problem with its line.
- Shortcuts look like `"ctrl+opt+cmd+p"`, or `"none"` for no shortcut. The same shortcut twice in the file is a mistake. If you give an action the default of one that the file leaves out, that one has no shortcut. Keys are named by their place on a US keyboard.
- Window positions, voice lists, project colours and the updater's memory belong to one Mac, so they stay in `UserDefaults`.
- The files hold plain TOML values only. Arrays, inline tables, dates and multi-line strings are errors.
- Older versions kept everything in `UserDefaults`. The first launch copies the settings, and moves the API keys to `secrets.toml`, so an older version opened afterwards has no keys.

### From a script

`cue-tip config read` uses the files' settings and API keys at once. `cue-tip config write` writes every setting to `config.toml`, replacing edits there that were not read. If cue-tip is not running, `read` only checks the files, and `write` only checks that `config.toml` is there. See [Command line](#command-line) for how to install the command.

For example, in `~/.config/chezmoi/chezmoi.toml`:

```toml
[hooks.apply.post]
command = "cue-tip"
args = ["config", "read"]

[hooks.re-add.pre]
command = "cue-tip"
args = ["config", "read"]
```

The second one is `read` too, because `write` would replace an edit you made to the file by hand. Changes made in the app are already in the file.

Don't add `secrets.toml` to a dotfiles repo as it is: use `chezmoi add --encrypt`, or a template that gets the keys from a password manager.

The tests run without Xcode:

```sh
swiftc CueTip/Config/{TOMLDocument,ConfigFile,ConfigSetting,HotkeyText}.swift CueTip/HotkeyManager.swift Tests/ConfigTests.swift -o /tmp/cue-tip-config-tests && /tmp/cue-tip-config-tests
```

`CUETIP_CONFIG_DIR` makes the app and the command use another folder.

## Command line

The app's own executable is the `cue-tip` command. Put it on your `PATH`:

```sh
ln -s /Applications/cue-tip.app/Contents/MacOS/cue-tip ~/.local/bin/cue-tip
```

```sh
cue-tip notify --title Deploy "The site is live."
make test 2>&1 | tail -1 | cue-tip notify --project . --speak
cue-tip open say "Opens cue-tip first if it has to."
cue-tip status --json | jq -r .state.playback
```

| Command | What it does |
|---|---|
| `notify [text]` | Puts up a card. `--title` is its heading, `--project <folder>` shows it under that project, `--speak` also reads it. |
| `say [text]` | Reads text now, like Read Clipboard. What was being read is left paused. |
| `read clipboard`, `read selection` | The same as the hotkeys |
| `play [id]` | Plays an item from where it was left. Without an ID: resumes, or plays what the Play hotkey would. |
| `pause`, `toggle`, `skip`, `stop` | `pause` and `stop` also succeed when nothing is playing. Both also cancel text waiting for its rewrite. An item that is still loading stops, and `play` starts it again. |
| `speed [0.75-3]` | Shows or sets the speed, in steps of 0.25 |
| `status` | What is playing, the speed, voice, unread count, pane and cards |
| `list [--unread] [--limit <1-200>]` | History, newest first (20 items). The start of an ID is enough for `play` and `dismiss`. |
| `dismiss <id>`, `dismiss --all` | Clears cards. The items stay in History. |
| `cards pause [minutes]`, `cards resume` | No cards for a while (5 minutes). Unlike the card menu, it leaves the cards already showing. |
| `pane show`, `pane hide` | The reading pane. Hiding it also stops reading, and the item keeps its place. |
| `open history`, `open settings` | Opens the window, and cue-tip if needed |
| `check-updates`, `quit` | As in the menu bar menu. `quit` waits until cue-tip is gone. |
| `config read`, `config write` | See [Config file](#config-file) |

- **When cue-tip is not running**, commands fail with exit status `69`. Put `open` before any command to open cue-tip in the background first, as in `cue-tip open notify "Done"`. `cue-tip open` alone only makes sure it is running.
- `notify` and `say` take their text from standard input when none is given. Put `--` before text that starts with a dash.
- Text is read as written, without its markdown. `--rewrite` makes it speakable with Claude first, and reading waits for that.
- `notify --speak` never interrupts: while something is being read or paused, or cards are paused, the text waits like any other.
- `--json` prints the app's answer as one line of JSON.
- The exit status is `0` when it worked, `1` when it did not (with the reason on stderr), `64` for wrong usage and `69` when cue-tip is not running.

A script can also ask the app without the command. Send one line of JSON to its socket, and it answers with one: a `status` of `done`, or `rejected` with a `reason`. The commands and fields are in `CueTip/Command/CommandRequest.swift`.

```sh
echo '{"version":1,"command":"notify","text":"Done","title":"Deploy"}' | /usr/bin/nc -w 5 -U ~/Library/Application\ Support/CueTip/cuetip.sock
```

The tests run without Xcode:

```sh
swiftc CueTip/Command/{CommandRequest,CommandArguments,CommandOutput,MainThreadCall}.swift CueTip/{QueueModel,MarkdownStrip,SpeechMarkup}.swift Tests/CommandTests.swift -o /tmp/cue-tip-command-tests && /tmp/cue-tip-command-tests
```

## API keys

Open cue-tip’s menu bar icon and choose **Settings…**. In **Speech**, select **Inworld**, **Inworld Flash** (same key), **Cartesia**, **ElevenLabs** or **Gemini** (**Gemini Flash-Lite** uses the same key), paste its key and click **Save**. The **Anthropic API key** for Speakable rewrites is in **Playback → Speakable Rewrites**. The fields mask the keys, and cue-tip stores them in `~/.config/cue-tip/secrets.toml`, which only you can read (mode `600`). New requests pick up saved changes immediately.

To remove a saved key, clear its field and click **Remove**. For an empty field, the bundled helper still checks its environment for `INWORLD_API_KEY`, `CARTESIA_API_KEY`, `ELEVENLABS_API_KEY`, `GEMINI_API_KEY` or `ANTHROPIC_API_KEY`, then checks the existing `.env` files. Kokoro, Siri and System Voice need no key. When the selected speech model cannot speak (no key, no quota, offline, Kokoro not downloaded), the System Voice takes over from that point and the floating bar says why. Your selected model does not change. Without an Anthropic key, playback uses locally stripped text when a rewrite is unavailable.

## Response cards

Each queued response gets a card of the reading pane's rainy glass that slides in already tucked at the right edge of the reading pane's screen. Hover or focus a card to widen it and preview as many lines as fit at its fixed height. Click the card to open the full response in the reading pane.

- The stack shows up to six cards, with up to three of the newest waiting turns per project. Cards fade out 45 seconds after their responses arrive by default. Change this in **Settings → Notifications → Keep Response Cards On Screen** (15 seconds to 15 minutes, or until opened). Changes apply immediately, including to cards already showing. The countdown pauses while the Mac is locked or asleep. The responses stay in History.
- The Glass and Background controls in the tuning panel apply to the cards as well as the pane. Waiting cards are fogged; the fog clears from a card while it is open. Cards show a still frame of the rain; they redraw only while their fog clears or returns. Dragging does not wipe a card. Without Metal, cards use a plain tinted blur.
- The outer band uses the project colour. The inner band cycles through pink, blue and green for successive turns within each project. The expanded card also shows the project name, thread label and reading time. The project is the main checkout a session runs in, so a session in a linked git worktree (for example `claude-worktrees/eager-spence-1dede3`) shows and groups under its repo’s name.
- Clicking a card loads that response into the reading pane and plays it. A finished item's card leaves the stack; the item stays in History.
- Switching away from a response partway leaves it paused. Within the original on-screen time, an eligible card returns peeking with a grey glyph and "paused · m:ss left". Clicking resumes from that word. If the spoken text changed since (a rewrite landed or the mode changed), it restarts from the top.
- A new arrival never starts playing by itself when idle.
- Every card shows a round **×** at its top left, even tucked. It stays in the same place on screen when the card slides out, so it's always where you last saw it. Hovering near it doesn't slide the card out, and a tucked card opens once the pointer rests on it for a moment. Click it to clear that card. Press and hold it for a menu: **Clear This One**, **Clear All**, or **Clear All and Pause for 5 Minutes**. Cleared responses stay in History; a card returns only if you play the response again and pause it partway. While paused, new responses get no card (even after the pause ends), and the menu bar menu shows **Resume Response Cards** to end the pause early. VoiceOver offers the same three as actions on the card.
- Keyboard: **⌃⌥⌘R** focuses the newest card (beeps if there are none). Up/Down move between cards, Return or Space opens, Delete clears the focused card, Escape gives up focus.
- **Auto-Advance to Next Response** (**Settings → Playback**, off by default): when a response finishes naturally (not skip or stop), the oldest unplayed item opens next, else the oldest paused one. Saved in [config.toml](#config-file) as `playback.auto_advance` (`on` / `off`).
- Project colours and thread labels are saved in `UserDefaults` under `responseCards.palette`. The turn colour cycle starts fresh when the app restarts.
- The Card tunables are in the glass tuning panel (see above).

## History

**Open cue-tip…** in the menu bar menu opens the History window. Its sidebar has **History** at the top (with the unread count) and **Settings** at the bottom. History lists everything cue-tip has received (Claude and Codex turns, selections, clipboard and pasted text, and text sent with the `cue-tip` command) in one flat list, newest first, on the right.

- History is saved to `~/Library/Application Support/by.tal.cue-tip/history.json` and kept across launches until you remove items. If the file can't be read, cue-tip moves it aside as `history.unreadable-<time>.json` and starts empty.
- Anything you have started counts as read, whether you finished it or paused partway. Read rows are dimmed. Unread rows have an accent dot; paused rows a small pause glyph.
- Click a row to play it in voices-in-my-head, which shows the text. Click the playing row again to pause it, and once more to resume. Arrow keys only move the selection; Return plays it, Delete removes it. Right-click for **Play**, **Play from Start**, **Full Rewrite / Summary**, **Speakable / Original Text**, **Retry Rewrite** (or **Rewrite with Claude**), **Copy Text**, **Mark as Read / Unread** and **Remove from History**.
- Items from earlier launches don't get response cards, and Auto-Advance skips them. A rewrite still in progress at quit shows as failed with **Retry**.
- **Paste text to listen to** is a full-width box above the list. **Add** (⌘↩) adds it. With **Make speakable with Claude** checked, the text goes through the Speakable rewrite like everything else. Unchecked, it is read with its formatting removed. Saved in [config.toml](#config-file) as `history.paste`.
- **Settings** at the bottom of the sidebar swaps the right side for the Speech, Playback, Notifications, Key Bindings and Updates panes. There is no separate Settings window: **Settings…** (⌘,) opens this window on Settings.

## Menu bar

| Item | What it does |
|---|---|
| Play / Pause / Resume | Plays the selected or newest unplayed item |
| Skip | Stops and marks the item played |
| Stop | Stops and restores the item's previous state |
| Read Clipboard / Read Selection | Enqueues the text and plays it at once |
| Show / Hide voices-in-my-head | Toggles the floating bar. The title follows whether it is showing. |
| Update Available: 0.2.0 (build 9)… | Shown at the top while an update waits. Opens the Software Update window. The menu bar icon becomes `arrow.down.circle` meanwhile, except while something is being read. |
| Check for Updates… | Asks GitHub now and shows the answer. Also in the app menu. |

**Settings → Speech** starts with the speech models, grouped by where they run, each with its status (such as Ready, Needs API Key or Needs Download). The section below shows only what the selected model uses: its key or download, and its voice. **Settings → Playback** has the rest.

| Setting | What it does |
|---|---|
| Speech model | Inworld (default), Inworld Flash, Cartesia, ElevenLabs, Gemini, Gemini Flash-Lite, Kokoro, Siri or System Voice, the last three on this Mac (remembered). |
| Voice | The selected model's voices, remembered per model. In Settings they're a table with each voice's name, its variant (accent, or language and region), its gender (Female, Male or Neutral, as its maker labels it; blank when unknown, as for macOS voices it hasn't labelled) and a ▶︎ button that plays a short sample. Voices that can't be used yet are greyed out and can't be picked: every voice of a model that needs an API key or a download, and Siri voices that aren't on this Mac yet. Those rows have a download button instead of ▶︎: it turns into a spinner with the download's speed and a cancel button, and any number of downloads can run at once. A Kokoro row's button downloads the model, which brings every Kokoro voice. Inworld and Inworld Flash have eight female voices: Aoife (Irish, default), Evelyn, Heather, Joanne and Sarah (American), and Indi, Seraphine and Tahlia (Australian). Their **Custom** row, at the bottom of the table, shows a field for any other Inworld voice ID, such as a cloned voice: type it and press Return. ElevenLabs shows the accent and gender your account labels each voice with. Gemini and Gemini Flash-Lite have Google's 30 voices, with Kore as the default, and a **Custom** row for any other Gemini voice ID. Also on the floating bar, where the voice picker is off while something is being read or paused, because a response keeps the voice it started with. There, picking one speaks a short sample unless something is playing. |
| Speed | 0.75× to 3× in 0.25 steps (remembered). Also on the floating bar. Inworld (0.8–1.5×), Cartesia (0.6–1.5×), ElevenLabs (0.7–1.2×) and Kokoro (0.5–2×) speak as close to it as they can themselves, and cue-tip speeds up or slows down the rest; Gemini has no speed setting, so cue-tip does all of it, as it does for Apple and Siri voices. A change applies at once, and later requests are made at the new speed. |
| Auto-Advance to Next Response | Off by default. Opens the next waiting response when one finishes naturally (remembered) |
| Highlight Color | Color of the word being spoken and the glow behind it: Amber (default), Coral, Pink, Violet, Blue, Mint or a custom color (remembered). **Reset** in the glass tuning panel also resets it. |
| Glass Tuning… | Opens the glass tuning panel |

The main window lists items grouped by Claude session, with a detail pane, a Speakable/Original switch, a paste box with **Add**, and playback controls.

### Speech models

| Model | Runs | Needs |
|---|---|---|
| Inworld (default), Cartesia, ElevenLabs | In the cloud | An API key |
| Inworld Flash | In the cloud | The Inworld API key. Faster and cheaper than Inworld, but without steered delivery: responses that arrive while it is selected are rewritten without steering tags. |
| Gemini, Gemini Flash-Lite | In the cloud | A Gemini API key (the same key for both). Gemini gets clean text, without delivery cues. See below. |
| Kokoro | On this Mac | Apple silicon, a download of about 216 MB (**Settings → Speech**), and English text. Not offered on macOS 26.4 and 26.5, where Core ML crashes on it. |
| Siri | On this Mac | A Siri voice that is on this Mac (see below) |
| System Voice | On this Mac | Nothing. It also takes over when another model fails. |

#### Gemini

- A free key from [aistudio.google.com/apikey](https://aistudio.google.com/apikey) works. Paste it under **Settings → Speech**.
- With a free key, Google can use the text you send to improve its products, and people may review it. Your Claude and Codex replies would be that text.
- Free-tier daily limits are low (users report about 10 requests a day per model), so a long day of speech can run out. Then the System Voice takes over, as it does for other models.
- Gemini gives no word times, so highlighting is estimated from the sound. Speech starts once the first sentence has arrived, which is a little later than the other models.
- Each request covers one chunk of text (up to 3,500 characters), not one sentence.
- `scripts/check-gemini.sh` checks both models end to end. It needs a Gemini key (in the environment or `.env`), `whisper-cli`, a Whisper model and `ffmpeg`. It makes up to one request per model and reuses the last answers while nothing changed; `--live` always makes new requests.

Siri and System Voice are both from Apple:

| | Siri | System Voice |
|---|---|---|
| Voices | The ones Siri uses | The standard macOS ones, such as Samantha |
| Sound | More lifelike | Plainer. Enhanced and Premium versions can be added in System Settings. |
| Setup | A download of about 200 to 340 MB per voice | None |
| Highlighting | Exact, or approximate for voices that are marked so | Exact |
| API | Private, so a macOS update can break it | Public |

- A response that is playing keeps its voice when you pick another. The next one uses your pick.
- When the System Voice takes over, it starts at the first word that had not arrived. The next response tries your model again.
- Stop, skip, pause and clicking a word never bring in the System Voice. If it fails too, playback stops with an error.
- Licenses of the bundled and downloaded parts are in `CueTip/ThirdPartyNotices.txt`, which ships in the app.

### Siri voices

- Apple's newest voices are marked **Natural** in the voice pickers. Older ones are under **Other Voices**. If you have not picked a voice, cue-tip prefers a natural one in your language.
- cue-tip speaks with the Siri voices that are already on the Mac. With the Siri model selected, the download button on a voice's row in **Settings → Speech** gets it (about 200 to 340 MB); voices in other languages are in the **Other Languages** menu above the table. Several can download at once. macOS does the download and shares the voice with Siri; cue-tip shows its speed in the voice's row. macOS names its download folders by hash, so when it can't tell which folder belongs to which voice, the row shows a spinner without the speed. cue-tip never removes a voice.
- This uses macOS's private speech service, which Apple can change in any update. All of it is in the bundled helper (`SpeechService/SiriService.swift`), which checks each class and method before using it. If anything is missing, or the service does not answer, the System Voice speaks instead. Private frameworks are not allowed in the Mac App Store.
- Tested on macOS 27.0.1 only.
- A voice marked **approximate highlighting** gives no word times, so cue-tip estimates them from the sound. The highlight is usually within a quarter of a second, but can be more than a second off.

## Media keys and other audio

Settings → Playback → **Media Keys and Other Audio**. All three settings are remembered.

| Setting | Default | What it does |
|---|---|---|
| Control with Media Keys | On | From the first spoken word until reading ends, cue-tip is the Mac's Now Playing app, so the play/pause key pauses and resumes it. It stays Now Playing while paused partway, and through a chain of auto-advanced responses. |
| Pause Other Audio | On | When reading starts, music or video playing in another app is paused first. |
| Resume Other Audio | After 1 second | When reading ends (stop, skip, failure, or a finish with nothing to auto-advance to), cue-tip lets go of Now Playing, waits this long, then plays the other app again. |

- cue-tip only resumes media it paused itself, in the same app process, and only if that app is still the Now Playing app, still paused, on the same title and at about the same position. Media you paused yourself, or played and paused again, is left alone.
- Reading counts as ended half a second after playback goes idle, so an auto-advance or a quick replay continues the same session. New reading during the resume delay cancels the resume and keeps the memory for later.
- On quit, cue-tip resumes what it paused straight away. After a crash or force-quit it stays paused.
- Voice samples in Settings never pause other audio or take the media keys.
- Other apps' media can only be read and controlled through Apple's private MediaRemote framework, which needs an entitlement since macOS 15.4. cue-tip bundles [mediaremote-adapter](https://github.com/ungive/mediaremote-adapter) (BSD 3-Clause, vendored in `Vendor/mediaremote-adapter`, commit `9e9dcbe`, with a small patch recorded in `UPSTREAM.txt`). Its framework is built by the `MediaRemoteAdapter` target and embedded (not linked) in `Contents/Frameworks`, and its script is in `Contents/Resources`. cue-tip runs it through Apple's entitled `/usr/bin/perl` with timeouts. If anything fails, other audio is simply left alone and the media keys still work.
- Tested on macOS 27.0.1 with an ad-hoc signed adapter only.

## Hotkeys

Shortcuts work with the window closed. Use **Settings → Key Bindings** to record or clear a shortcut, or restore the defaults. Changes take effect immediately and are remembered across launches.

| Action | Default shortcut |
|---|---|
| Play/pause | ⌃⌥⌘P |
| Skip (stop and mark played) | ⌃⌥⌘N |
| Stop | ⌃⌥⌘. |
| Read selection | ⌃⌥⌘S |
| Read clipboard | ⌃⌥⌘V |
| Toggle floating bar | ⌃⌥⌘B |
| Focus newest response card | ⌃⌥⌘R |
| Toggle Glass Tuning | ⌥⌘D |

Unavailable shortcuts are marked in Settings and beside their menu items.

## Accessibility prompt

Read Selection needs Accessibility access: it reads the selection through the AX API and falls back to a simulated ⌘C (the clipboard is restored afterwards).

- The first press shows the system prompt. Grant access in System Settings → Privacy & Security → Accessibility.
- Until it is granted, the floating bar shows "Grant Accessibility access to cue-tip to read selections".
- Unsigned dev builds get a new identity per build, so access may need re-granting after a rebuild.

## Claude Code plugin (`yapsody`)

The plugin sends Claude Code notifications to the app over a Unix socket at `~/Library/Application Support/CueTip/cuetip.sock` (mode `600`): each finished main-agent turn (`Stop`), permission prompts (`Notification`) and `AskUserQuestion` calls (`PreToolUse`). Each card's raindrop is coloured by the hook that sent it. The app plays a soft Tink and adds the item. The hook always exits 0 silently, even if the app is not running. Subagents are skipped.

The plugin ships inside the app (`Contents/Resources/plugins`) and has no version. On every launch the app points `~/Library/Application Support/CueTip/plugins` at its own bundled copy. Claude Code loads plugins from a local-path marketplace in place, so the hooks always match the app that ran last, from the next Claude session (or `/reload-plugins`).

- No setup: on first launch the app registers the plugin itself with the `claude` CLI (`plugin marketplace add` on the link path, then `plugin install yapsody@tal-local`). It does this once per user, so uninstalling the plugin in Claude Code sticks. To redo it: `defaults delete by.tal.cue-tip yapsodyRegistration` and relaunch.
- Try the source checkout for one session: `claude --plugin-dir /path/to/cue-tip/plugins/yapsody`
- Validate: `claude plugin validate /path/to/cue-tip/plugins/yapsody`

## Codex plugin (`yapsody`)

The same plugin works in Codex: finished turns (`Stop`), approval requests (`PermissionRequest`) and questions (`PreToolUse` on `request_user_input`). The cards use the same raindrop colours as Claude Code's. The hooks only report; they never answer an approval.

- On launch the app registers the plugin with the `codex` CLI (`plugin marketplace add`, then `plugin add yapsody@tal-local`). It does this once per user, so uninstalling it in Codex sticks. If the app moves, it updates the marketplace's path. To redo the registration: `defaults delete by.tal.cue-tip yapsodyCodexRegistration` and relaunch.
- **One manual step:** Codex skips new hooks until you trust them. Start a new Codex session, run `/hooks` and trust the three yapsody hooks.
- Codex runs a cached copy of `hooks/codex.json`, but its commands call `forward.sh` through the app's link, so script changes arrive with the app and need no new review. After changing `codex.json` itself, run `codex plugin add yapsody@tal-local` and trust the hooks again.
- By hand, if the app didn't find `codex`: `codex plugin marketplace add ~/Library/Application\ Support/CueTip/plugins && codex plugin add yapsody@tal-local`

## Why the sandbox is off

The app is not sandboxed (`ENABLE_APP_SANDBOX = NO`), and the helper has no entitlements.

- A sandboxed app cannot post synthetic key events (the ⌘C fallback) or read other apps' selections via Accessibility in a useful way.
- The socket must live at a fixed path the hook can find, outside a container.
- A helper with `app-sandbox` + `inherit` entitlements traps at launch (exit 133) under an unsandboxed parent.

## Releases

GitHub Actions has two workflows:

| Workflow | Trigger | What it does |
|---|---|---|
| `.github/workflows/build.yml` | Push or pull request to `main` (not for changes only to `changelog/`, `docs/` or `*.md`) | Unsigned universal Release build, as a check. No artifacts. |
| `.github/workflows/release.yml` | Push to `release`, or **Run workflow** on the `release` branch | Universal build, Developer ID signing, notarization, stapling and a GitHub Release with `cue-tip-macOS-universal.zip` and its SHA-256 |

### Cutting a release

Fast-forward `release` to `main` and push it:

```sh
git fetch origin
git push origin origin/main:release
```

- The release job refuses to run on any other branch.
- Only one release runs at a time (`concurrency: release` on the job), so two quick pushes don't race. GitHub keeps one pending run per group: a newer pending release replaces an older pending one rather than queuing behind it. A replaced run still uses up its run number, so build numbers can skip; they stay unique and increasing.
- To change the version, edit `MARKETING_VERSION` on the **cue-tip** target and push that to `main` first.

### Tags and build numbers

- Tag: `v<MARKETING_VERSION>-build.<run number>`, for example `v0.1.0-build.7`. The run number is the Release workflow's `github.run_number`.
- The same run number is set as `CURRENT_PROJECT_VERSION` (`CFBundleVersion`) at build time. The project file keeps `1`.
- Release notes are written by `scripts/release-notes.sh` from the commits since the previous `v*-build.*` tag (all commits for the first release). It asks `claude-haiku-5-5` through the Anthropic Messages API for a summary. Without a key, or if the call fails, the notes are the list of commit subjects. Try it locally with `scripts/release-notes.sh "<previous tag or empty>" v0.1.0-build.0`. `RELEASE_NOTES_MODE=commits` skips the API.

### Homebrew

```sh
brew tap tal/tap
brew trust --cask tal/tap/cue-tip
brew install --cask cue-tip
```

The cask is `Casks/cue-tip.rb` in [tal/homebrew-tap](https://github.com/tal/homebrew-tap). After each release, the `homebrew` job in `release.yml` writes the new version and SHA-256 there. If only that job fails, the release is still fine: fix the cause and re-run the failed job.

It pushes with a deploy key that can write to the tap and nothing else. To create or replace the key:

```sh
dir="$(mktemp -d)"
ssh-keygen -t ed25519 -N '' -C 'cue-tip release' -f "$dir/key"
gh repo deploy-key add "$dir/key.pub" --repo tal/homebrew-tap --title 'cue-tip release' --allow-write
gh secret set HOMEBREW_TAP_DEPLOY_KEY --repo tal/cue-tip <"$dir/key"
rm -r "$dir"
```

### Auto-update

cue-tip updates itself from this repo's GitHub Releases. It needs no Sparkle, appcast, signing key or extra secret.

- **Checking.** cue-tip makes one unauthenticated `GET https://api.github.com/repos/tal/cue-tip/releases/latest` 15 s after launch and then about every 24 hours (± 1 h). It sends the ETag from the last answer, so an unchanged release returns 304. A 403/429 answer stops checks until `Retry-After` or `X-RateLimit-Reset` (one hour without either, one day at most). **Settings → Updates → Check for Updates: Manually** turns the automatic checks off. Automatic checks fail silently; **Check for Updates…** shows any error.
- **Prompt.** A newer release opens the **Software Update** window once per release. If something is being read, the window waits until reading stops. It shows the release notes as plain text, with **Install and Relaunch**, **Later** and **Skip This Version**. Skipping only hides that release from automatic checks.
- **Install.** cue-tip downloads `cue-tip-macOS-universal.zip`, following redirects to GitHub hosts only, over HTTPS and up to 300 MB. It then checks the size and the SHA-256 (GitHub's asset `digest`, else the `.sha256` asset). It unzips with `ditto` into a folder on the app's own volume. The archive must hold exactly one `cue-tip.app`. The unzipped copy must then pass these checks:
  - Its bundle ID is `by.tal.cue-tip`.
  - Its version and build equal the tag and are newer than the running ones.
  - It meets the Developer ID requirement (team `54JQ6X759W`, all architectures, nested code including the speech helper, revocation checked) and the running app's designated requirement.
  - `spctl --assess` accepts it.

  If every check passes, cue-tip swaps that same copy in place of the running bundle (`renamex_np` with `RENAME_SWAP`) and quits. A small detached `sh` script waits for the old process to exit and opens the new app, which deletes the old bundle when it starts.
- **Contract with `release.yml`.** The tag stays `v<MARKETING_VERSION>-build.<run number>`, the asset name stays `cue-tip-macOS-universal.zip` with a `.sha256` next to it, and `cue-tip.app` sits at the top of the zip. `MARKETING_VERSION` must be dotted numbers only (no `-beta`): the workflow fails otherwise, and also when the build number isn't above the previous release's. A **Verify zip as the updater will** step runs the same checks as the app before publishing. Prereleases and drafts are never offered, because `releases/latest` skips them.
- **Development builds never install themselves.** A copy not signed with cue-tip's Developer ID (Debug, ad-hoc or the unsigned CI build) checks and prompts, but **Download from GitHub** opens the release page. The signature decides, not `CFBundleVersion`, because a Debug build and the real `v0.1.0-build.1` both say build 1. No setting or environment variable relaxes the checks.
- **Where it can install.** cue-tip has to be in a writable folder and not translocated (opened straight from Downloads with quarantine on). Otherwise, Settings and the window explain why and offer the release page. It never asks for an administrator password.
- **After relaunch.** Settings → Updates says "Updated to …", or that the update did not complete. There is no automatic rollback: if a new build won't start, download the previous one from the release page.
- **Bootstrapping.** `v0.1.0-build.1` has no updater. Install the first release that has one by hand. The install path is only proven once a second updater release ships.

To try the prompt in a Debug build, quit any running cue-tip (a second copy hands off to it and quits), then:

```sh
CUETIP_UPDATE_PRETEND_VERSION=0.0.1-build.0 build/Build/Products/Debug/cue-tip.app/Contents/MacOS/cue-tip
```

The variable only works in Debug builds and only changes the version that checks compare against. The window appears about 15 s after launch, and **Download from GitHub** opens the release page. To show it again, run `defaults delete by.tal.cue-tip updates.promptedTag`. The tests for version parsing, release decoding and asset selection run without Xcode:

```sh
swiftc CueTip/Update/ReleaseVersion.swift CueTip/Update/GitHubRelease.swift Tests/UpdateVersionTests.swift -o /tmp/cue-tip-update-tests && /tmp/cue-tip-update-tests
```

### Secrets

Set these on the repo (**Settings → Secrets and variables → Actions**) or with `gh secret set`:

| Secret | What it is | How to produce it |
|---|---|---|
| `DEVELOPER_ID_P12_BASE64` | The **Developer ID Application** certificate and its private key, as a base64 `.p12` | The 2026-12-11 release was signed with a **cloud-managed** Developer ID certificate, whose private key can't be exported, so first create one with a local private key (Account Holder role needed): **Xcode → Settings → Accounts → Manage Certificates → + → Developer ID Application**, or a CSR at [developer.apple.com/account/resources/certificates](https://developer.apple.com/account/resources/certificates). Check it with `security find-identity -v -p codesigning`. Then in Keychain Access, under **My Certificates**, export "Developer ID Application: … (54JQ6X759W)" as `cert.p12` with a password. Then `base64 -i cert.p12 \| gh secret set DEVELOPER_ID_P12_BASE64` (or `base64 -i cert.p12 \| pbcopy` and paste it). |
| `DEVELOPER_ID_P12_PASSWORD` | The password chosen on export | `gh secret set DEVELOPER_ID_P12_PASSWORD` (prompts for the value) |
| `ASC_API_KEY_ID` | App Store Connect API key ID | [App Store Connect → Users and Access → Integrations → Team Keys](https://appstoreconnect.apple.com/access/integrations/api): create a key with the **Developer** role. `gh secret set ASC_API_KEY_ID --body <KEY_ID>` |
| `ASC_API_ISSUER_ID` | Issuer ID shown above the key list | `gh secret set ASC_API_ISSUER_ID --body <ISSUER_ID>` |
| `ASC_API_KEY_P8_BASE64` | The downloaded `AuthKey_<KEY_ID>.p8`, base64 (it can be downloaded only once) | `base64 -i AuthKey_<KEY_ID>.p8 \| gh secret set ASC_API_KEY_P8_BASE64` |
| `ANTHROPIC_API_KEY` | Anthropic API key for the release notes (optional) | Create one in the [Claude Console](https://platform.claude.com/settings/keys). `gh secret set ANTHROPIC_API_KEY` |

Optional repository variable: `APPLE_TEAM_ID` (defaults to `54JQ6X759W`), set with `gh variable set APPLE_TEAM_ID --body <TEAM_ID>`.

- The workflow imports the certificate into a temporary keychain with a random password and writes the `.p8` to the runner's temp folder. A final `if: always()` step deletes both.
- Only the release job gets `contents: write`. The build check has read-only access.
- The build check doesn't need any secrets.
