# Media keys, pausing other media and resuming it

## What was added

- **Media keys.** From the first spoken word until the speaking session ends, cue-tip is the Mac's Now Playing app (`MPNowPlayingInfoCenter` + `MPRemoteCommandCenter`). The hardware play/pause key goes to `AppCoordinator.playPauseFromHotkey`, the same path as the play/pause hotkey. Cue-tip stays claimed (shown as paused) while the user has it paused partway, and through a chain of auto-advanced items. The title is the item's one-line preview; the artist is its project name.
- **Pause other media.** When speech starts, cue-tip asks the bundled mediaremote-adapter what is playing and pauses it *before* claiming Now Playing (claiming first would send the pause to cue-tip itself). It remembers what it paused.
- **Resume.** When the session ends (stop, natural finish with nothing auto-advancing, or failure), cue-tip releases Now Playing, waits the chosen delay, then sends play only if all of these hold:
  - cue-tip paused it;
  - the same process is still the Now Playing app;
  - it is still paused;
  - it is on the same media, at the same paused position (see "Review fixes (Codex)" for the exact rule).

  Media the user paused themselves, or that was not playing before, is never started.
- **One session per auto-advance chain.** No release or resume between chained items. If new speech starts during the resume delay, the pending resume is cancelled and the "we paused it" memory carries into the new session.
- **Packaging.** mediaremote-adapter (BSD 3-Clause, commit `9e9dcbe`, with one small patch, see "Review fixes (Codex)") is vendored in `Vendor/mediaremote-adapter` with its LICENSE.
  - A new `MediaRemoteAdapter` framework target builds it.
  - The app embeds it in `Contents/Frameworks` with `CodeSignOnCopy`, so it gets the app's Developer ID signature, and does **not** link it.
  - The perl script is an app resource.
  - `release.yml` checks the framework's Developer ID signature, hardened runtime, timestamp and architectures, that the app does not link it, and that the script is there.
  - ThirdPartyNotices and the README are updated.

## Settings (Playback tab, "Media Keys and Other Audio")

| Enum | Defaults key | Values | Default |
|---|---|---|---|
| `MediaKeyControl` | `media.keys` | on, off | on |
| `PauseOtherMedia` | `media.pauseOther` | on, off | on |
| `ResumeOtherMediaDelay` | `media.resumeDelay` | immediately, 1 s, 2 s, 3 s, 5 s, 10 s | 1 s |

All three are string-raw-value enums, persisted like `CardLinger`. Without the bundled adapter, "pause other media" reads as off and media keys still work.

## How it works

| File | Role |
|---|---|
| `CueTip/MediaSettings.swift` | The three settings enums |
| `CueTip/NowPlayingSnapshot.swift` | Pure: parses `get` JSON; makes the pause and resume decisions |
| `CueTip/MediaSessionMachine.swift` | Pure session state machine: events in, effects out |
| `CueTip/MediaRemoteAdapter.swift` | Runs `/usr/bin/perl` + script + framework through `Process`, off the main thread, 3 s read timeout and 7 s send timeout; `CancellationToken` |
| `CueTip/NowPlayingClaim.swift` | Claims, updates and releases Now Playing |
| `CueTip/MediaSessionController.swift` | Main-actor glue: playback status → machine → effects |
| `Tests/MediaSessionTests.swift` | Standalone checks for parsing, decisions, machine and settings |

- `PlaybackController` is unchanged. Only its `statusChanged` events drive the session, and `VoicePreview` never emits them, so voice samples don't trigger any of this.
- An auto-advance arrives as `.idle` and then `.loading` one main-queue turn later. The machine therefore holds the claim through a 0.5 s settle window, and any new status during it continues the session. The resume therefore comes 0.5 s after the chosen delay.

## Review fixes (same day)

| Bug found | Fix |
|---|---|
| New speech starting while a resume was already running started its pause straight away. The pause's `get` saw the other app still paused, so it paused nothing, and the resume's `play` then ran under the speech. | New `resumingThenStart` state: the new session waits for `resumeFinished` and only then runs its pause (or claims, with pause-other off), in the phase playback reached meanwhile. |
| The play/pause key during the 0.5 s settle window (claim still held, playback idle) went to `playPauseFromHotkey`, which started new playback. | The key handler acts only on loading, playing or paused playback. |
| On quit, the resume ran before `playback.stop()`, so the other app played over cue-tip's speech, and quit could block for up to 3 s with speech still going. | `MediaSessionController.shutdown()` detaches its status observer, stops playback, then terminates the session. |
| On quit, a pause still in flight was abandoned. It could land after quit, leaving the other app paused for good. | The pause runs in a detached task that reports to a `PendingPause`. Quit cancels the task, so no `send pause` starts after its `get`, then waits up to 3.5 s for it and resumes whatever it paused. Quit can block for about 3.5 s + 3 s in the worst case, and only if an adapter call hangs. |

