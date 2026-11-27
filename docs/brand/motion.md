# Motion

Use the mascot's motion references and the Windows window's motion tokens without losing reduced-motion behavior. Start in `shared/brand/mascot/` and `apps/windows/ui/src/app.css`.

Read the state and reduced-motion notes before adding animation. SVG references describe the intended motion; the platform implementation determines where it actually runs.

Neither app loads these animated files. Both tray icons are still: the Mac's is the solid art, and Windows' is the solid art at rest and the recording art while recording. The Mac's `MascotView` draws the listening wave, a blink and the ready turn itself, from the still SVGs ([Mac mascot view](#mac-mascot-view)); the welcome screen and Home show her in the window, at rest and while recording, and the notch island at rest, while recording and when notes are ready ([Mac](../platforms/mac.md#the-main-window)). Windows' pill draws her from the same files and with the Mac's drawing ([Brand identity](identity.md)), and moves her as the island does, with the same timings: the ready turn and its check in notes ready, a blink while she shows otherwise, and the wave at the louder source's level, sampled every `levelIntervalMs` while recording and drawn again only when it moves a twentieth; with Windows' animation effects off she stays still ([Windows](../platforms/windows.md#the-pill)). Neither app has meeting-detection motion.

## Reference assets

| State | Asset behaviour |
|---|---|
| Idle | `delia-idle-animated.svg`: a 4.2 s CSS ease-in-out loop, scale 1 → 1.018 → 1 about the body's centre. |
| Listening | `delia-listening-animated.svg`: a 1.8 s SMIL loop changes only the bottom curve, from flat to control points at y = 104 and 116, then flat. The default interpolation is linear; the sloping sides stay still. |
| Recording | `delia-recording.svg`: a still detached red light, with a dark gap around it. |
| Meeting detected | `delia-detected.svg`: a still peek, clipped at y = 64, with the eyes raised and moved inward. There is no entrance or exit animation. |
| Notes ready | `delia-ready-animated.svg`: one 700 ms turn. The check uses an 850 ms `step-end` animation and appears at the end; it has no 150 ms fade. |
| Blink | `delia-blink.svg`: still closed strokes with lashes. The asset has no blink timer. |

The small tray assets are still shapes. The motion marks on the character-sheet preview explain the illustrations; they are not app effects.

## Reduced motion

The idle and ready SVGs disable their CSS animations under `prefers-reduced-motion: reduce`. Idle stays still and the ready check is visible immediately. The listening SMIL asset has no reduced-motion branch. A still `delia-listening.svg` exists, but there is no app code that substitutes it.

## Mac mascot view

`MascotView` draws her in a `Canvas` from `delia-base.svg`, `delia-recording.svg` and `delia-ready.svg`, sized to fit its frame, with the timings of `shared/config/presence.json`. Her clocks are in `MascotMotion`: one blink, the end of the ready turn and the wave's cap. A `TimelineView` drives frames only for the ready turn, and only while the view is visible; when she is not visible, no timer runs. The Canvas redraws only when the frame it draws changes.

| State | What it draws |
|---|---|
| Idle | The base art, still but for a blink. |
| Listening | The recording art's body and eyes, scaled and moved by its group transform, and the red light where its file places it, grown about its centre to at least 3 points across, so it shows at the notch, still clear of her. The wave replaces the bottom segment at the sampled level, 0 to 1 ([Brand identity](identity.md)). The wave redraws at most `waveFps` times a second: a level that comes within one frame of the last redraw waits for that frame's end, and only the newest waiting level is drawn. Each frame starts when its redraw actually happens, by a monotonic clock, so a late wake cannot let the next level through early; a level drawn at once cancels any held redraw it overtakes. `presence.json` may not read the level faster than that either (`levelIntervalMs` ≥ 1000 / `waveFps`). |
| Paused | The listening drawing without the wave, with the light in the `muted` token. |
| Ready | One linear turn of `readySpinMs` about the body's own centre, at most `waveFps` frames a second. The check appears at `readyCheckMs` and stays; the timeline then stops. When the view is not visible, the check lands at once and nothing turns. |

- **Blink:** while she is idle, listening or paused, visible and with motion allowed; never in Ready. In the window she is visible while the window is on screen, so a closed or covered window schedules nothing. One blink at a time: after a random wait from `blinkMinMs` to `blinkMaxMs`, the eyes close to short lines for `blinkMs`. It draws twice, at the close and at the open, with no frames in between. Leaving those states, hiding her or turning on Reduce Motion cancels the pending blink and opens her eyes.
- **Reduce Motion:** no wave, no turn and no blink, and nothing is scheduled; the ready check shows at once. The light and the still shapes stay.
- **Colours:** the body takes the base file's gradient stops, corner to corner of the body's box, turning with her, under a light from above, a soft highlight and a little shade at her base, with a small soft shadow under her and, where the caller asks, a coral glow behind her ([Brand identity](identity.md)); the eyes take the `eyes` token. Whatever the system appearance, the light takes the dark mode's `recording` token (`muted` when paused) and the check its `success` token ([Brand colours](colours.md)).
- **Accessibility:** one image element with the label its caller passes.
- **The island:** it passes whether its panel is visible, so while the island is covered or off screen nothing is scheduled and the ready check lands at once. At rest she is a still drawing in the peek, passed as not visible, so she neither blinks nor redraws there until the island opens. It samples the level every `levelIntervalMs` only while it is visible and recording, so the wave redraws only when the sampled level changes.

## Window motion on Windows

The main window's motion is Windows' own: three durations and one curve, tokens in `apps/windows/ui/src/app.css`, from WinUI's theme resources. Every transition and animation of the page takes them; none has a duration of its own.

| Token | Value | WinUI resource | Used by |
|---|---|---|---|
| `--motion-fast` | 83 ms | `ControlFasterAnimationDuration` | a note row's menu fading in, as it answers its click at once |
| `--motion-normal` | 167 ms | `ControlFastAnimationDuration` | a note's tab panel, the sidebar search's flyout and the transcript's find bar fading in |
| `--motion-slow` | 250 ms | `ControlNormalAnimationDuration` | the selected tab's indicator and the navigation pane's coral indicator sliding to the tab or page selected next |
| `--motion-ease` | `cubic-bezier(0, 0, 0, 1)` | `ControlFastOutSlowInKeySpline` | every one of them: fast at first, settling gently |

- **Fade:** `fade-in`, in `app.css`, takes a surface from transparent to its own opacity when it appears: a tab's panel each time it is shown, the flyout each time it opens, a menu and the find bar each time they are made.
- **Slide:** the note's tabs have one indicator, and the pane's pages one, placed under or beside the current item by CSS anchor positioning (`anchor-name`, `position-anchor`, `anchor()`), and a transition on its position carries it from the item it left. A current collection's indicator is its row's own and does not slide, so the scrolling list clips it as it clips the row. No indicator takes a click from its item.
- **Nothing repeats:** each runs once on a change, with no timer and no script, so a window at rest draws nothing.
- **Reduced motion:** with Windows' Animation effects off, WebView2 reports `prefers-reduced-motion: reduce`, and the three durations are 0: a panel, flyout or menu shows at once and an indicator lands on its item.

## Source reference

The static states and three animated SVG references in `shared/brand/mascot/`, their reduced-motion branches, the Mac's `apps/mac/App/Mascot/MascotView.swift` and `apps/mac/App/Mascot/MascotMotion.swift`, and Windows' `apps/windows/ui/src/app.css` with the components that take its tokens: `App.svelte`, `NoteTabs.svelte`, `NoteList.svelte`, `SidebarSearch.svelte` and `Transcript.svelte`.
