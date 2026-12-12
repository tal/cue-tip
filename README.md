# cue-tip

A macOS menu bar app that reads Claude Code replies, selections and clipboard text aloud. Requires macOS 14 or later and Xcode 15 or later.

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

Open **Settings… → Playback** and click **Glass Tuning…**, or press ⌥⌘D (the default shortcut). The panel floats without taking focus. The Glass section controls rain, drop size, condensation, rebead time, bead darkness, and running drops.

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
| Glow strength | 0–2 (1) | Warm glow behind the current word (only while playing) |
| Wiper arc (pt) | 0–32 (16) | Curve of the line wiper's leading edge |
| Line wiper | On / Off (On) | Off clears each word at once, with no moving ridge (as under Reduce Motion) |

Response-card controls on the same panel:

| Control | Range (default) | Effect |
|---|---|---|
| Peek width (pt) | 30–160 (68) | How much of a tucked card stays on screen (68 keeps the 30pt icon visible) |
| Card width (pt) | 280–440 (340) | Width of an open card |

- Changes apply live and are saved in `UserDefaults` under `glass.*` keys.
- **Reset** restores the defaults. **Copy values** copies the current values as Swift constants.

## Reading pane

The floating bar shows the spoken text over the glass. The spoken line stays on the second row.

| Action | Result |
|---|---|
| Click a word | Re-synthesizes from that word and plays, from playing, paused or after the item finished |
| Space | Play / pause. When nothing is playing, replays the last item from its first word |
| Drag on the glass | Wipes the condensation |
| Scroll | Reads ahead or back; auto-follow resumes after about 3 seconds |

- Clicking the pane makes it take the keyboard (so Space works) without activating cue-tip. Other plain keys are ignored while it has the keyboard; click your own window to type there again.
- After an item finishes or is stopped its text stays in the pane until the next item starts.

## API keys

Open cue-tip’s menu bar icon and choose **Settings… → API Keys**. Paste your **Inworld API key** for speech and your **Anthropic API key** for Speakable rewrites, then click **Save API Keys**. The fields mask the keys, and cue-tip stores them in its local `UserDefaults` preferences. New requests pick up saved changes immediately.

To remove a saved key, clear its field and click **Save API Keys**. For an empty field, the bundled helper still checks its environment for `INWORLD_API_KEY` or `ANTHROPIC_API_KEY`, then checks the existing `.env` files. Without an Inworld key, speech asks you to configure it. Without an Anthropic key, playback uses locally stripped text when a rewrite is unavailable.

## Response cards

Each queued response gets a glass card that slides in already tucked at the right edge of the reading pane's screen. Hover or focus a card to widen it and preview as many lines as fit at its fixed height. Click the card to open the full response in the reading pane.

- The stack shows up to six cards, with up to three of the newest waiting turns per project. Cards fade out 45 seconds after their responses arrive by default. Change this in **Settings → Playback → Keep Response Cards On Screen** (15 seconds to 15 minutes, or until opened). Changes apply immediately, including to cards already showing. The responses stay in the queue.
- The outer band uses the project colour. The inner band cycles through pink, blue and green for successive turns within each project. The expanded card also shows the project name, thread label and reading time.
- Clicking a card loads that response into the reading pane and plays it. A finished item's card leaves the stack; the item stays in the queue window.
- Switching away from a response partway leaves it paused. Within the original on-screen time, an eligible card returns peeking with a grey glyph and "paused · m:ss left". Clicking resumes from that word. If the spoken text changed since (a rewrite landed or the mode changed), it restarts from the top.
- A new arrival never starts playing by itself when idle.
- Keyboard: **⌃⌥⌘R** focuses the newest card (beeps if there are none). Up/Down move between cards, Return or Space opens, Escape gives up focus.
- **Auto-Advance to Next Response** (**Settings → Playback**, off by default): when a response finishes naturally (not skip or stop), the oldest unplayed item opens next, else the oldest paused one. Saved in `UserDefaults` as `autoAdvance` (`on` / `off`).
- Project colours and thread labels are saved in `UserDefaults` under `responseCards.palette`. The turn colour cycle starts fresh when the app restarts.
- The Card tunables are in the glass tuning panel (see above).

## Menu bar

| Item | What it does |
|---|---|
| Play / Pause / Resume | Plays the selected or newest unplayed item |
| Skip | Stops and marks the item played |
| Stop | Stops and restores the item's previous state |
| Read Clipboard / Read Selection | Enqueues the text and plays it at once |
| Show / Hide voices-in-my-head | Toggles the floating bar. The title follows whether it is showing. |

Speed, voice, auto-advance and glass tuning are in **Settings → Playback**:

| Setting | What it does |
|---|---|
| Voice | Aoife (default), Evelyn, Heather, Indi, Joanne, Seraphine, Tahlia or Sarah (remembered). Also on the floating bar, where picking one speaks a short sample unless something is playing. |
| Speed | 0.75× to 2× in 0.25 steps (remembered). Also on the floating bar. |
| Auto-Advance to Next Response | Off by default. Opens the next waiting response when one finishes naturally (remembered) |
| Glass Tuning… | Opens the glass tuning panel |

The main window lists items grouped by Claude session, with a detail pane, a Speakable/Original switch, a paste box with **Add**, and playback controls.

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