## What the spike proved on macOS 27.0.1

- **Public API is enough for media keys.** Setting `nowPlayingInfo` and `playbackState = .playing` and registering play/pause/toggle handlers makes the process the Now Playing owner. Releasing it (`removeTarget`, `nowPlayingInfo = nil`, `playbackState = .stopped`) hands Now Playing straight back to the previous app (Spotify) with no extra work.
- **Other apps' media needs private MediaRemote.** Since macOS 15.4 MediaRemote requires an entitlement. The vendored mediaremote-adapter gets around this by loading its framework into Apple's entitled `/usr/bin/perl`.
  - `get --no-artwork` prints `null` or a JSON object (bundle ID, pid, `playing`, title, …).
  - `send 1` pauses and `send 0` plays the current Now Playing app.
  - The framework must be bundled but not linked, and paths must be absolute.
- **Full sequence verified by hand:** other app playing → pause it → claim and speak → release (the other app is Now Playing again, still paused) → play it → it resumes.
- `send` without `--force` refuses commands the app reports as unsupported or disabled.
- `--allow-missing-title` keeps untitled media.
- `cmake` is not installed; the framework was hand-built with `clang` for the spike and is built by an Xcode target in the app.

## Risk: Apple can break the adapter

- Apple could remove `/usr/bin/perl`, drop its MediaRemote entitlement, or change MediaRemote. Every adapter call then fails: the framework is missing, perl exits non-zero, prints bad JSON, or times out after 3 s.
- Any such failure degrades quietly. Other media is left alone (neither paused nor resumed), and the media keys, which use only public API, keep working.
- Failures are logged with `NSLog("cue-tip: media adapter …")`.

## Still untested

- **A physical media-key press.** The claim, the key routing and whether the remote-command handlers arrive on the main thread were never exercised in the running app, because no agent launched the app or played audio.
- **The notarized release build.** Whether perl loads the framework once it carries Developer ID, hardened runtime and notarization is untested; only an ad-hoc copy was tried. After a release, try `get` once against that build. If it fails, pausing simply does nothing.
- The settle and resume timing and the quit path, all at runtime.

## Other known limits

- Speech and the other app's audio overlap for about 150–400 ms when reading starts (perl start-up plus `get` and `send`). During that window the key still goes to the other app.
- Pausing and replaying the other app by hand and landing within 1 s of the same paused position still looks untouched (see the resume rule below).
- A crash or force-quit leaves the other app paused, on purpose: nothing is persisted.
- The global `~/.gitignore` ignores `vendor/`, and with `core.ignorecase` on that also hid `Vendor/`. The repo `.gitignore` now has `!Vendor/`, or the vendored source would never be committed.
- The project lists files explicitly in `project.pbxproj`; it uses no synchronized groups.

## Review fixes (Codex)

An independent review (Codex) made 9 findings. Each was checked against the code first; all 9 were real.

