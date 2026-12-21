# Cards stay put while the pointer is on them

- A response card no longer goes away on its own while the pointer is anywhere over it, including the × corner (which never counted as "hover" because it deliberately doesn't expand a tucked card).
- New `pointerCardID` in `ResponseStackController`, set from the same hit test as hover (`hoverTarget`), so it covers the whole rounded card shape.
- The held card:
  - skips the linger lifetime check in `waitingItems`, and is left out when scheduling the next expiry (otherwise its past deadline would refire immediately);
  - can't be pushed out by newer cards (`maxCards` / `maxCardsPerProject`): it keeps its slot and the oldest other card yields instead.
- When the pointer leaves the card, a sync runs so an overdue card expires right away.
- Clicking the card, the ×, keyboard dismiss and starting playback still remove it as before.

## Fix from code review

- **Bug in the first version (mine):** `pointerCardID` only updated on mouse moves. When cards shifted under a still pointer (a new card arriving, or ×-ing the held card), the card sliding under the cursor wasn't held and could expire there, while the card that slid away stayed held until the mouse moved.
- After every `sync`, the card under the pointer is now worked out from each card's layout target (`targetFrame`, via the new `ResponseCardPanel.visibleCardRect(inPanelFrame:)`), and a change triggers one more sync so expiry is rescheduled for the right card.
