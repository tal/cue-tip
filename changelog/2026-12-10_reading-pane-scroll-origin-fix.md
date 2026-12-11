# Reading pane scroll: text view pinned to the scroll origin

## What was wrong

- The reading text view sat 50pt above the clip view's origin (`textView.frame.origin.y == -50`).
- The scroll maths in `ReadingPaneDriver.updateScroll` was already the intended clamp, but it assumed the document started at the origin, so everything drawn was 50pt higher than the maths thought:
  - the first line started hidden above the pane
  - the spoken line was "centred" on the second row instead of the middle
- Earlier attempts changed the clamp itself, which was never the problem. Found by logging the view frames during playback and comparing against a screenshot.

## Change

- `CueTip/ReadingPaneDriver.swift`: new `pinDocumentOrigin()` puts the text view back at the clip view's origin. Called after every re-measure and at the top of each scroll update.

## Behaviour now (checked on screen with a 13-line test response)

| Stage | Text | Highlight |
|---|---|---|
| Start | First line at the top, no scrolling | Walks down to the middle |
| Middle | Scrolls up a line at a time | Stays on the middle row |
| End | Stops once the last line is fully in view | Walks down to the last line |

## Not done

- Why the text view ends up at -50 was not traced; the pin corrects it wherever it comes from.
- A text short enough to fit the pane was not tested on screen. The clamp gives a scroll range of zero there, so it should never scroll.
