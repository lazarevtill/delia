# Brand identity

Choose the mascot, icon, or wordmark asset for the surface you are designing. Start in `shared/brand/mascot/`.

First decide whether the asset is an app icon, a small tray/menu-bar symbol, a wordmark, or a mascot state. The artwork and contrast requirements differ by surface. The construction details below matter when changing the source art rather than merely using it.

## The mascot

Delia is a quiet rounded delta: an equilateral triangle softened at its three corners, with two dark eyes and no mouth. The name is written DELIΔ; the final Greek capital delta is a small reminder to notice change.

![The six character states](previews/delia-character-sheet.png)

- **Master:** `shared/brand/mascot/delia-base.svg` holds one closed path for the body, two eye circles, the coral→peach gradient and a hidden bottom-wave guide path.
- **States:** an SVG and a 512 px PNG for each of idle, listening, recording, detected, ready and blink, plus `delia-flat` in one coral ink with the eyes as cut-outs.
- **Motion references:** `delia-idle-animated.svg`, `delia-listening-animated.svg` and `delia-ready-animated.svg` show the motion; they are references, not app code. [Mascot motion](motion.md) has the timings.
- **Listening:** the body's straight bottom segment is replaced by the wave curve, so the silhouette stays one closed shape. The wave is never a line inside the body.
- **Mac:** the app bundles `delia-base.svg`, `delia-recording.svg` and `delia-ready.svg`. `MascotArt` in `apps/mac/App/Mascot/MascotArt.swift` reads absolute path data (M L H V C S Q Z), circles, gradient stops and one group transform: `translate(x y)`, `scale(s)` or both in that order. Any other path command, such as a relative one or an arc, any other or malformed transform, a second transform, a transform on anything but a group and any number it cannot read are errors; other elements are skipped. `bodyWithWave` swaps the body's longest horizontal line for the reversed `bottom-wave` guide, its offsets from the baseline scaled by the level, and keeps the body unchanged when the guide does not span that line exactly. At startup, `MascotResources.load` in `apps/mac/App/Presence.swift` reads the three files, `delia-colours.json` and `presence.json` from the app bundle, and `AppRuntime` keeps them as `mascot`. A missing or unreadable file, a colour token or gradient stop that is not `#RRGGBB`, or presence timings that fail validation stop startup with `check-configuration`. The welcome screen and Home show her, about 128 and 92 points tall, and the notch island at 22 points beside the notch, at rest, while recording and when notes are ready, and at 56 points in its open card. [Mascot motion](motion.md) says what `MascotView` draws.
- **Depth on the Mac:** `MascotView` keeps her shape, gradient and face and gives her depth of her own: a light from above that fades down her body, a soft highlight high on her left, a little shade at her base and a small soft shadow under her. Where its caller asks, as the island's open card does on dark, a soft glow in her coral sits behind her. She stays drawn in code.
- **Windows:** `delia_core::mascot` in `apps/windows/crates/delia-core/src/mascot.rs` reads the same files the same way, with `body_with_wave` for the wave; a number that is not finite is an error too. `frame` gives one still frame of her fitted to a size, in each pose, as the Mac's `MascotView` draws it ([Mascot motion](motion.md#mac-mascot-view)), with the colours named for the caller. The pill draws her with it, at the top of its open capsule, blinking and with her wave ([Windows](../platforms/windows.md#the-pill)). The main window shows `delia-base.svg` itself, still, in a 96 px square, on Notes while there is no note ([Windows](../platforms/windows.md#the-main-window)). `shared/fixtures/mascot/art.json` pins the brand files as read, the errors and the wave; both apps replay it, the Mac in `apps/mac/AppTests/MascotArtTests.swift`.

## App icons

- **Mac:** `shared/brand/icons/macos/` is a Big Sur-style dark squircle: a 100-unit inset on a 1024 canvas, an 824-unit continuous-corner silhouette and an offset shadow at sizes 48 px and larger; the 16, 24 and 32 px masters omit it. It has SVG masters and PNGs at 16, 24, 32, 48, 64, 128, 256, 512 and 1024 px, plus `Delia.iconset` and `Delia.icns`.
- **Windows:** `shared/brand/icons/windows/` is a flat dark plate with no shadow, at the same sizes, plus the multi-frame `Delia.ico`.
- Both plates have transparent margins. The SVG masters keep the 1024-unit design space; the size in a file name is the optical size it is tuned for, and each PNG has exactly that many pixels.

