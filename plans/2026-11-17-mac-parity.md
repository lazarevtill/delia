# Paid notetaker features on the Mac

**Goal:** the Mac app gets everything of `plans/2026-11-17-windows-parity.md` that Windows builds, for the Mac session to build, test and merge in the native way (`plans/delia-mac-design.md`): the owner's ask of 2026-11-17, "all from paid should be in our delia app", for both apps.

**Owner decision:** "all from paid should be in our delia app" and "add note for mac session about all that features" (2026-11-17), with auto mode: build, test and merge without asking.

## How to work it

- **Specs and fixtures first:** each feature's spec is on `main`, written for Windows with the Mac named where it differs. Port its pure rule to DeliaCore, replay the shared fixture in a Swift test, then take the area off `shared/fixtures/pending.json` in the same pull request (`python tools/delia.py check` says when a Mac test reads an area still listed).
- **Strings:** the catalog already holds the Windows texts; add `mac` to a key's `platforms` when the Mac uses it, and add a key only where the Mac's words differ (as `note.trash` against Windows' `note.recycle`).
- **Order:** a feature starts on the Mac once its Windows pull request is on `main` with its spec and fixtures; the table says which pull request that is. Every feature below but video is on the Mac.

## The features

| Feature | Spec and fixtures | Mac notes |
|---|---|---|
| Custom note templates, a default template | [Summary](../docs/specs/summary.md) R19, R20; `summary/templates.json` | Done on the Mac: `templates.json` in the Mac data folder, Settings › Templates, and the note's template picker; a summary written with a user's template is `summary.json` version 2 (R10). |
| Delete a note | [Note file](../docs/specs/note.md) R17 | Done on the Mac (Move to Trash); nothing to port. |
| Search and filters | [Search](../docs/specs/search.md) R1, R2; `search/search.json`, both landing with Windows Task 3 (pull request #102) | Done on the Mac: `Search.swift` in DeliaCore, a search field in Notes' toolbar and the person and day filters in a popover. |
| Speaker insights | [Speaker insights](../docs/specs/insights.md) R1, R2; `insights/insights.json`, both landing with Windows Task 4 | Done on the Mac: `Insights.swift` in DeliaCore, Speaker insights in a bar over the transcript. |
| Playback, a speaker's statements, clips | [Playback](../docs/specs/playback.md) R1 to R4; `playback/ranges.json`, `playback/player.json`, `playback/mix.json` (pull request #106) | Done on the Mac: AVPlayer over the note's kept audio, the two tracks mixed as `mix.json` sums them (AVMutableComposition), rate 1 to 2, a line's time seeks, the line heard marked only in its note, a speaker's runs played in turn, Save clip of the lines selected. |
| Marks and comments on lines | [Highlights](../docs/specs/marks.md) R1 to R3; `marks/marks.json` with its expected exports (pull request #118) | Done on the Mac: `marks.json` beside the note, a mark by its line's id and start; a star per line, Highlights under the transcript, the export's `## Highlights` after the summary. |
| Filler words | [Filler words](../docs/specs/fillers.md) R1, R2; `fillers/fillers.json` (pull request #107) | Done on the Mac: the same rule and `shared/config/fillers.json`; a setting, on by default, for the transcript shown and the export only. |
| Retention | [Recording and transcription](../docs/specs/recording.md) R31, R43; `retention/age.json` (pull request #108) | Done on the Mac: Keep up to and Delete audio older than are settings from `shared/config/retention.json`'s choices, with keep-for-days; a value the file holds that is not a choice is none. |
| Import audio or video | [Import audio or video](../docs/specs/import.md) R1 to R5; `import/titles.json` (pull request #114) | Done on the Mac: AVAssetReader decodes the first sound track into the pipeline's format through a temp file, the title from the file name, the start the earlier of its creation and change; a file dropped on the window or the Dock icon, one at a time. |
| Webhook on a click | [Webhook](../docs/specs/webhook.md) R1 to R4; `webhook/webhook.json` (pull request #111) | Done on the Mac: the address in the Keychain with its host; JSON or a Slack message (escaped, no My notes); a send only as the page showed it. |
| Ask about one call; times that open the transcript | [Ask anything](../docs/specs/ask.md) R6, [Summary](../docs/specs/summary.md) R22; the one-call cases of `ask/request.json`, `summary/times.json` (pull request #117) | Done on the Mac: a time in a summary or a follow-up is a button that opens the transcript at its line and plays from it while the recording is kept. Ask about one call is on the call's page. |
| Follow-up email in the mail app | [Summary](../docs/specs/summary.md) R21; `summary/mailto.json` (pull request #110) | Done on the Mac: Open in mail app opens `mailDraft`'s `mailto:` through NSWorkspace, its recipients the call's people who are addresses. |
| Collections | [Collections](../docs/specs/collections.md) R1 to R5; `collections/rules.json`, `collections/changes.json`, the `collection` cases of `summary/templates.json` (pull request #115) | Done on the Mac: `collections.json` in the Mac data folder, a note sorted once when it becomes ready, a sidebar filter and a note's Collection. |
| Custom vocabulary | [Vocabulary](../docs/specs/vocabulary.md) R1 to R3; `vocabulary/replace.json`, `vocabulary/entries.json` (pull request #120) | Done on the Mac: the same replacements on the lines a run saves; FluidAudio's own biasing is not used, as it can change words heard right. |
| Ready notification | [Recording](../docs/specs/recording.md) R44 | Done on the Mac (pull request #195): UNUserNotificationCenter, asked for when the first one is due; the note's title only; a click opens the note. |
| Stop at the call's end | [Meeting detection](../docs/specs/detection.md) R5; `auto-stop/` | Done on the Mac (pull requests #202 and #257), uncut: a recording detection started, or one by hand that a heard call corroborated, stops at its call's end only once the sound is quiet and a fresh read finds no listed app on the microphone; `stop.json` and its line on the note and the island. |
| Video and screen recording | Windows Task 16 (own plan) | ScreenCaptureKit and AVAssetWriter. |
| Spanish in the interface | The string catalog's `es`, landing with the Windows pull request that adds Spanish | Done on the Mac: the Swift accessors and `es.lproj` have Spanish; checking the menus, Settings, the island and the permission prompts in Spanish on a Mac is not recorded. |

## Done when

- Each feature above that Windows has on `main` works on the Mac, its fixture area is off `pending.json` for the Mac, and `apps/mac/scripts/check-all.sh` passes.
- `docs/platforms/mac.md` and each spec's scope line and Code section name the Mac's code.
- The owner's checks for each are listed in `docs/platforms/mac.md` (Owner checks).
