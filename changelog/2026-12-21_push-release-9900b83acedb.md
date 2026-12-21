# push release 9900b83acedb (release)

| Field | Value |
|---|---|
| Version | 9900b83acedb (GitHub Release v0.1.0-build.2) |
| Channel | release (origin/release → release.yml: sign, notarize, publish) |
| Artifact | 9900b83acedbf59ddd751685db2ef96a292e21e6, [CI run 50882137718](https://github.com/tal/cue-tip/actions/runs/50882137718) |
| Bump commit / tag | none (git-sha) / builds/push/release/9900b83acedb |
| Previous release release | 98aed142129b |
| Status | shipped |

## What's New
- New app icon: a waveform, with a striped variant for Debug builds
- New text swings onto the reading pane with a windshield-wiper arc
- Clicking the text while it plays pauses; clicking again jumps to that word
- The reading pane has a close button, slimmer controls and even corner insets
- Dismissing the pane keeps your place in the item
- A response card stays put while the pointer is over it
- Media keys control speech, and other media pauses while it speaks
- The app updates itself from GitHub releases, asking first
- The line wiper is a squeegee that pushes water across the glass
- Color choices in Settings show on a tinted icon; the card linger picker moved to Notifications
- Codex turns, approvals and questions show up like Claude Code's; Claude Code turns are labelled with the session's launch folder

## Pipeline notes
- Local main had diverged from origin (media-keys merge). Rebased onto it; the only conflict was in project.pbxproj, where the app icon's asset catalog was added on top of the media-keys side.
- The arc switch wipe was never watched running before release: the Mac was locked, so no screen capture was possible.
- The first watch attempt failed because `timeout` isn't installed on this Mac; plain `gh run watch` worked.
