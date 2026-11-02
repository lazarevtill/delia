# Mascot motion

How Delia moves in each state: the timings, the limits at small sizes and the reduced-motion behaviour. References: `shared/brand/mascot/`.

## States

| State | Timing | Geometry and behaviour |
|---|---|---|
| Idle | 4.2 s ease-in-out loop | Scale 1 → 1.018 → 1 about the body's centre |
| Listening | 1.8 s ease-in-out loop | The bottom edge only: ±6 design units at the 128-unit scale; the sloping sides stay still |
| Recording | For the whole recording | A small red light outside the body, with a dark air gap; no alarm-like flashing |
| Meeting detected | 260 ms entrance, 180 ms exit | A peek from behind a top-edge or notch-like bezel: the body is clipped at y = 64, and the eyes are raised and moved slightly inwards |
| Notes ready | 700 ms, once | One 360° turn, then a 150 ms reveal of a check; it ends on a still success pose |
| Blink | 130 ms closed, about every 5 to 8 s | The eye dots become short closed strokes with tiny lashes; never add a mouth |

## Small sizes

At 16 px there is no breathing, wave, spin or lashes: only the still triangle, the two eyes and, when needed, the recording dot. Larger UI shows the still ready check.

## Reduced motion

When the system asks for reduced motion:
- Idle stays still.
- Listening shows the still listening silhouette, `delia-listening.svg`.
- The ready check appears at once.

`delia-idle-animated.svg` and `delia-ready-animated.svg` use CSS animations that include this reduced-motion branch. `delia-listening-animated.svg` uses SMIL, so it is replaced by its still version.

The thin motion marks on the character sheet only explain the motion; they are not part of the silhouette.
