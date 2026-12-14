# Code review fixes (hover, worktree names, custom voices)

Fixes for the `/code-review medium` findings on today's hover work and on commits `f31ab5b` (worktree names) and `ad6d705` (typed Inworld voices).

| Finding | Fix |
|---|---|
| Leaving an open card collapsed it at once, so the next card got the hover-intent delay and the stack flickered | `ResponseStackController`: an open card stays open for `collapseGrace` (150 ms) after the pointer leaves. Reaching another card in that time switches to it instantly. |
| The 34×34pt no-expand zone overlapped the project icon by 2pt | `ResponseCardView.dismissZoneContains` is now sized from the ×'s frame plus up to 6pt, kept short of `padLeft` (31pt now). |
| UI could freeze up to 2 s: `GitCommonDir` ran `git` and polled it on the main actor | `GitCommonDir` reads git's own files instead: `.git` file → `gitdir:` → `commondir`. No subprocess. Checked against a real worktree: same answer as `git rev-parse --git-common-dir`. |
| A git timeout or failure was cached, so a worktree kept its random folder name until relaunch | Only definite answers are cached; an unreadable file is tried again next time. |
| Floating bar showed "Aoife" while a typed Inworld voice was speaking | `FloatingBarController.refreshVoice` adds the current voice to the pop-up when `voices` doesn't list it, like the Settings picker. |
| A built-in voice dropped from the list would be kept as a "custom" voice, not fall back to the default | `SpeechVoice.Origin` (`listed` / `typed`) is saved under `<voice key>Origin`. `savedVoice` keeps an unlisted ID only when its origin is `typed`. |

## Not changed

- "Panels may accept clicks under a timer-expanded card": not a bug. The last `pointerMoved` already set every panel except the hovered one to ignore the mouse, and the timer expands that same card.

## Learned / caveats

- A submodule's `gitdir` has no `commondir`, so it now counts as its own project. The old `git` path would have named it after `.git/modules/<name>`.
- A custom Inworld voice saved before this fix has no origin key, so it falls back to the default once. Type it again in Settings.
- Built and relaunched; hover changes not yet tried by hand.
