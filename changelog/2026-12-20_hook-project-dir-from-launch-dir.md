# Hook messages use the launch dir, not the shell's cwd

## Bug
- A Claude Code session in the `cue-tip.media-key-experiment` worktree showed up labelled with its scratchpad dir (`/private/tmp/claude-501/s/…/scratchpad/spike`), not its project.
- Cause: `plugins/yapsody/scripts/forward.sh` sent the hook's `cwd` field as `project_dir`. That field is the shell's *current* directory, so it follows every `cd` the session makes.

## Fix
- For `claude-code`, `forward.sh` now sends `$CLAUDE_PROJECT_DIR` (the dir the session was launched in) and falls back to `cwd` only when that's unset.
- Codex keeps using `cwd`, because it has no equivalent env var.
- Worktrees still group under their main checkout, because `ProjectPalette.projectRoot` resolves the git common dir.

## Verified
- Ran the script against a fake socket: `claude-code` → `/Users/tal/Projects/cue-tip.media-key-experiment`; `codex` → the hook `cwd`.
