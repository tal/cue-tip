# Settings in ~/.config/cue-tip, with a command for scripts

## What changed

- Settings are in `~/.config/cue-tip/config.toml`. The file is what counts; `UserDefaults` is the app's working copy. Changes in the app are saved to the file after about half a second, and comments and unknown keys stay.
- API keys moved from `UserDefaults` to `~/.config/cue-tip/secrets.toml` (mode `600`).
- `cue-tip config read` (files → app) and `cue-tip config write` (app → file) work from any script. The app's own executable is the command and uses the existing socket. It never opens the app.
- Settings → Playback → Config File shows the path, any problem, **Reload** and **Show in Finder**.
- Window positions, voice lists, the project palette and the updater's memory stay in `UserDefaults`.
- `web/tools/speakable-sample` reads the Anthropic key from `secrets.toml`.
- New code is in `CueTip/Config/`, tests in `Tests/ConfigTests.swift`, which CI runs. README → Config file has the details and a chezmoi example.

## Decisions

- A file with any mistake is not used at all, so a typo can't reset half the settings. A missing `config.toml` is an error for `config read`, not "everything back to defaults".
- An autosave writes only what changed in the app, so an edit to another key that was not read yet survives. `config write` writes everything.
- The TOML reader is our own and covers only plain values, because it has to edit in place and keep comments.

## Learned

- Run through a symlink, `Bundle.main` has no bundle ID, so the app would use the wrong `UserDefaults`. A bare `cue-tip` from a symlink prints the usage instead of opening the app.
- `FileManager.createFile` sets the mode after creating the file, so secrets were readable by others for a moment. The file is now opened with mode `600`.
- `resolvingSymlinksInPath` leaves a symlink alone when its target does not exist.
- `CFFIXED_USER_HOME` does not isolate `UserDefaults`. Test copies of the app need another bundle ID.
- A review of the first version also found that a removed key could come back from `UserDefaults` at the next launch, that keys went missing when the move failed, and that a launch during another copy's quit skipped the config. All fixed.

- A second review found these, all fixed:
  - `config read` right after a change in the app lost that change. It is now saved first.
  - A shortcut in the file that was the default of an action the file leaves out made the whole file unusable. That action now has no shortcut until its default is free again, and there is a warning.
  - Voices read from the file always counted as typed, so one that a later version stops offering would not have gone back to the default.
  - Warnings, such as misspelled keys, only showed for `config read`. Settings shows them now, also after launch.

## Watch out

- The first launch moves the API keys, so an older version opened afterwards has none.
- The Homebrew cask does not link the command yet.
- The Settings section was not looked at on screen.