![The app icon at literal pixel sizes](previews/app-icon-size-proof.png)

## Small sizes

- Use the PNG made for the size; never scale down the 1024 px export. The 16 and 32 px masters enlarge the eyes, and the 16 px app and tray eyes are moved for optical balance.
- At 16 px keep only the triangle, the two eyes and, while recording, the detached dot. The wave, lashes and spin are for larger in-app use.

## Menu bar and tray icons

`shared/brand/tray/` holds pure black art on transparency, in three variants: `solid` and `recording` with the eyes as even-odd cut-outs, and `outline` with black eye dots in a transparent body.

- **Files:** `delia-tray-<variant>.svg` is the 22 px master (viewBox 0 0 128 128). `delia-tray-<variant>-<size>.svg` and `.png` are tuned for 16, 18, 20, 22, 24, 32, 40, 48 and 64 px. The 16 to 22 px sizes also have an `@2x.png`, named by logical size.
- **Recording:** the body is scaled to 88 % and lowered, leaving a detached dot at the top. Shape and position carry the state, not colour.
- **Mac:** load the image as an `NSImage`, set its size to the logical point size and `isTemplate = true`, with both 1x and 2x representations. macOS tints it for the menu bar; never bake in a background or force a colour. The app shows `solid` at rest and `recording` from Record to Stop, both at 18 points (`apps/mac/App/DeliaApp.swift`).
- **Windows:** pick the asset for the monitor's DPI. The nominal 16 px is 20, 24, 32, 40, 48 and 64 px at 125, 150, 200, 250, 300 and 400 %. The app reads the primary monitor's scale and the taskbar theme at startup and again when either changes, and inverts the black art for a dark taskbar. Tray art never includes the app icon's plate.

![Tray icons on a light and a dark background](previews/tray-preview.png)

Both apps show the recording variant from Record to Stop and the solid one otherwise ([Recording and transcription](../specs/recording.md) R37). Neither app selects the outline or the mascot-state assets.

## Wordmarks

`shared/brand/wordmarks/` holds custom vector letterforms for D, E, L, I and Δ, so no font is needed. The Δ is cut from the mascot's exact body, with a triangular counter (a 0.62 scaled copy) and no A crossbar.

- **Lockups:** `delia-horizontal-*` puts the mascot left of the wordmark, with a minimum width of 156 px. `delia-stacked-*` puts it above, with a minimum width of 114 px. `delia-wordmark-*` is the lettering alone.
- **Variants:** `dark` has warm white lettering for dark backgrounds, `light` has charcoal lettering, and `coral` is one `#FF8575` ink with transparent eye cut-outs. Every background is transparent.
- **Clear space:** at least one eye-to-eye distance around the whole lockup. Below the minimum widths, use the mascot or a tray asset instead.
- **In the Mac app:** About Delia shows `delia-horizontal-dark.png` or `delia-horizontal-light.png` for the current appearance (`wordmark` in `apps/mac/App/AppCommands.swift`).

![The wordmarks](previews/wordmarks-preview.png)

## Construction

![The optical construction grid of the icon](previews/icon-construction.png)

## Changing the brand

The renders are made once with standard tools and committed; `tools/` does not render them. When the brand changes, redo every affected render by hand with exact shapes, colours, sizes and transparency, and update these docs in the same commit.

## Source reference

Delia's look: the mascot, the app and tray icons and the wordmarks, where each asset lives and how to use it at small sizes. Assets: `shared/brand/mascot/`, `shared/brand/icons/`, `shared/brand/tray/`, `shared/brand/wordmarks/`; the mascot readers: `apps/mac/App/Mascot/MascotArt.swift` and `apps/windows/crates/delia-core/src/mascot.rs`; the Mac wordmark: `apps/mac/App/AppCommands.swift`.
