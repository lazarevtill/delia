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
| Custom note templates, a default template | [Summary](../docs/specs/summary.md) R19, R20; `summary/templates.json` | Done on the Mac: `templates.json` in the Mac data folder, Settings › Templates, and the note's template picker; a summary written with a user's template is `summary.json` version 2 (R10). |
| Delete a note | [Note file](../docs/specs/note.md) R17 | Done on the Mac (Move to Trash); nothing to port. |
| Search and filters | [Search](../docs/specs/search.md) R1, R2; `search/search.json`, both landing with Windows Task 3 (pull request #102) | Once that is on `main`: port `found`, `words`, `fields`, `passes` to DeliaCore. A search field in the Notes sidebar (`.searchable`), the person and day filters in its menu; the person list needs the Mac's people (phase 4) for the person filter, the rest can start now. |
| Speaker insights | [Speaker insights](../docs/specs/insights.md) R1, R2; `insights/insights.json`, both landing with Windows Task 4 | Once that is on `main`: port `insights` to DeliaCore. A disclosure group under the transcript inspector, the timeline drawn with SwiftUI shapes. |
| Playback, a speaker's statements, clips | [Playback](../docs/specs/playback.md) R1 to R4; `playback/ranges.json`, `playback/player.json`, `playback/mix.json` (pull request #106) | AVPlayer over the note's kept audio, the two tracks mixed as `mix.json` sums them (AVMutableComposition), rate 1 to 2, a line's time seeks, the line heard marked only in its note, a speaker's runs played in turn, Save clip of the lines selected. |
| Marks and comments on lines | [Highlights](../docs/specs/marks.md) R1 to R3; `marks/marks.json` with its expected exports (pull request #118) | `marks.json` beside the note, a mark by its line's id and start; a star per line, Highlights under the transcript, the export's `## Highlights` after the summary. |
| Filler words | [Filler words](../docs/specs/fillers.md) R1, R2; `fillers/fillers.json` (pull request #107) | The same rule and `shared/config/fillers.json`; a setting, on by default, for the transcript shown and the export only. |
| Retention | [Recording and transcription](../docs/specs/recording.md) R31, R43; `retention/age.json` (pull request #108) | The Mac's `retentionBytes` of `transcription-mac.json` becomes a setting from `shared/config/retention.json`'s choices, with keep-for-days; a value the file holds that is not a choice is none. |
| Import audio or video | [Import audio or video](../docs/specs/import.md) R1 to R5; `import/titles.json` (pull request #114) | AVAssetReader decodes the first sound track into the pipeline's format through a temp file, the title from the file name, the start the earlier of its creation and change; a file dropped on the window or the Dock icon, one at a time. |
| Webhook on a click | [Webhook](../docs/specs/webhook.md) R1 to R4; `webhook/webhook.json` (pull request #111) | The address in the Keychain with its host; JSON or a Slack message (escaped, no My notes); a send only as the page showed it. |
| Ask about one call; times that open the transcript | [Ask anything](../docs/specs/ask.md) R6, [Summary](../docs/specs/summary.md) R22; the one-call cases of `ask/request.json`, `summary/times.json` (pull request #117) | Times done on the Mac: a time in a summary or a follow-up is a button that opens the transcript at its line and plays from it while the recording is kept. Ask about one call needs Ask anything (phase 4). |
| Follow-up email in the mail app | [Summary](../docs/specs/summary.md) R21; `summary/mailto.json` (pull request #110) | Done on the Mac: Open in mail app opens `mailDraft`'s `mailto:` through NSWorkspace, with no recipient until the Mac reads a call's people (phase 4). |
| Collections | [Collections](../docs/specs/collections.md) R1 to R5; `collections/rules.json`, `collections/changes.json`, the `collection` cases of `summary/templates.json` (pull request #115) | `collections.json` in the Mac data folder, a note sorted once when it becomes ready, a sidebar filter and a note's Collection. |
| Custom vocabulary | [Vocabulary](../docs/specs/vocabulary.md) R1 to R3; `vocabulary/replace.json`, `vocabulary/entries.json` (pull request #120) | The same replacements on the lines a run saves; FluidAudio's own biasing only if it respells without changing words heard right. |
| Ready notification | Windows Task 15 | UNUserNotificationCenter, asked for on first use. |
| Video and screen recording | Windows Task 16 (own plan) | ScreenCaptureKit and AVAssetWriter. |
| Spanish in the interface | The string catalog's `es`, landing with the Windows pull request that adds Spanish | That pull request teaches `tools/delialib/strings.py` a third language for all three generated accessors, the Swift one picking Spanish when the first preferred language is Spanish. Once it is on `main`: run `apps/mac/scripts/privacy-strings.py`, which writes `es.lproj`, and `xcodegen`, then check the menus, Settings, the island and the permission prompts in Spanish. |

## Windows → Mac

- **2026-11-26, Ask chooses its calls by the question and cites them** ([Ask anything](../docs/specs/ask.md) R7, R8; `ask-sources/choose.json`, `ask-sources/marks.json`, listed for the Mac in `shared/fixtures/pending.json`). Windows offers a question across calls the ready calls in the order the question gives them (its words weighed by how few calls hold them, twice in a title, people or collection; a day it names first), and sends `sourcesSystem` in place of `system`, so the answer ends a sentence with `[n]`, the call's number in the request; each mark is a button that opens its call, at the time its sentence gives. What the Mac sends is unchanged: it still reads `system` and `labels` and ignores the new keys `sourcesSystem` and `dates` of `shared/config/ask.json`. To port: `Ranking` (R7) and the marks' rule (R8) to DeliaCore, replaying both files; the plan's line names the calls by title and start, as a count of the newest no longer says which go; then send `sourcesSystem` for a question across calls and show its marks as `AskView`'s buttons, falling back to `ask.from` when the answer shows none, and take `ask-sources` off `pending.json`.

## Done when

- Each feature above that Windows has on `main` works on the Mac, its fixture area is off `pending.json` for the Mac, and `apps/mac/scripts/check-all.sh` passes.
- `docs/platforms/mac.md` and each spec's scope line and Code section name the Mac's code.
- The owner's checks for each are listed in `docs/platforms/mac.md` (Owner checks).