| # | Finding | Real? | What changed |
|---|---|---|---|
| 1 | `get` and `send` ran in separate processes and `send` is global, so a command could hit whichever app was in front by then | Real | The vendored adapter's `send` takes `--expect-pid`, `--expect-bundle-id` and `--expect-playing=yes\|no`. Inside its own process, after command validation and immediately before MediaRemote's `sendCommand`, it reads the front app and refuses (sends nothing, exit code 3) on any mismatch or a timed-out read. The vendored headers have no application-targeted send (`sendCommand` takes only a command and options), so this narrows the race to the dispatch itself instead of removing it. Pause and resume both use it and fail closed. Recorded in `Vendor/mediaremote-adapter/UPSTREAM.txt`. |
| 2 | A user play-then-pause within 3 s was accepted; a missing position skipped the check | Real | New resume rule, below. Missing position falls back to the timestamp; with neither, no resume. |
| 3 | The 3 s Swift timeout was shorter than the adapter's own two 2 s waits, so a pause that landed could be forgotten | Real | Send timeout is 7 s (2 s validate + 2 s read + 2 s completion); reads stay at 3 s. When a pause send still times out or its result is unknown, one follow-up read: if that same app is now paused, ownership is kept. |
| 4 | Stop or failure during the first query could still pause another app afterwards | Real | A cancellation token is checked immediately before the pause is launched. The machine cancels the pause once the settle window after the end passes (so an auto-advance gap does not cancel it). A pause already sent is resumed right away, through the ownership check, with no resume delay. New speech meanwhile adopts that pause. |
| 5 | Speech started before the other audio paused and before the keys were claimed | Real | The pause query starts when playback enters `.loading`, which every engine, restart and switch reaches through `beginStream`, so audio normally starts after the pause and the claim. A loading that fails or is stopped goes through the normal session end. If the adapter is slow or fails, the keys are claimed anyway after 1.5 s (`claimFallback`); the guarded pause then refuses because cue-tip is the front app. The claim still comes after the pause otherwise. |
| 6 | An in-flight resume could send play under new speech | Real | The resume carries a cancellation token, checked immediately before it sends. New speech cancels it, and the memory carries into the new session. If play had already been sent, the new session's pause pauses it again. |
| 7 | Quit could start a second resume next to the one running | Real | There is at most one resume operation. On quit the existing one is awaited (its cancellation is lifted first, so it can still play). Only if it had already bailed out as cancelled does one more run, after it, never alongside. |
| 8 | Quit blocked the main thread for up to about 6.5 s | Real | `applicationShouldTerminate` returns `.terminateLater`, cleanup runs asynchronously, and the app replies with `reply(toApplicationShouldTerminate:)`. One overall 2 s deadline covers cancel, wait and resume; after that the app quits regardless. Signals (SIGTERM, SIGINT) and the menu both go through it. |
| 9 | A livestream title changing while paused blocked the resume; the stored position predated the pause | Real | After a successful pause cue-tip reads a confirmed post-pause snapshot (up to 4 reads, 0.25 s apart) and remembers that, not the pre-pause one. If it never reads as paused, nothing is remembered. Identity is `contentItemIdentifier` when both sides have one, the title only as a fallback. |

### The resume rule now

Resume only when all of these hold, else do nothing and log one line (`skipped resuming other media: <reason>`):

- the same pid, bundle and parent bundle as the post-pause snapshot, and not cue-tip itself (the claim is retried for about a second while it is still showing);
- it is paused;
- same media: item identifier if both snapshots have one, else title if both have one; a title on only one side is ambiguous;
- the raw reported position (not extrapolated with the clock) is within 1 s of the post-pause one. If a position is missing on either side, an unchanged `timestamp` stands in; if that is missing too, ambiguous, so no resume;
- the adapter's in-process check still sees the same app, paused, immediately before it sends play.

### What a user will notice

- Other audio now pauses at the start of loading, not when the first word plays, so there is much less overlap. The media keys are claimed right after the pause (or after 1.5 s at most).
- Resume is stricter: briefly playing the paused track yourself (even 2 s) and pausing again now stops cue-tip from resuming it; before, up to 3 s was accepted. A paused livestream whose title changed is still resumed. Media with no usable position or timestamp is never resumed.
- A stop right after starting, before the other app was paused, leaves that app alone; if the pause had already gone out, the app is played again straight away, not after the delay.
- New speech during a resume no longer lets the resume play under it.
- Quitting is quicker and never freezes the menu bar app: at most 2 s, then it quits even if the other app could not be resumed in time.
- Mid-chain behavior changed slightly: a `.loading` during the resume delay now starts the next session's pause immediately (the old "holding" state is gone).

### Notes

- Tests added for: cancel before pause, pause landing after the session ended (right-away resume, adopted by new speech), the fallback claim, cancelled resume keeping its memory, a single resume on quit (and an abandoned or in-flight pause on quit), loading-time start, and each ownership case above (identifier, title fallback, position tolerance, timestamp fallback, no evidence, raw versus extrapolated position, post-pause confirmation).
- Not verifiable without running the app: whether pausing at loading beats the first audio in practice; the guarded `send` on a real Now Playing change; `.terminateLater` with a real quit; whether `contentItemIdentifier` and `timestamp` stay constant while paused in each player (Spotify reports both).
