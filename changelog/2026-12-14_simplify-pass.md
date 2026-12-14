# Simplify pass over the hover, voice and worktree changes

`/simplify` ran four reviewers (reuse, simplification, efficiency, altitude) over the uncommitted diff.

## Fixed

| Area | Before | After |
|---|---|---|
| Hover intent / collapse grace (`ResponseStackController`) | Two timers, `hoverIntentElapsed` + `collapseGraceElapsed` re-checking hits and the × zone | One `PendingHover` (target, deadline, timer) debounce; `pointerMoved(.settled)` re-runs the same rule when it fires |
| Timer per mouse move | New `Timer` on every move over a tucked card | The pending timer's `fireDate` slides, capped by the 400ms deadline |
| Hit test | Done twice for the × zone (`cardContains` then `dismissZoneContains`) | `ResponseCardPanel.cardPoint(atScreenPoint:)` converts once; `hoverTarget(at:)` uses the local point |
| One-shot timers | 4 hand-written copies | `oneShot(at:_:)` helper (pause, expiry, hover) |
| `dismissButtonContains` | internal | private |
| Typed-voice picker rule | Written twice (floating bar, Settings) | `SpeechVoice.pickerVoices` |
| `SpeechVoice.origin` | Stored field, part of `Hashable` | Dropped; `save()` derives listed/typed and still writes the origin key |
| `GitCommonDir` | Nested `Lookup` + `Read` enums, path ternary pasted twice | One `Outcome` enum, `url(_:relativeTo:)` helper |

## Behavior notes

- The × zone on a tucked card, while another card is open, now collapses after the 150ms grace instead of at once.

## Skipped

- Moving `GitCommonDir` back to an async `git rev-parse`: on-disk parsing was a deliberate choice to keep git off the main actor.
- `CustomVoiceRow`'s `listed.contains(current)` and `localRoot` returning `isDirectory`: outside the diff.
- Merging the × hit-test and no-expand shapes: they are meant to differ (click slop vs. approach zone).
