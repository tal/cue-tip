# Hovering the × no longer slides a card out

## What changed

- `ResponseCardView.swift`: the × dismiss button now shows on tucked cards too (it sits inside the peek), not only open ones. New `dismissButtonContains(_:)`.
- `ResponseCardPanel.swift`: new `dismissButtonContains(screenPoint:)`.
- `ResponseStackController.pointerMoved()`: a pointer over a tucked card's × still routes clicks to that card but doesn't make it the hovered (expanded) card. An already-open card stays open while the pointer is on its ×.
- README and `docs/spec.md` updated.

## What was wrong

- The × appeared only once a card was expanded, and hovering the peek expanded the card leftward, so the × moved out from under the pointer before it could be clicked.

## Decision

- Reverses the 2026-12-12 choice to show the × only on open cards (that kept tucked cards cleaner but made the button hard to reach).

## Not verified

- Builds cleanly; not yet tried in the running app.

## Follow-up: hover intent (same day)

Reaching the × was still fidgety. To get to the ×, the pointer crossed the band and corner first, and touching those expanded the card at once.

- **No-expand zone:** the card's top-left 34×34pt (the ×, the band and the rounded corner) never expands a tucked card. `ResponseCardView.dismissZoneContains(_:)` and `ResponseCardPanel.dismissZoneContains(screenPoint:)` replace the panel's `dismissButtonContains(screenPoint:)`. Clicks still hit the × through its own `hitTest` area.
- **Wait for rest:** with no card open, a tucked card expands once the pointer has rested on it for 120 ms, or after 400 ms on it even while moving (`hoverRestDelay`, `hoverMaxDelay`, `pendingHover`, `hoverIntentTimer` in `ResponseStackController`). The timer checks again when it fires that the pointer is still on the card and outside the zone.
- Still instant: moving from one open card to another, collapsing when the pointer leaves, and keyboard focus.
- Rejected: guessing where the pointer is heading (the × is too small and too close to where the pointer comes in), and a longer fixed delay (would slow down every hover).
- Built and relaunched; not yet tried by hand.
