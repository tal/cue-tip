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

## Drop colours are configurable

- New Settings pane, **Notifications**, with a "Raindrop Colors" section: one row per `CardKind`, using the highlight colour's six preset swatches plus a custom colour well, and a Restore Defaults button.
- `HighlightColorRow` was generalised into `ColorChoiceRow`, so highlight and drop colours share one control.
- Colours are stored in `GlassSettings.dropColors` as `glass.dropColor.<kind>` in UserDefaults, in the same `#rrggbb`-or-preset format as the highlight. Glass Tuning's reset also resets them, like the highlight.
- Defaults moved from hand-picked hex values to the highlight presets: amber, coral, pink, blue, mint, violet. The glow is the same hue, more saturated (`HighlightColor.glow`).
- Open cards recolour live: `ResponseCardView` observes the settings store.
- Not verified on screen: the Notifications pane's 470 pt height is an estimate.
