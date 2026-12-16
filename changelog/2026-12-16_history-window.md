# History window replaces the queue window and the Settings window

## What changed

- **History window** (`CueTip/HistoryViewController.swift`, was `QueueViewController.swift`): a standard macOS split view with a unified toolbar and a sidebar toggle. The sidebar is navigation: **History** with an unread count at the top and the **Settings** button at the bottom. The selected page shows on the right.
  - It is one flat list, newest first, with every item cue-tip has received.
  - Read items are dimmed. "Read" means anything started: `.paused` and `.played` are read; `.unplayed` and `.playing` are unread (`enum ReadState`). Unread rows show an accent dot and paused rows a pause glyph.
  - Clicking a row plays it in voices-in-my-head. Arrow keys only move the selection. Return plays and Delete removes.
  - There is no detail pane. The row's context menu has Play, Play from Start, Full Rewrite / Summary, Speakable / Original Text, Retry Rewrite or Rewrite with Claude, Copy Text, Mark as Read/Unread and Remove from History. Row tags show summary, original, rewriting…, rewrite failed and fallback.
  - The paste box is full width at the top of the History page, with Add (⌘↩). It has a **Make speakable with Claude** checkbox (`enum RewriteChoice { rewrite, skip }`), saved as `history.pasteRewrite`.
  - The **Settings** button at the bottom of the sidebar swaps the detail side for the Speech / Playback / Key Bindings tabs.
- **Settings window removed.** `SettingsWindowController.swift` became `SettingsViewController.swift`, an `NSTabViewController` hosted in History. **Settings…** (⌘, and the menu bar) opens History on Settings. Key recording works through `KeyRecordingWindow`.
- **Persistence.** `QueueStore(history: .standard)` saves to `~/Library/Application Support/by.tal.cue-tip/history.json`. It saves 0.5 s after a change, flushes at quit and writes atomically. An unreadable file is moved aside, not overwritten. Every model type is now `Codable`.
- **Restored items** (`restoredIDs`) get no response cards and are skipped by Auto-Advance. A `.playing` item becomes `.paused`, and a pending rewrite becomes failed ("Stopped when cue-tip quit") with Retry.
- An item with no rewrite (pasted with the checkbox off) offers **Rewrite with Claude** in its context menu.
- The copy now says "History" instead of "queue" in Settings, the README and the spec.

## Corrected after the first version

- First I put the list and the paste box in the sidebar, with a detail pane on the right. The user meant the list should be on the right. They chose a History + Settings navigation sidebar and no detail pane, because voices-in-my-head already shows the text.

## Bugs found while checking on screen

- `addChild(settings)` on the `NSSplitViewController` silently added a third, empty split pane. It showed as a white strip between the sidebar and the detail. Settings is now a child of the detail host.
- The empty-state label didn't wrap and was clipped on both sides. It now has `preferredMaxLayoutWidth`.

## Verified

- Debug build succeeds.
- On screen: the empty state, rows after two test turns sent over the socket, and Settings opened with ⌘,. The test items were removed from `history.json` afterwards.
- After the layout change, the screen was locked. Checked through an offscreen render (temporary hook, since removed) and a dump of the view tree. The sidebar glass and the selected-row highlight don't show up in an offscreen render, so the sidebar's look is unverified.
- Not yet tried by hand: clicking a row to play, the dimming after playback, the context menu, paste with the checkbox off, and key recording inside the window.

## Follow-up (2026-12-17): click the playing row to pause

- Clicking the row that is already playing now pauses it, and clicking it again resumes it (`playback.togglePlayPause()`). Clicking any other row still plays that row via `resume`.
- Return on the selected row is unchanged: it still only plays or resumes.
- Debug build succeeds. Not tried by hand.

## Follow-up (2026-12-17): fixes from code review

- **Clicking a loading row**: it now cancels with `stop(.keepAsPaused)`. Before, `togglePlayPause()` ignored `.loading`, so the click did nothing and the audio started anyway. My own bug from the pause-on-click change.
- **Double-click**: the second click of a double-click is ignored (`clickCount > 1`). Before, the table action ran once per click, so a double-click paused and then resumed. Also my own bug.
- **Play/pause hotkey fallback**: it now skips `store.restoredIDs`, like auto-advance does. Before, with nothing current, it could start an old note restored from an earlier launch.
- **Unreadable `history.json`**: `HistoryFile.load()` now returns `[]` only when the file doesn't exist. A file that can't be read or decoded is moved aside. If it can't be moved either, `load()` throws, and `QueueStore` keeps that session in memory only (`history = nil`) so it never saves over the file. Before, any read error counted as "no file", and the next save overwrote the whole history. That broke the doc comment's promise.
- **Settings page switches**: `showPage()` now cancels shortcut recording when you go to History, and calls `SettingsViewController.pageWillShow()` (which reloads keys) when you go to Settings. Hiding a view doesn't send `viewWillAppear`/`viewWillDisappear`, so recording kept going on the History page and swallowed keys. A key with a modifier, such as ⌘V, could become the global shortcut.
- Debug build succeeds. None of these have been tried by hand.
