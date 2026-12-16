# Raindrop colour shows the notification's type

The raindrop on each response card used to be amber for every fresh card. It is now coloured by the kind of notification (`CardKind`). Claude Code items are coloured by the hook that sent them, and other items by their source:

| Kind | Sent by | Drop colour |
| --- | --- | --- |
| Claude response | `Stop` hook | amber (unchanged) |
| Claude permission request | `Notification` hook, `permission_prompt` | coral |
| Claude question | `PreToolUse` hook, `AskUserQuestion` | pink |
| Selection | hotkey | sky blue |
| Clipboard | hotkey | mint |
| Paste | paste | lilac |

- Paused-partway cards stay grey whatever their kind. Paused is a state, not a type.
- VoiceOver labels used to say "Claude response" for every card. They now name the kind, so the type is not shown by colour alone.

## Plugin hooks

- `scripts/on-stop.sh` became `scripts/forward.sh`. It dispatches on `hook_event_name` and adds `"hook": "stop" | "permission" | "question"` to the socket message.
- `hooks.json` registers `Notification` (matcher `permission_prompt`) and `PreToolUse` (matcher `AskUserQuestion`) next to `Stop`. The script also checks `notification_type` and `tool_name` itself, and still skips subagents (`agent_id`).
- An AskUserQuestion card reads "Question? Options: A, B, or C." for each question.
- Tested with a fake socket: Stop, permission and question were forwarded; idle prompts, other tools and subagent calls were dropped.

## App

- `InboundMessage.hook` is optional: a missing value means `stop`, so an older plugin still works. An unknown value is rejected with "unsupported hook".
- `QueueItem.hook: ClaudeHook?` is set only for `.claudeCode` items.

## Corrected along the way

- The first pass read "type of notification" as `ItemSource` (Claude Code / selection / clipboard / paste). Tal meant the different Claude hooks. The per-source colours were kept for non-Claude items at Tal's request. Idle prompts and subagent stops were offered as card types and turned down.

## Plugin ships in the app, unversioned

- Tal asked for no plugin version, with Claude Code always using the plugin bundled in the app. The 1.1.0 bump from earlier in the day was dropped, along with `version` itself.
- A new build phase, "Bundle yapsody Plugin", copies `plugins/` (marketplace and plugin) to `cue-tip.app/Contents/Resources/plugins` with `rsync --delete`.
- `PluginLink` runs at launch and keeps `~/Library/Application Support/CueTip/plugins` a symlink to the running app's bundled copy. It swaps the link atomically and won't replace a real folder at that path.
- Claude Code's docs say a plugin from a marketplace added by local path loads in place at each session start and ignores its version. Added from the symlink path, the hooks follow whichever app launched last.
- Found: the existing install was added from `/Users/tal/Projects/cue-tip/plugins` and was still copied into `~/.claude/plugins/cache/tal-local/yapsody/1.0.0`. It needs re-adding from the link path (README has the commands). The docs don't say whether Claude Code follows the symlink or resolves it to the bundle path when adding; either way it ends up at an app bundle.
- Not verified yet: the link being created by a launched build, or Claude Code loading the plugin through it.

## The app registers the plugin itself

- Tal didn't want users adding anything by hand. On first launch `PluginLink` now finds the `claude` CLI (the usual install paths first, then `zsh -lc 'command -v claude'`) and runs it in the background:
  - `plugin marketplace add <link>`, after removing a `tal-local` marketplace that points anywhere else
  - `plugin install yapsody@tal-local`, unless it's already installed at user scope
- It succeeds once per user (`yapsodyRegistration` in UserDefaults goes from `pending` to `registered`), so a later uninstall in Claude Code sticks. Failures are logged, and it tries again at the next launch.
- At Tal's request, the old install was removed (`claude plugin uninstall yapsody@tal-local`, `claude plugin marketplace remove tal-local`). Until a build from this branch launches, no yapsody hooks run.
- Not verified: an actual launch doing the registration. Installing by hand to test it was blocked by the permission classifier.

## Drop colours are configurable

- New Settings pane, **Notifications**, with a "Raindrop Colors" section: one row per `CardKind`, using the highlight colour's six preset swatches plus a custom colour well, and a Restore Defaults button.
- `HighlightColorRow` was generalised into `ColorChoiceRow`, so highlight and drop colours share one control.
- Colours are stored in `GlassSettings.dropColors` as `glass.dropColor.<kind>` in UserDefaults, in the same `#rrggbb`-or-preset format as the highlight. Glass Tuning's reset also resets them, like the highlight.
- Defaults moved from hand-picked hex values to the highlight presets: amber, coral, pink, blue, mint, violet. The glow is the same hue, more saturated (`HighlightColor.glow`).
- Open cards recolour live: `ResponseCardView` observes the settings store.
- Not verified on screen: the Notifications pane's 470 pt height is an estimate.
