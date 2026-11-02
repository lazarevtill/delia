# Delia docs

Every doc in this repository, one line each: its title and what it covers.

## operations

- [Google Calendar access](operations/google-calendar-access.md) — How to get the Google Workspace approval that Delia's calendar features need, on Windows and on the Mac. No code reads a calendar yet; the calendar features can't connect until IT approves.

## development

- [The delia.py tool](development/tools.md) — The commands of `tools/delia.py`, their exit codes and the rules of the docs check. Code: `tools/delia.py`, `tools/delialib/`.
- [Writing docs](development/writing-docs.md) — How a doc is shaped, how a spec numbers its rules and when docs change, as enforced by `tools/delialib/docs.py`.

## brand

- [Brand colours](brand/colours.md) — The colour tokens for dark and light mode, the mascot gradient and their checked contrast. Tokens: `shared/brand/tokens/delia-colours.json`, with the same values in `shared/brand/tokens/delia-colours.css` and `shared/brand/tokens/delia-colours.csv`.
- [Brand identity](brand/identity.md) — Delia's look: the mascot, the app and tray icons and the wordmarks, where each asset lives and how to use it at small sizes. Assets: `shared/brand/mascot/`, `shared/brand/icons/`, `shared/brand/tray/`, `shared/brand/wordmarks/`.
- [Mascot motion](brand/motion.md) — How Delia moves in each state: the timings, the limits at small sizes and the reduced-motion behaviour. References: `shared/brand/mascot/`.
- [Sounds](brand/sounds.md) — The six UI sound cues and exactly how each one is synthesized. Parameters: `shared/brand/tokens/delia-sounds.json`. No sound file is rendered yet.
