# Control cue-tip from the command line

## What changed

- `cue-tip` can now put up notifications (`notify`), read text (`say`, `read`), control playback, show status and history, clear or pause cards, open windows and quit. Before, it only had `config read` and `config write`. README → Command line has the list.
- `cue-tip open <command>` opens cue-tip first if it is not running. Without `open`, a command fails with exit status 69.
- Text from scripts is a new item source, `script`, with an optional title. Its cards have their own raindrop colour (`glass.drop_colors.script`).
- Text that was never meant to be rewritten (from scripts, or pasted with **Make speakable with Claude** off) is no longer marked "fallback" in History and the reading pane.
- The code is in `CueTip/Command/` (it replaces `Config/ConfigCommand.swift`), tests in `Tests/CommandTests.swift`, which CI runs.

## Decisions

- Text is read as written unless `--rewrite` is given. With it, reading waits for the rewrite; Read Clipboard doesn't wait, so there the rewrite only counts the next time.
- `notify --speak` never interrupts and respects paused cards. `say` always reads at once.
- `pause` and `stop` succeed when nothing is playing, so scripts don't have to check first. `skip` fails.
- An unknown word after the executable's name is now a usage error. It used to open the app.

## Learned

- Environment variables don't reach an app started with `open`. A test copy gets them from `LSEnvironment` in its Info.plist, and needs another bundle ID and no `Contents/Resources/plugins`, or it would register its own plugins.

- A review found these in the first version, all fixed: `stop` and clearing a card didn't cancel text still waiting for its rewrite; `cue-tip quit && cue-tip open` got its answer from the app that was quitting; two `open` commands at once could show the History window; `notify --speak` failed although its card was up; `config --json` printed plain text with the app closed.
- So the app now closes its socket as soon as it starts to quit, `cue-tip quit` waits until it is gone, and `open` takes a lock.

- A second review found two more, both fixed: `pause` failed while an item was loading, which then started to speak anyway; and the app answered "busy" after two seconds for work it had started and went on to finish. It now waits up to eight seconds more for that.
- A cleanup pass left one reply type for the socket (`CommandReply`), one way to connect to it, and one place for what an item is called (`QueueItem.displayName`).

## Watch out

- Only `pause`, `stop`, hiding the pane and clearing the card cancel text that waits for its rewrite. The Play/Pause hotkey, media keys and `toggle` pause what is playing, and the waiting text is still read afterwards.

- An older version can't read a history that has script items: it moves the file aside and starts empty.
- `read clipboard`, `read selection` and `check-updates` were not run in the test copy.
