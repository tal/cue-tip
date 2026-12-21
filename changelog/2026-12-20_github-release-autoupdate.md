# Auto-update from GitHub Releases

cue-tip now finds newer GitHub releases, offers them in a **Software Update** window and, when you click **Install and Relaunch**, downloads, verifies, swaps itself and relaunches. This is the "prompt, then install" flow.

## What was added

| Where | What |
|---|---|
| `CueTip/Update/ReleaseVersion.swift` | Parses `v<dotted numbers>-build.<n>` tags and `CFBundleShortVersionString` + `CFBundleVersion`. Compares the marketing version numerically with zero padding (1.0 == 1.0.0, 0.10 > 0.9), then the build. Rejects the stray `builds/push/release/…` tag, `v0.1.0`, prerelease suffixes and non-ASCII digits |
| `CueTip/Update/GitHubRelease.swift` | Decodes `releases/latest`, picks the zip and `.sha256` assets, parses `sha256:` digests and `shasum` lines, keeps an HTTPS host allowlist (`HostCheck`), a 300 MB size cap (`AssetSizeCheck`) and `decide(release:current:skippedTag:kind:)` |
| `CueTip/Update/UpdateChecker.swift` | One unauthenticated, ephemeral request with `If-None-Match`. 304 reuses the cached release. 403/429 back off by `Retry-After`, then `X-RateLimit-Reset`, else 1 h, capped at a day |
| `CueTip/Update/UpdateInstaller.swift` | Eligibility, the download (redirects only to GitHub hosts, byte cap, cancellable), size and SHA-256 check, `ditto` unpack on the app's volume, signature and Gatekeeper checks, `renamex_np(RENAME_SWAP)` and a constant relaunch script that takes positional arguments |
| `CueTip/Update/UpdateController.swift` | State, defaults (`updates.*`), the 15 s and then 24 h ± 1 h timer, prompting once per tag and never while something is being read, Skip, Later, Install, the `updates.pendingInstallTag` report after relaunch, and a Debug-only `CUETIP_UPDATE_PRETEND_VERSION` |
| `UpdatePromptWindowController` / `UpdatePromptView` | A non-modal floating window, with release notes as plain selectable text (no Markdown, HTML or links). Shows a progress bar with Cancel, Verifying… and Installing…, and errors with **Open Release Page** |
| `UpdateSettingsView` | **Settings → Updates** (last pane): version, Automatically/Manually, last checked, Check Now, status and why a copy can't install itself |
| Menu bar | **Update Available: X…** at the top, a downloading percentage, **Check for Updates…** above Quit, and the `arrow.down.circle` icon while an update waits (not while reading). The app menu has **Check for Updates…** too |
| `release.yml` | Contract comments, `MARKETING_VERSION` must be dotted numbers, build must be above the previous tag's, new **Verify zip as the updater will** step |
| `build.yml` | Runs both standalone `swiftc` test programs |
| `Tests/UpdateVersionTests.swift` | Tag parsing, ordering, JSON decoding and round trip, `decide()` (up to date, newer, skipped automatic vs manual, unparseable, missing zip), digests, `shasum` lines, hosts, size cap |
| Project | `Update` group (IDs `…B7`–`…C7`), app target only. `SWIFT_ACTIVE_COMPILATION_CONDITIONS = DEBUG` on the project's Debug configuration: it was not set before, so `#if DEBUG` never compiled in |

## Why a custom updater rather than Sparkle

