# Project initialized

## Changes

- Created `~/Projects/cue-tip/` with `git init` (nothing committed yet).
- Added `intent.md` and `.gitignore`. A `README.md` and `CLAUDE.md` were drafted, then removed at the user's request to keep the project minimal.
- Scope is docs only for now. There's no Xcode project; the user chose to skip scaffolding.

## Decisions

- **Name:** cue-tip. The hooks *cue* things up for your ear, like a Q-tip. Other candidates were read-receipts, spill-the-tts, stochastic-parrot and earwax-poetic.
- **Feature names:** voices-in-my-head for the floating word-highlight bar, and yapsody for the LLM rewrite into speakable prose.
- **Platform:** native macOS.
- **Behavior:** hooks only queue items and playback is the user's choice. The floating bar never steals focus.

## Source

- The idea came from `~/Documents/ideas/drafts/text-to-speech-app-that-pulls-in-the-transcripts-via-claude.md`, captured on 2026-10-29, 2026-11-01 and 2026-11-08. The user chose to leave that draft where it is.
- The floating highlight bar was added in conversation on 2026-11-10.
