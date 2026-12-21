# Reopening the running app opens the history and settings window

- `AppDelegate.applicationShouldHandleReopen` now calls `coordinator.openMainWindow()` instead of showing the floating bar. Opening cue-tip from the Dock, Finder, Spotlight or `open` while it already runs brings up the History/Settings window on whatever page it showed last.
- A second process started directly still hands off to the running instance, which now opens that window too (comment in `AppCoordinator.handOffToRunningInstance` updated).
- Removed the now-unused `FloatingBarReason.relaunch` case; the bar shows only for playback and the toggle hotkey.
- `docs/spec.md` §6 updated to match.
