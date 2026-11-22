# cue-tip — intent

**cue-tip** is a native macOS app that reads Claude's output aloud. Claude Code hooks *cue up* finished sessions for your *ear*, and you choose what to play. It can also read other text you give it.

## Why

Claude's results land in a terminal you aren't always looking at. cue-tip lets you hear what happened while you keep working somewhere else, without raw tables and code blocks being read out symbol by symbol.

## Names

| Name | Refers to | The pun |
|---|---|---|
| **cue-tip** | The app | Hooks *cue* things up for your ear, like a Q-tip |
| **voices-in-my-head** | The floating word-highlight bar | A voice floating over everything while you do other stuff |
| **yapsody** | The Claude Code hooks that queue session output | Turns the yap into a rhapsody (Bohemian Yapsody) |

## Core pieces

| Piece             | Name                  | What it does                                                                                                                                           |
| ----------------- | --------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------ |
| App               | **cue-tip**           | Native macOS app (AppKit). Holds the queue and the playback controls.                                                                                  |
| Claude hooks      | **yapsody**           | A Claude Code hook (e.g. `Stop`) sends the session's output to the app. The hook only **queues** it; nothing auto-plays unless you opt in.             |
| Sidebar           | —                     | Lists queued sessions (project, time, short preview). Click one to play it.                                                                            |
| Speakable rewrite | —                     | Passes the output through an LLM that rewrites it for listening: tables, code, paths and lists become natural spoken prose. The original text is kept. |
| Floating bar      | **voices-in-my-head** | A small always-on-top floating window that highlights each word as it's spoken. It never takes focus, so you can keep doing anything else.             |
| Other sources     | —                     | Read text from places other than Claude, such as the current selection, the clipboard, or pasted text.                                                 |

## Principles

- **Optional by default.** Hooks queue items and you decide what plays.
- **Never steal focus.** Playback and the floating bar run alongside whatever you're doing.
- **Readable, not literal.** Speak what the output *means*, not its markdown syntax.

## Status

An AppKit mock project is available in `CueTip.xcodeproj`, with bundle identifier `by.tal.cue-tip`. It has a sample session queue, original/rewritten text views, and playback preview controls. Speech, hooks, live rewriting, and the floating bar are not connected yet.

## Open questions

- How the hook sends text to the app: URL scheme, local socket or HTTP, or a watched drop folder.
- What the hook sends: the last assistant message or the whole transcript (`transcript_path`).
- TTS engine: the built-in system voices (`AVSpeechSynthesizer`, which already reports per-word ranges for highlighting) or a cloud voice.
- Which LLM rewrites output into speakable prose, and whether it runs before playback or while it plays.
- Minimum macOS version, and whether the app lives in the menu bar, the Dock, or both.
- Whether to auto-play some items, e.g. sessions you mark as ones you care about.
