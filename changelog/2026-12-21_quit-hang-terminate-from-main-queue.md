# Quit hung when it was asked for from a main-queue block

## What happened

- The installed 0.1.0 (build 2) stayed alive after a quit request. `osascript -e 'quit app id "by.tal.cue-tip"'` returned, SIGTERM did nothing, the process sat in state `S`, and only `kill -9` stopped it.

## Cause

- `applicationShouldTerminate` returned `.terminateLater` and finished the quit from a `Task { @MainActor }`. AppKit waits for the reply in a nested run loop inside `terminate(_:)`.
- A nested run loop that is started from inside a main-queue block does **not** drain the main dispatch queue. Main-actor tasks run on that queue. So when `terminate(_:)` was called from a main-queue block, the task that had to answer AppKit never ran, and `quit` stayed `.preparing` for good.
- Three callers were inside a main-queue block:

| Caller | Where | Effect before the fix |
|---|---|---|
| SIGTERM and SIGINT | `AppDelegate.installTerminationSignalHandlers` (dispatch source on `.main`) | `kill <pid>` never quit the app, from any state, idle included |
| A second launch handing off | `AppCoordinator.handOffToRunningInstance` (`DispatchQueue.main.async`) | every duplicate launch left a stuck second process behind |
| Update install | `UpdateInstaller.swapAndRelaunch` (called from a main-actor task) | same mechanism; not run here |

- Once stuck, nothing else could quit it: AppKit does not ask `applicationShouldTerminate` again while a terminate is pending (a later Apple Event quit returns with no error and does nothing), and a later signal can't be delivered because its handler also needs the main queue.
- Menu Quit and an Apple Event quit are not called from a main-queue block, so they worked. That is why quitting "from idle" looked fine.

## How it was proven

- Debug build of `1ebbf88`, idle, `kill -TERM`: still alive after 8 s. `sample` of the main thread:

```
-[NSApplication run]
 __CFRUNLOOP_IS_SERVICING_THE_MAIN_DISPATCH_QUEUE__
  _dispatch_main_queue_drain
   _dispatch_source_invoke
    closure #2 in AppDelegate.installTerminationSignalHandlers()
     -[NSApplication terminate:]
      -[NSApplication _shouldTerminate]
       -[NSApplication nextEventMatchingMask:untilDate:inMode:dequeue:]
        __CFRunLoopRun → mach_msg   (waiting; the main queue is never serviced)
```

- The log showed `applicationShouldTerminate` entered once and the reply task never starting. A following Apple Event quit, SIGTERM and SIGINT all did nothing.
- The same with the installed release build 2 (`/Applications/cue-tip.app`, not translocated): idle, `kill -TERM`, alive after 8 s in state `S`, same stack, and a later `osascript` quit returned 0 and did nothing.
- A second launch of the debug build while one was running: the second process was still alive after 6 s, stuck in `handOffToRunningInstance` → `terminate:` → `_shouldTerminate`.
- Samples were saved under `/tmp/cuetip-quit/` (`hang-idle-sigterm.txt`, `hang-release-build2-idle-sigterm.txt`, `hang-handoff-second-instance.txt`).

## Wrong assumptions corrected

| Assumption | What is true |
|---|---|
| The hang depends on playback or media state (2 h of use, something pending) | It depends only on who called `terminate(_:)`. SIGTERM hangs an app that was launched 3 s ago and never played anything. |
| `prepareForQuit()` started and never finished | It never started. |
| `MediaSessionController.run(_:within:)` bounds the quit at 2 s | The deadline fired, but its result came back through the main actor, which was not running. |
| Running translocated or quarantined matters | It doesn't. The untranslocated install hangs the same way. |
| The 3 s main-queue backstop would have rescued it | It is a `DispatchQueue.main.asyncAfter`, so it never fired either. Run against the reproduced hang, only the 6 s `_exit(0)` ended the process, without `applicationWillTerminate`: the history was not flushed and the socket file was left behind. |
| The second instance "hands off and quits" | It handed off and then hung. |

- Not established: which request first stuck the installed process on the day. It had to be one of the three callers above (a signal is the likely one); the later `osascript` and SIGTERM were then ignored as described.

## Fix

- **`CueTip/QuitPreparation.swift` (new):** runs the hand-back off the main thread under a time limit and reports the end through the main run loop (a run-loop block and a run-loop timer), which a nested run loop always services. It ends once, `.finished` or `.timedOut`.
- **`CueTip/AppDelegate.swift`:**
  - `applicationShouldTerminate` does the synchronous part of the quit right there. When nothing is owed to other media it returns `.terminateNow`. Otherwise it returns `.terminateLater` and replies from `QuitPreparation`.
  - `NSApplication.terminateFromRunLoop()` calls `terminate(_:)` from a run-loop block. The signal sources, the hand-off and the update installer use it, so the nested wait is no longer inside a main-queue block.
  - A 3 s reply timer and a 6 s `_exit(0)` were tried as a stopgap before the cause was known and dropped. They were never committed.
- **`CueTip/MediaSessionController.swift`:** `shutdown()` is synchronous and returns the work still owed to other media (or nil). Its own continuation-and-deadline helper is gone.
- **`CueTip/AppCoordinator.swift`, `CueTip/Update/UpdateInstaller.swift`:** use the two pieces above.

