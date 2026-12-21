# Switch wipe swings in an arc

The switch wipe's blade was a straight vertical line sliding side to side. It now swings like a windscreen wiper about a pivot centred below the pane.

## Changes

- **Pivot:** centred horizontally, 1.25 pane heights below the pane's bottom edge (`GLASS_SWEEP_PIVOT_DEPTH` in `GlassShaderCommon.h`, mirrored by `GlassSweepGeometry.pivotDepth` in Swift; the two values must match).
- **Uniforms:** `sweepX` / `sweepPrevX` are renamed to `sweepAngle` / `sweepPrevAngle`. Each holds radians from upright, positive toward +x. The struct layout is unchanged.
- **Blade visuals (`RainGlass.metal`):** "ahead of the blade" is now measured as arc length about the pivot, not as a difference in x, so the ridge, rubber and sheen follow the blade's slant.
- **Mask (`WipeMask.metal`):** clears the wedge of angles the blade crossed this frame, padded by 1 pt of arc.
- **Text masks (`SwitchWipeCurtain`):** the horizontal `CAGradientLayer` masks are now `CAShapeLayer` wedges about the pivot. The edge is hard where it used to have a 6 pt soft ramp, so `switchWipeEdge` is removed.
- **Swing range:** set by the bottom corners, the widest angle the blade reaches, plus the 14 pt overshoot converted to an angle at that corner.

## Unverified

- The wedge masks assume each view's backing layer uses the same coordinates as the view, flipped or not. If the text edge slants the opposite way from the blade, that assumption is wrong for the clip view.
