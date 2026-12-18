# GitHub build check and release workflow

## Added

| File | Purpose |
|---|---|
| `.github/workflows/build.yml` | Unsigned universal Release build (`CODE_SIGNING_ALLOWED=NO`) on pushes and PRs to `main`. Skips changes only to `changelog/**`, `docs/**`, `**/*.md`. Checks both binaries are arm64 + x86_64. |
| `.github/workflows/release.yml` | On push to `release` (or manual run on `release`): archive, Developer ID export, verify, notarize, staple, Gatekeeper check, zip, release notes, `gh release create`. |
| `scripts/ci-xcode-setup.sh` | Picks the highest-versioned stable `/Applications/Xcode_*.app` on the runner and downloads the Metal toolchain if `xcrun metal` is missing. `XCODE_CHANNEL=stable\|any`. |
| `scripts/release-notes.sh` | Markdown notes from commits since the previous `v*-build.*` tag, summarized by `claude-haiku-5-5` (curl + jq). Falls back to commit subjects. `RELEASE_NOTES_MODE=llm\|commits`. |
| README **Releases** section | How to cut a release, the tag scheme, and how to produce each secret. |

## Decisions

- **Release trigger is a `release` branch**, not tags. Fast-forward it to `main` and push. `main` only gets a build check.
- **Tag scheme:** `v<MARKETING_VERSION>-build.<github.run_number>`. `MARKETING_VERSION` is read with `xcodebuild -showBuildSettings -json | jq`. The run number is also injected as `CURRENT_PROJECT_VERSION`.
- **Signing path: `xcodebuild -exportArchive` with `method = developer-id`.** That is what worked for the manual 2026-12-11 release (after `SKIP_INSTALL = YES` on the helper target). In CI the archive overrides `CODE_SIGN_STYLE=Manual` and `CODE_SIGN_IDENTITY="Developer ID Application"`, because the project's Automatic signing would want an Apple Development certificate on the runner. Manual per-binary `codesign` was not needed.
- **Notarization via `notarytool` with an App Store Connect API key**, instead of the Xcode `destination = upload` export used locally.
- **Runner `xcode-27`** (macOS 27.0.1; Xcode 27.0 / 27.1 / 27.2). `ci-xcode-setup.sh` picks 27.2, matching the local toolchain.
- **Release notes** come from Claude Haiku 5.5 through the Messages API (`anthropic-version: 2023-06-01`), and fall back to a commit list on any failure (no key, HTTP error, non-`end_turn` stop).
- **`concurrency: release` on the release job, no cancel.** A newer pending release replaces an older pending one (GitHub keeps one pending run per group); replaced runs skip their run number. `contents: write` only on the release job.

## Learned / corrected

- The helper's `SpeechService/SpeechService.entitlements` (app-sandbox + inherit) is **not referenced** by the project (no `CODE_SIGN_ENTITLEMENTS`). The notarized 2026-12-11 helper carries only `com.apple.application-identifier`, from Automatic signing. With Manual Developer ID signing in CI it will have no entitlements, which matches the README ("the helper has no entitlements"; sandbox + inherit traps under an unsandboxed parent).

- **Review fixes before the first run:**
  - `${{ runner.temp }}` in job-level `env` is rejected by GitHub (`runner` isn't available there); the temp paths are now written to `$GITHUB_ENV` in the first step.
  - `macos-26` tops out at Xcode 26.6 and the macOS 26 SDK, never tried on this project (FluidAudio's `canImport(CoreAI)` paths would compile out). Both workflows now use `xcode-27`.
  - The 2026-12-11 release used a **cloud-managed** Developer ID certificate (`DistributionSummary.plist`); its private key can't be exported, and the local keychain only has "Apple Development". The README now says to create a Developer ID Application certificate with a local key before exporting the `.p12`.
  - `-exportArchive` no longer passes `-allowProvisioningUpdates` / `-authenticationKey*`: manual signing with no profile doesn't need the portal. The API key is used by `notarytool` only.
  - Workflow-level `concurrency` let skipped manual runs from other refs cancel a pending release; moved to the job.
  - Release notes: `max_tokens` 4096 → 16000 plus `output_config.effort: low`, since Haiku 5.5's adaptive thinking counts against `max_tokens`. An unknown previous tag now falls back to all commits instead of exiting 128, and the workflow step falls back to `git log` if the script fails, so a notarized build is never wasted.

## Still to do

- None of the secrets are set yet: `DEVELOPER_ID_P12_BASE64`, `DEVELOPER_ID_P12_PASSWORD`, `ASC_API_KEY_ID`, `ASC_API_ISSUER_ID`, `ASC_API_KEY_P8_BASE64`, `ANTHROPIC_API_KEY` (optional `APPLE_TEAM_ID` variable).
- The `release` branch doesn't exist yet.
- Secret scan of full history (all branches) found no keys or tokens. The repo was made **public** on 2026-12-15, accepting that the commit email, some absolute home paths and the changelog diary are visible.
- Neither workflow has run on GitHub yet; the first `release` push is the real test.

## 2026-12-15: Developer ID certificate created

- The Xcode route failed (the user hit an "owner" error; Claude could only click in Xcode, not open Settings).
- Created through developer.apple.com instead: CSR from a local key made with `openssl`, certificate `3NGNQWNF65` ("Developer ID Application: Talby Atlas (54JQ6X759W)", G2 Sub-CA, expires 2028-01-13).
- The account is an Individual enrollment, so the user is the Account Holder; the earlier "needs owner" Xcode error was not a real role problem.
- Key, CSR and `.cer` live in `~/.config/appstoreconnect/private_keys/DeveloperID_Application.*`, alongside the ASC API keys. Key and cert are imported into the login keychain.