- Sparkle needs an appcast, an EdDSA key pair stored as a new CI secret, appcast generation in `release.yml` and a second SPM package in the hand-edited project file.
- The releases already carry everything needed. Each zip is Developer ID signed, notarized and stapled, with a SHA-256 beside it (and GitHub's own `digest`). The repo is public, so the API needs no token.

## The verification chain

1. Size equals the asset's and is at most 300 MB. The SHA-256 equals GitHub's `digest`, or the `.sha256` asset when there is none. These checks only catch a damaged download.
2. `ditto -x -k` unpacks into `itemReplacementDirectory` on the app's own volume. The result must be exactly one real `cue-tip.app` folder.
3. Info.plist: `by.tal.cue-tip`, version and build equal the tag and are strictly newer than the running copy (no downgrades).
4. `SecStaticCodeCheckValidityWithErrors` (strict, all architectures, nested code, revocation) against the Developer ID requirement for team `54JQ6X759W`, and against the running app's own designated requirement.
5. `spctl --assess --type execute` (notarization).
6. The checked copy is the one swapped in. There is no second copy after verification.

## Decisions and corrections

- **The development-build gate uses the signature, not the build number.** A Debug build and the real `v0.1.0-build.1` both have `CFBundleVersion` 1, so the version can't tell them apart. A copy that fails the Developer ID requirement checks and prompts, but only opens the release page.
- **Corrected: URLSession downloads are not quarantined here.** The scouting notes said downloads would be quarantined. cue-tip doesn't set `LSFileQuarantineEnabled`, so they aren't. Gatekeeper is therefore asked directly with `spctl`, rather than relying on a first-launch check.
- **Corrected: Debug builds had no `DEBUG` flag.** The project never set `SWIFT_ACTIVE_COMPILATION_CONDITIONS`, so the Debug-only pretend-version switch needed it added.
- Left out on purpose: an automatic-rollback watchdog, an NSAlert prompt (it would block the run loop and playback) and admin-rights installs.

## Verified

- `Tests/UpdateVersionTests.swift` and `Tests/PlaybackTextTests.swift` pass.
- Debug and the CI-equivalent universal Release build succeed unsigned.
- A scratch harness ran the real code against the live `v0.1.0-build.1` release:
  - The conditional request returned 304.
  - The download, digest and `ditto` unpack succeeded.
  - The Developer ID requirement and `spctl` accepted the app.
  - The same-version and wrong-tag checks refused it.
  - A modified resource failed the signature check (-67054).
  - Only the designated-requirement step refused the app, because the harness itself is unsigned (-67050), as expected.
- The new release.yml verify step, run locally against the real zip, passes. It fails with a bad requirement string.

## Not verified / open

- The GUI smoke test (`CUETIP_UPDATE_PRETEND_VERSION=0.0.1-build.0` on the Debug build) was not run, because the user's own cue-tip was running and a second copy hands off to it and quits.
- The real swap and relaunch can only be tested with two consecutive Developer ID releases that both contain the updater. `v0.1.0-build.1` has no updater, so the first updater build must be installed by hand.
- Open decisions are listed in the TODO block in `CueTip/Update/UpdateController.swift`.

## Bugs found in review (all fixed)

| Where | Bug | Fix |
|---|---|---|
| `UpdateInstaller.relaunchScript` | Gave up after 30 s waiting for the old process and exited without opening the new app or deleting the work folder, after the bundle was already swapped | Waits up to about ten minutes, then carries on to `open` and `rm -rf` anyway |
| `UpdateController.runInstall` | The verify step ran in `Task.detached`, which ignores cancellation, so Cancel and `stop()` did nothing until digest, unzip and `spctl` finished (the checksum download was not cancelled either) | The detached task is cancelled from a `withTaskCancellationHandler`; the checksum download cancels with it |
| `UpdateController` deferred prompt | Fired on any non-playing status (including pause) and presented even if the update had been skipped or had failed; `promptedTag` was stored before anything was shown, so quitting during playback suppressed the offer for that release | Presents only while the state is still `.available`, and stores `promptedTag` only when the window is shown |
| `UpdateController.openReleasePage` | Opened the API's `html_url` unchecked | New `GitHubRelease.safeReleasePage` requires https, host `github.com`, no port or user, and a path under `/tal/cue-tip/releases`; otherwise the releases page opens. Covered in `Tests/UpdateVersionTests.swift` |

Not changed: the relaunch script still runs `ditto` and `spctl` to completion once started; cancellation takes effect between steps.
