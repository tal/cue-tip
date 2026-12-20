# Card × stays put when a card slides out

## What changed
- The response card's × button is now pinned to one spot on screen: the top left of the tucked peek. When a card expands, the × no longer travels left with the card's edge; it stays still and ends up inside the expanded card near its top right.
- While a card enters or leaves the stack, the × rides along at the card's left edge as before.
- The expanded header row (project · thread, time) now ends 8pt before the × so they don't overlap.
- The hover "× zone" on tucked cards is now computed from the tucked × position, not the live one.

## How
- `ResponseStackController.layout` passes the pin's screen x (`visibleFrame.maxX − peekWidth + 7`) and the peek width to `ResponseCardPanel.setPresentation`.
- `ResponseCardPanel` re-pins the × (`ResponseCardView.setDismissX`) on every `didMove`/`didResize` notification, clamped between the tucked and expanded positions.

## Learned
- `panel.animator().setFrame(...)` does **not** step through an overridden `setFrame(_:display:)` (0 calls in a test), but it posts `NSWindow.didMoveNotification` on every animation frame (~26 over 0.5 s). Counter-animating views inside a sliding window has to hook the notification, not the override.
