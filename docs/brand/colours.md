# Brand colours

Use the shared light and dark palette and check text contrast. Start in `shared/brand/tokens/delia-colours.json`.

Choose the semantic token for the role rather than copying a hex value into the app. Check normal text in both themes; decorative mascot colors and text colors are different concerns.

## Tokens

| Token | Dark mode | Light mode |
|---|---|---|
| bg | `#14141A` | `#F8F5F0` |
| surface | `#1E1E26` | `#FFFFFF` |
| text | `#F7F3EE` | `#252530` |
| muted | `#A6A1B8` | `#696377` |
| recording | `#FF4D5E` | `#BF263B` |
| success | `#7ED6AD` | `#23734F` |
| accent | `#A6A1B8` | `#6B627D` |
| coral | `#FF8575` | `#FF8575` |
| peach | `#FFC49B` | `#FFC49B` |
| eyes | `#252530` | `#252530` |

- **Gradient:** coral at 0 % to peach at 100 %, diagonally from the top left to the bottom right.
- **One ink:** a flat coral body, with the eyes as transparent cut-outs.
- **CSS:** the brand colours are on `:root`; the mode colours are under `[data-theme="dark"]` and `[data-theme="light"]`.
- The three token files hold the same values; change them together.
- **Windows:** the pill (`apps/windows/shell/src/island.rs`) embeds `delia-colours.json` and takes the dark `text`, `recording` and `muted` tokens, on black and white at the opacities of `pill` in `shared/config/presence.json`, whatever the app mode ([Windows](../platforms/windows.md#the-pill)).
- **Mac:** the app bundles `delia-colours.json`, and `BrandColours` in `apps/mac/App/Presence.swift` declares its tokens. `MascotView` takes the `eyes` token, `coral` for her glow, and the dark `recording`, `muted` and `success` tokens ([Mascot motion](motion.md)); the notch island takes the dark `recording` token for its dots and `success` for its check, on black and near-black grey, whatever the app's appearance ([Mac](../platforms/mac.md#the-notch-island)). `AppRuntime` decodes the file at startup and stops with `check-configuration` unless every token is `#RRGGBB` ([Brand identity](identity.md)).

## Text contrast

The WCAG 2.2 AA threshold for normal text is 4.5:1. Every foreground listed in the table passes against both the background and the surface of its own mode. The ratios come from linearized sRGB relative luminance, without rounding before the pass decision.

| Mode / foreground | On background | On surface |
|---|---:|---:|
| dark / text | 16.61:1 | 14.98:1 |
| dark / muted | 7.35:1 | 6.63:1 |
| dark / recording | 5.66:1 | 5.10:1 |
| dark / success | 10.58:1 | 9.54:1 |
| dark / accent | 7.35:1 | 6.63:1 |
| light / text | 13.93:1 | 15.15:1 |
| light / muted | 5.29:1 | 5.75:1 |
| light / recording | 5.43:1 | 5.91:1 |
| light / success | 5.31:1 | 5.77:1 |
| light / accent | 5.26:1 | 5.72:1 |

- In light mode, coral and peach against the background have ratios of 2.18 to 1 and 1.42 to 1. The Windows and Linux desktop places dark ink (`#1C1917`) on the light fills. Error text uses `#FF99A4` on dark and `#C42B1C` on light.
- In `apps/windows/ui/src/app.css`, the narrow selection indicators, recording dot, meter and progress fill use `--accent-strong`, coral on dark and a mix of 60% coral with 40% black in sRGB on light. These cues need at least [3 to 1 against their neighbours](https://www.w3.org/WAI/WCAG22/Understanding/non-text-contrast.html). The calendar uses the stronger colour for today's ring and the double edge of a recorded meeting.
- The recording-dot asset is detached from the coral body. Windows shows that tray asset while recording; the Mac does not ([Brand identity](identity.md)).

Reference: [WCAG 2.2, contrast (minimum)](https://www.w3.org/TR/WCAG22/#contrast-minimum).

## Source reference

The colour tokens for dark and light mode, the mascot gradient and their checked contrast. Tokens: `shared/brand/tokens/delia-colours.json`, with the same values in `shared/brand/tokens/delia-colours.css` and `shared/brand/tokens/delia-colours.csv`.
