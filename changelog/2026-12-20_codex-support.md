# yapsody works in Codex

## Plugin

- Added a Codex manifest (`.codex-plugin/plugin.json`), marketplace (`plugins/.agents/plugins/marketplace.json`) and hooks (`hooks/codex.json`): `Stop`, `PermissionRequest`, and `PreToolUse` on `request_user_input`.
- `forward.sh codex` tags messages with `"source": "codex"`. Without the argument it behaves as before for Claude Code.

## App

- `PluginLink` registers the plugin with the `codex` CLI once per user, separately from Claude Code, and updates the marketplace path when the app moves.
- New `ItemSource.codex`. `ClaudeHook` is now `AgentHook`. The raindrop colour settings are shared by both agents, so their labels are "Response" and "Question"; saved colours are kept.
- VoiceOver and History say Codex where they said Claude.

## Learned

- Codex skips plugin hooks until the user trusts them in `/hooks`. The app does not write that trust itself, because it is the user's decision.
- Codex copies local plugins to `~/.codex/plugins/cache`, so `codex.json` calls the script through the app's link to stay current. Trust covers the cached plugin, not that script.
- Codex resolves the symlink when a marketplace is added. If the app is then moved, `codex plugin marketplace list` fails until the marketplace is added again.
- An npm or bun `codex` is a node script, and a GUI app's PATH has no node, so `PluginLink` adds the usual directories.
- An older cue-tip can't read a `history.json` that contains Codex items and will move it aside.

## Tested

- codex-cli 0.179.0 in a throwaway home with a mock model: install, trust, then a finished turn, two approvals and a question all reached a fake socket.
- `PluginLink` in a throwaway home: first registration, and a moved app.
- Debug build and the playback text tests pass.
- Not tested: a real Codex session with the running app.
