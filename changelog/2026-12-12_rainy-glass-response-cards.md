# Rainy glass on the response cards

- Response cards now use the reading pane's rainy glass instead of a flat dark tint over a blur. The project and turn bands, icon and text sit above it.
- The tuning panel's Glass and Background controls apply to the cards live. Reduce Motion and Reduce Transparency do too.
- Waiting cards are fogged like the paused pane. The fog clears from a card while it is open.
- Card text has the pane's dark shadow, and the header text is lighter. The old grey was hard to read on the new glass over a white window.
- Each card starts at a different point of the rain, so a stack does not repeat the same drops.
- Cards never animate at rest, open or tucked. A card draws only while its fog eases after opening or closing, and for about a second when the tuning, its size or its visibility changes, then holds a still frame.
- Superseded: an earlier pass kept an open card's rain running, which cost about 9% CPU in the app. The user wanted it frozen always.
- Tried and reverted: a CPU-rasterized, drop-free condensation-and-mist look with a random pattern per card. It looked much worse than the shader's frame.
- Cards draw at 30 frames per second. The compiled shaders are now shared by the pane and all cards.
- Cards have no wipe gesture. Without Metal they keep the old tinted blur.
- The fog easing and the accessibility checks moved out of `GlassController`, so the pane and `CardGlass` share them.

## Checked

- The Debug build succeeds.
- In a test harness with six cards on screen: 0% CPU with all of them tucked, about 4% of one core with one open, before open cards froze too. With all six animating it was about 12%.
- In the harness, a closed card froze again and a tuning change woke the tucked cards.
