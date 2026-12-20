# The line wiper is a squeegee that moves the water

- The wiper now swings on an arm pivoted far below the pane (about 3400 pt on the 660 pt pane), so only a shallow piece of its arc shows. Before, it was a straight, slanted edge.
- It pushes a roll of water that swallows the beads it reaches, grows along the line, and is fatter at its lower end. Before, beads just faded out under a bright line.
- It leaves water behind: fine streaks on the wiped glass and beads along both ends of the blade, some of which drip. They dry in a few seconds, or go when the blade or a finger wipes them.
- How much water it moves follows how wet the glass is (rain and condensation). On dry glass there is no roll and no water.
- The squeegee rests on the glass between words and while paused. Before, its edge blinked off at the end of every word.
- Reduce Motion and **Line wiper: Off** still clear whole words at once, with no blade or water.

| Tuning control | Before | Now |
|---|---|---|
| Wiper slant (pt) | 0–16 (5) | Removed; the arm sets the lean |
| Wiper arc (pt) | – | 0–32 (16), saved as `glass.wiperArc` |

- Corrected: the README still listed the wiper arc from before the slanted blade and missed **Wiper lead**.
- Internals: the wipe mask is `rg16Float` (wiped, leftover water). The wiper geometry is `wiperSpace` in `GlassShaderCommon.h`, shared by both shaders.

## Fixes from the adversarial review (Opus 5.5 high, GPT-6.3-Astra medium)

| Finding | Fix |
|---|---|
| The blade, lengthened so the bow never uncovers the line, also wiped up to 71% of the start of the next, unread line (past two lines at 14pt text, arc 32) | Wiping, the blade and its water are clipped to the line plus a 7pt margin. The next line is now 22% wiped at 17pt, against 21% before this change |
| Reduce Motion mid-sweep made drips run every frame (frozen clock, running dt); Line wiper Off left water on the glass | A water mode (`off` / `settle` / `deposit`). Off clears it at once and stops the drips |
| The water ignored how wet the glass was | Scaled by a wetness value from rain and condensation, and by whether that spot was already wiped |
| A resting blade kept depositing water, and the blade missed up to 25% of old water depending on speed | Each texel counts as crossed exactly once, in the frame the blade passes it. The wipe starts exactly at the blade, so slow sweeps no longer see glass ahead of the blade as dry |
| Seeking back to an earlier line counted as crossing glass | The renderer only links frames on the same line |
| Collapsing mid-line could freeze part of the blade in the pill | No blade unless the line is inside the glass. The clipping above also keeps it away from the pill |
| Drips stopped after about 6 days of animation (Float clock) | The drip clock wraps every 256 s |
| Arc 0 still bowed by 0.5pt | Arc 0 is an exactly straight pull |
| Replaying the item that is showing put the blade on the old word until the new stream's first word | No blade or wipe until a word of the new stream is matched. Found by reading the code: `play(id)` starts with no anchor, `load(text:)` does nothing for the same text, and the driver fell back to the old index. Not reproduced in the running app |

- Checked with an offscreen harness on the built kernel (all 13 checks pass), and by rendering arcs 0, 16 and 32. Not yet watched in the running app.
