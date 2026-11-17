# Bluedot's paid features on the Mac

**Goal:** the Mac app gets everything of `plans/2026-11-17-bluedot-parity.md` that Windows builds, for the Mac session to build, test and merge in the native way (`plans/delia-mac-design.md`): the owner's ask of 2026-11-17, "all from paid should be in our delia app", for both apps.

**Owner decision:** "all from paid should be in our delia app" and "add note for mac session about all that features" (2026-11-17), with auto mode: build, test and merge without asking.

## How to work it

- **Specs and fixtures first:** each feature's spec is on `main`, written for Windows with the Mac named where it differs. Port its pure rule to DeliaCore, replay the shared fixture in a Swift test, then take the area off `shared/fixtures/pending.json` in the same pull request (`python tools/delia.py check` says when a Mac test reads an area still listed).
- **Strings:** the catalog already holds the Windows texts; add `mac` to a key's `platforms` when the Mac uses it, and add a key only where the Mac's words differ (as `note.trash` against Windows' `note.recycle`).
- **Order:** a feature starts on the Mac once its Windows pull request is on `main` with its spec and fixtures; the table says which pull request that is. The Mac has no summary engines yet (phase 3), no Ask anything or calendar (phase 4); the features that build on them also wait for those phases.

## The features

| Feature | Spec and fixtures | Mac notes |
|---|---|---|
| Custom note templates, a default template | [Summary](../docs/specs/summary.md) R19, R20; `summary/templates.json` | Needs the Mac's summary (phase 3) first. `templates.json` in the Mac data folder; a summary written with a user's template is `summary.json` version 2 (R10). Settings › Templates in SwiftUI. |
| Delete a note | [Note file](../docs/specs/note.md) R17 | Done on the Mac (Move to Trash); nothing to port. |
| Search and filters | [Search](../docs/specs/search.md) R1, R2; `search/search.json`, both landing with Windows Task 3 (pull request #102) | Once that is on `main`: port `found`, `words`, `fields`, `passes` to DeliaCore. A search field in the Notes sidebar (`.searchable`), the person and day filters in its menu; the person list needs the Mac's people (phase 4) for the person filter, the rest can start now. |
| Speaker insights | [Speaker insights](../docs/specs/insights.md) R1, R2; `insights/insights.json`, both landing with Windows Task 4 | Once that is on `main`: port `insights` to DeliaCore. A disclosure group under the transcript inspector, the timeline drawn with SwiftUI shapes. |
| Playback, a speaker's statements, clips | Windows Task 5 (spec lands with it) | AVPlayer over the note's kept audio (mixed with AVMutableComposition), rate 1 to 2, a line's time seeks. |
| Marks and comments on lines | Windows Task 6 | `marks.json` beside the note, as on Windows. |
| Filler words | Windows Task 7 | The same per-language list in `shared/config/`. |
| Retention | Windows Task 8 | The Mac's `retentionBytes` of `transcription-mac.json` becomes a setting, with keep-for-days. |
| Import audio or video | Windows Task 9 (design phase 9) | AVAssetReader decodes the file's sound track into the pipeline's format; a file dropped on the window or the Dock icon. |
| Webhook on a click | Windows Task 10 | The address in the Keychain; the AGENTS.md data list names it for both apps. |
| Ask about one call; times that open the transcript | Windows Task 11 | Needs Ask anything (phase 4). |
| Follow-up email in the mail app | Windows Task 12 | `mailto:` through NSWorkspace. |
| Collections | Windows Task 13 | Same file and rules. |
| Custom vocabulary | Windows Task 14 | FluidAudio's Parakeet: check whether it takes context biasing, else the same replacements. |
| Ready notification | Windows Task 15 | UNUserNotificationCenter, asked for on first use. |
| Video and screen recording | Windows Task 16 (own plan) | ScreenCaptureKit and AVAssetWriter. |
| Spanish in the interface | The string catalog's `es`, landing with the Windows pull request that adds Spanish | That pull request teaches `tools/delialib/strings.py` a third language for all three generated accessors, the Swift one picking Spanish when the first preferred language is Spanish. Once it is on `main`: run `apps/mac/scripts/privacy-strings.py`, which writes `es.lproj`, and `xcodegen`, then check the menus, Settings, the island and the permission prompts in Spanish. |

## Done when

- Each feature above that Windows has on `main` works on the Mac, its fixture area is off `pending.json` for the Mac, and `apps/mac/scripts/check-all.sh` passes.
- `docs/platforms/mac.md` and each spec's scope line and Code section name the Mac's code.
- The owner's checks for each are listed in `docs/platforms/mac.md` (Owner checks).