### Why both parts

- `QuitPreparation` alone already ends the hang (verified with SIGTERM before the second part was added).
- But with the wait still inside a main-queue block, letting go of Now Playing did not land (MediaPlayer uses the main queue), so on SIGTERM the media cue-tip had paused was not played again: `skipped resuming other media on quit: ownClaimStillShowing`. With `terminateFromRunLoop()` it is resumed, as it is for an Apple Event quit.

### Timers

- One limit remains: 2 s for the hand-back (`AppDelegate.handBackLimit`). It is the same deadline as before, needed because an adapter call can't be interrupted, and it now runs on the main run loop so it works in the nested wait.
- No backstop was added. The cause is removed, and an `_exit` backstop would hide the next bug of this kind while skipping the history flush and socket cleanup.

## Verification

- Debug build succeeds.
- `Tests/QuitPreparationTests.swift` (new): each case runs inside a main-queue block that waits in a nested run loop. Finished work ends the wait; slow work ends it at the limit, once. It fails when the end is delivered through the main actor instead. Media session, playback text and update version tests still pass.
- Quit matrix on the debug build, before and after:

| State | Quit by | Before | After |
|---|---|---|---|
| Idle | SIGTERM, SIGINT | hangs | exits, socket removed |
| Idle | Apple Event | exits | exits |
| Second launch (hand-off) | itself | second process hangs | second process exits, first keeps running |
| Pause of other media in flight | SIGTERM | hangs | exits after the pause settles |
| Speaking, other media paused by cue-tip | SIGTERM, SIGINT | hangs | exits, media resumed |
| Speaking, other media paused by cue-tip | Apple Event | exits, media resumed | same |
| Resume delay running / resume in flight | SIGTERM | hangs | exits, media resumed |
| Speaking | SIGTERM, SIGINT, Apple Event, SIGTERM in a row | hangs | exits |

- "Before" was run for: idle SIGTERM (debug and release build 2), the hand-off, and Apple Event quits from idle, while speaking and with a pause in flight. The other "before" cells follow from the idle SIGTERM result and were not run separately.
- Other media was a silent stand-in player that obeys play and pause.
- The runs left about a dozen short "Quit test …" items in the History window.
- Not exercised: Quit from the menu bar by clicking (it calls `terminate(_:)` directly, like the Apple Event), the update install path, and a real hand-back that runs past 2 s (covered by the test only).

## Follow-up after review

- An independent review confirmed the cause and the run-loop delivery and found no bugs. It raised one risk, one suspicion and some small points.

### Second quit during the hand-back (review risk, reproduced)

- While a `.terminateLater` reply is pending, a second `terminate(_:)` does not ask the delegate again. AppKit goes straight to `applicationWillTerminate` and exits.
- Reproduced in the app: speaking with other media paused, SIGTERM, then SIGINT 30 ms later. `applicationWillTerminate` ran with the quit still `.preparing`, and the media stayed paused.
- Sending both signals with no gap did not reproduce it: both requests were queued before the first ran, and the app had quit normally before the second got its turn.
- My own earlier reading was incomplete. I had seen a later Apple Event quit do nothing against the hung process and took that as "AppKit ignores a second request". That was the hang, not the rule.
- Two changes, each verified on its own:

| Change | Where | Covers |
|---|---|---|
| `applicationWillTerminate` waits on the run loop for a hand-back that is still running (new state `.preparingInWillTerminate`), at most until the 2 s limit | `AppDelegate.swift` | every source of a second quit, including ones the app doesn't control (another Apple Event quit, log out) |
| `terminateFromRunLoop` does nothing once a quit is under way; the check runs when its block runs | `AppDelegate.swift` | cue-tip's own callers: signals, hand-off, installer, both menus |

- After the first change alone: SIGTERM then SIGINT at 30 ms and 10 ms, three runs, media resumed every time. After both: gaps of 30 ms, 10 ms and 0, media resumed, and `applicationWillTerminate` ran with the quit `.ready`.
- The `.preparing` case in `applicationShouldTerminate` is kept for the compiler and marked as not reached in practice.

### Menu Quit (review suspicion, not confirmed for the app menu)

- App menu "Quit cue-tip", pressed through accessibility while speaking with other media paused, before any change: not inside a main-queue block, the app quit and the media resumed. Same after.
- Both menu Quits (`StatusItemController.quit`, the app menu item) now go through `terminateFromRunLoop` anyway, so they get the quit-once check and no longer depend on which context AppKit calls them from.
- Not exercised: a real click on the menu-bar item. The app has no window, the status item is not reachable through accessibility scripting, and a synthetic click needs the pointer and keyboard while the screen was in use. One attempt with synthetic events opened nothing and was not repeated. It posted an Up and a Return key press; whether they reached the frontmost app is unknown.

### Small points

- `Tests/QuitPreparationTests.swift`: the upper bound on the time-out case is gone (it could fail on a busy machine). The slow work now takes 3 s, so ending with `.timedOut` already shows the limit ended it, and the once-check waits past the work's end.
- `.github/workflows/build.yml`: runs `MediaSessionTests` and `QuitPreparationTests` with the other standalone tests. Both compile and pass locally with the same commands; the workflow itself was not run.
- `UpdateInstaller.swapAndRelaunch` and `UpdateController`: comments now say the quit is queued.

