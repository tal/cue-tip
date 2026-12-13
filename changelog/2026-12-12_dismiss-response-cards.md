# Dismiss buttons on response cards

## What changed

- `ResponseCardView.swift`: new `CardDismissButton` (18pt round ×) at the card's top left, shown while the card is open (hover or focus). Click → clear this card. Press and hold 0.5 s → menu: Clear This One / Clear All / Clear All and Pause for 5 Minutes; releasing the held mouse over an item picks it. New `CardDismissal` enum. The three options are also VoiceOver custom actions on the card.
- `ResponseCardPanel.swift`: Delete / Forward Delete on a focused card sends a new `CardKeyCommand.dismiss`.
- `ResponseStackController.swift`: a `dismissed` set filtered out of `waitingItems()`; "Clear All" dismisses every store item; "Pause" sets `pausedUntil` (wall clock, 5 min) and clears arrivals during it. Playing an item again removes it from `dismissed`, so a paused-partway card can return.
- `AppCoordinator` / `StatusItemController`: menu bar shows "Resume Response Cards (Paused Until h:mm)" during a pause.
- README and `docs/spec.md` §6a updated.

## Decisions made without asking

- Responses that arrive during a pause stay cleared after it ends (Do Not Disturb style), rather than popping up at the end.
- The pause runs on the wall clock, unlike the card linger countdown, which skips locked/asleep time.
- The × shows only on an open card, like macOS notification close buttons, so tucked cards stay clean.

## Not verified

- Built cleanly; not yet clicked through in the running app (menu tracking from a non-activating panel in particular).
