# Response card linger setting

- Added **Settings → Playback → Keep Response Cards On Screen**: 15, 30 or 45 seconds, 1, 2, 5 or 15 minutes, or until opened. The default stays 45 seconds.
- Saved in `UserDefaults` as `responseCards.linger` (`CardLinger` enum). Changes apply immediately: shortening it dismisses older cards, and lengthening it can bring back recently dismissed ones.
- The limits of six cards in total and three per project still apply with every choice.
- Settings panes now each declare their own window height, since the Playback pane needed more room.
