# Homebrew cask

- cue-tip installs with Homebrew from the new tap, [tal/homebrew-tap](https://github.com/tal/homebrew-tap).
- Learned: current Homebrew refuses casks from third-party taps until `brew trust`, so the instructions are tap, trust, install.
- `release.yml` has a second job, `homebrew`, that writes each release's version and SHA-256 to the cask. It is separate so that a tap problem can't break a release.
- The job needs the `HOMEBREW_TAP_DEPLOY_KEY` secret. README → Homebrew has the commands.
