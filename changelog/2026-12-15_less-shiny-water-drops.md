# Less shiny water drops

The rain drops on the glass looked too shiny to pass for real water. They read as glossy plastic beads or gel candy.

## What made them look fake

- **A big, bright glint on every drop.** The specular highlight was `pow(.., 70) * 0.45`: a large, strong white blob in the same spot on every bead, all added as pure light.
- **A bright crescent on the lower rim.** An extra `* 0.06` ring along the bottom edge looked like sphere gloss, not light passing through water.
- **Strong top-to-bottom shading.** The faked inversion `(1 - 0.10*n.y)` gave each bead a glossy, sphere-like gradient.

Real drops on glass are mostly see-through. You recognise them by the thin dark edge that refraction makes, not by highlights.

## Changes (`CueTip/Glass/RainGlass.metal`, section 6 and the bead masks)

| Term | Before | After |
|---|---|---|
| Specular exponent | 70 | 140 (smaller, tighter glint) |
| Specular strength | 0.45 | 0.14 |
| Lower-rim crescent | `ss(.75,1,l)*max(-n.y,0)*0.06` | removed |
| Caustic | none | faint spot opposite the glint, centred at n = -0.44 × light direction (≈ (0.24, -0.37)), strength 0.035, fading out at the rim |
| Faked inversion | `1 - 0.10*n.y` | `1 - 0.04*n.y` |
| Rim darkening | `ss(.55,1,l) * (0.55 + 0.35*n.y)` | `ss(.50,.90,l) * (0.55 + 0.25*n.y + 0.15*toward)`: heavier on the side facing the up-left light, band moved inward |

- No changes to uniforms, settings defaults, animation, running-drop movement or trails.
- `beadDarkness` and the other Glass Tuning sliders work as before.
- The header comment for the shader now documents the new values.
- Response cards use the same shader, so their drops change the same way.

## Verification

- The Debug `xcodebuild` succeeds, and `default.metallib` is in the app bundle.
- The project has no test target.
- The look has not been checked on screen yet. To check it, open Settings > Playback > Glass Tuning (Option-Cmd-D).

## Corrections after review

The first pass softened the bead edges (`ss(1.0, 0.72, l)`) and added rim darkening on the side *away* from the light. Code review found two problems, both now fixed:

- **The softer edge erased the rim.** Coverage started fading at l = 0.72, but the dark rim only rose from l = 0.60 and peaked at l = 1, where coverage is 0. At the top of a drop, rim contrast fell from about 0.25 to 0.14. With the glint also cut, drops risked fading into blurs. Fix: put both edges back (0.80 for beads, 0.78 for running-drop heads) and move the rim band inside the fade (`ss(.50, .90, l)`).
- **The light-side term was backwards.** A real drop is darker on the side facing the light and brighter on the far side, where it focuses light (the caustic). The term now uses `toward` instead of `away`. Weights are capped so the rim peaks at about 0.93, close to the original 0.90.

## Cleanup

- The light direction is declared once (`L`). The glint, the lit-side rim weight and the caustic centre all derive from it, so retuning the light keeps them aligned.
- Comments no longer repeat tuning numbers and history.
