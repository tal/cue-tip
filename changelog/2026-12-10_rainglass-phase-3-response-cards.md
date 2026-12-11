# Rainglass phase 3: response cards

## Added
- A glass card per queued response, stacked at the right edge of the reading pane's screen; enter open, tuck to a peek, reveal on hover.
- Paused-partway state: switching away mid-response keeps a word offset; the card returns peeking with "paused · m:ss left" and clicking resumes from there (restarts from the top if the spoken text changed).
- Auto-Advance to Next Response setting (menu bar, off by default).
- Hotkey ⌃⌥⌘R focuses the newest card; Up/Down move, Return/Space open, Escape gives up focus.
- Per-project and per-thread colours, persisted forever (`responseCards.palette`).
- Three glass tunables: peek width, tuck delay, card width (shown in ⌥⌘D panel and Copy values).

## Files
| File | Change |
|---|---|
| `CueTip/ResponseCardView.swift` | New: drawn card, `ResponseCardContent`, `CardGlyphState` |
| `CueTip/ResponseCardPanel.swift` | New: one floating panel per card, keys, shadow, focus ring |
| `CueTip/ResponseStackController.swift` | New: which items get cards, stacking, motion, hover, keyboard, VoiceOver |
| `CueTip/ProjectPalette.swift`, `CueTip/ListenTime.swift` | Added to the Xcode target (earlier builds never compiled them) |
| `CueTip.xcodeproj/project.pbxproj` | Five files added |
| `CueTip/AppCoordinator.swift`, `HotkeyManager.swift` | Stack creation, new hotkey, auto-advance on natural finish |
| `CueTip/FloatingBarController.swift` | Read-only accessors `glassSettingsStore`, `paneScreen` |
| `CueTip/PlaybackController.swift`, `QueueViewController.swift` | Keep-as-paused stop, resume entry point, play button resumes |
| `CueTip/Glass/GlassSettings.swift`, `StatusItemController.swift`, `QueueModel.swift`, `QueueStore.swift` | Tunables, menu toggle, `resumeOffset` state |
| `README.md`, `docs/spec.md` | Documented |

## Decisions and defaults
| Item | Value |
|---|---|
| Peek width | 68pt (range 30-160); hover reveals about 164pt |
| Tuck delay | 4.5s (range 1-15) |
| Card width | 340pt (range 280-440) |
| Auto-advance | `AutoAdvance` enum `on`/`off`, default off, `UserDefaults` key `autoAdvance` |
| Auto-advance target | Oldest unplayed, else oldest paused; only on natural finish (own event, not `lastEnding`) |
| New arrival when idle | Never auto-opens |
| Card cap | 6 newest waiting items; nothing deleted, no expiry |
| Finished items | Card leaves, item stays in store |
| Title / preview | First sentence / rest, from the stable stripped original |
| Hotkey | ⌃⌥⌘R, `HotkeyAction.focusResponseCards`, appended so existing IDs are unchanged |
| Existing queue window and store | Kept |

## Review findings
| # | Finding | Outcome |
|---|---|---|
| 1, 6 | Card hit test mirrored y; top ~16pt ignored clicks | Fixed |
| 2, 8 | Focus stuck when panel lost key another way | Fixed (`onResignKey`, `panelResignedKey`) |
| 3, 7 | Queue window row switch lost the place | Fixed (`stop(.keepAsPaused)`; play button resumes) |
| 4 | Queue window Play restarted a paused row | Fixed (`playTapped` uses `resume`) |
| 5 | `lastEnding` never `.finished` on natural finish | Deferred (predates phase 3; reading pane follow-up) |
| 9 | Shadow differed from mockup and clipped at bottom | Fixed (radius 16, offset 12, larger padding) |
| 10 | Returning card slid in from the top corner | Fixed (enters at own slot) |
| 11 | Enter/leave timing differs from mockup | Partly fixed: opacity 0.45s; separate x/y curves deferred |

## Not verified
- Nothing was tested on screen; only `xcodebuild` ran (build succeeded).
- A new card ignores clicks until the pointer first moves.
- Whether Escape hands the keyboard back to the previous app.
- Shadow direction and glyph orientation in flipped views.
- Animation smoothness with up to six panel frames animating.
- Stack does not follow the pane to another screen until the next store/playback change or screen-settings change.
- A paused item whose text changed shows the fresh glyph and full estimate.
- Items beyond the six newest get no card until a slot frees.
- VoiceOver times are spoken as words.
- Findings 5 and the x/y timing split remain open.
