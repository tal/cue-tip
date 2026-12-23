# The city scrolls with the page

- No more parallax. The background is one painting as tall as the whole page, and it scrolls exactly as far as the text, rain included.
- The buildings got taller to fill the page: skyline at the top, street and bus stop at the bottom, lit windows in between. Neon signs repeat down the page, mirrored in turn.
- With one column, the lowest neon sign is left out, because it hung behind the download steps.
- Without WebGL, the CSS skyline also scrolls away with the page instead of staying still.

## Corrections along the way

| Tried | Why it was wrong |
|---|---|
| City held still by script behind the moving page | Bounced while scrolling, and still read as parallax |
| City pinned to the window with `position: fixed` | "No parallax" meant that the background moves with the content |
