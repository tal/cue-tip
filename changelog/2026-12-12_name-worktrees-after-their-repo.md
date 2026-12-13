# Name worktree sessions after their repo

## Problem
- A response card's header read `EAGER-SPENCE-1DEDE3 · THREAD 1`. The project name was the last folder of the session's `cwd`, and that session ran in a Claude worktree at `/var/folders/…/T/claude-worktrees/eager-spence-1dede3`.
- That folder was really a worktree of **weather-range**: a coordinator spawned it to deploy master to TestFlight.

## Change
- `ProjectPalette.projectRoot(of:)` now resolves the main checkout with `git rev-parse --path-format=absolute --git-common-dir`. The common dir of a linked worktree is the main repo's `.git`, and its parent is the project folder.
- New `GitCommonDir` (in `ProjectPalette.swift`):
  - caches results per checkout, failures included, so git runs once per directory
  - skips git when the folder has no `.git`
  - clears `GIT_DIR`, `GIT_WORK_TREE` and `GIT_COMMON_DIR` from the child process's environment
  - gives up after 2 s, because it runs on the main actor
- If git fails, the name comes from the nearest `.git` ancestor (the old behaviour, now `localRoot(of:)`).
- `QueueStore.enqueue` uses the same resolver, so the floating bar and queue sidebar agree with the cards.

## Effects
- Sessions in worktrees now share their repo's colour, abbreviation, card stack (including the per-project card cap) and thread numbering.
- Once git deletes a temporary worktree, new items from that folder fall back to its folder name.

## Verified
| Directory | Resolves to |
|---|---|
| `~/Projects/cue-tip` | `~/Projects/cue-tip` |
| `~/.config/orca/worktrees/cue-tip/audio-engine` | `~/Projects/cue-tip` |
| `…/claude-worktrees/eager-spence-1dede3` | `~/Projects/weather-range` |
| `/tmp` | no repo → falls back |
