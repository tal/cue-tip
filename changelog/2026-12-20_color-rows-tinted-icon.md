# Color rows show the chosen color on an icon

- `ColorChoiceRow` takes a required `symbol` (an SF Symbol name). Its title now starts with that symbol, drawn in the row's current color, so it changes as soon as you pick a swatch or a custom color.
- Raindrop Colors rows (Notifications settings) use `drop.fill`.
- The Highlight Color row (General settings) uses `highlighter`.
- The icon goes inside the title `Text`, not into a `Label`, so the grouped form still shows the subtitle in its secondary style.
