# Mascot motion

The static states and three animated SVG references in `shared/brand/mascot/`, and their reduced-motion branches.

Neither app loads these animations. Both tray icons are still: the Mac's is the solid art, and Windows' is the solid art at rest and the recording art while recording. There is no animated meeting-detection, blink or ready-state code in either app.

## Reference assets

| State | Asset behaviour |
|---|---|
| Idle | `delia-idle-animated.svg`: a 4.2 s CSS ease-in-out loop, scale 1 → 1.018 → 1 about the body's centre. |
| Listening | `delia-listening-animated.svg`: a 1.8 s SMIL loop changes only the bottom curve, from flat to control points at y = 104 and 116, then flat. The default interpolation is linear; the sloping sides stay still. |
| Recording | `delia-recording.svg`: a still detached red light, with a dark gap around it. |
| Meeting detected | `delia-detected.svg`: a still peek, clipped at y = 64, with the eyes raised and moved inward. There is no entrance or exit animation. |
| Notes ready | `delia-ready-animated.svg`: one 700 ms turn. The check uses an 850 ms `step-end` animation and appears at the end; it has no 150 ms fade. |
| Blink | `delia-blink.svg`: still closed strokes with lashes. There is no blink timer. |

The small tray assets are still shapes. The motion marks on the character-sheet preview explain the illustrations; they are not app effects.

## Reduced motion

The idle and ready SVGs disable their CSS animations under `prefers-reduced-motion: reduce`. Idle stays still and the ready check is visible immediately. The listening SMIL asset has no reduced-motion branch. A still `delia-listening.svg` exists, but there is no app code that substitutes it.
