# Windows UI refactor

The owner's ask of 2026-11-25: review and refactor the Windows window's UI and UX. Scope: `apps/windows/ui/src/`, the specs and the Windows doc that describe what it shows, and `apps/windows/scripts/ui-check.mjs`.

## Status

The Notes component split, Notes toolbar, localized dates, Home Recent notes and the note's Notes and Transcript tabs are in the Windows source. Settings grouping and final real-window acceptance remain open. Source implementation does not establish an installed Windows pass.

## Owner's decisions (2026-11-25)

- **Note page:** tabs. A compact header (title, date, length, people, collection, a command bar), then Notes (My notes, the summary and follow-ups, Ask about this call, Send to webhook) and Transcript (the player, the lines, Highlights, Save clip, Speaker insights).
- **Shared strings:** a rewrite of a key the Mac also uses changes both apps.
- **Record on Notes:** one toolbar row, Record, Import, search and Filters; while recording, the row is the recording card. Home keeps its card.
- **Home:** Recent notes, the five newest with their status; a click opens the note.

## Calls made for the owner

- Dates in the UI language (`Intl.DateTimeFormat`), the year only when it is not this year.
- Settings: group headings and a list of buttons that scroll to each group and move the focus there; no `#anchors`, since the URL hash is the page (`lib/view.ts`).
- Delete collection asks first.
- Send to webhook keeps the sentence naming the host and what goes, before its click; it stays on the Notes tab, never a bare button in the command bar.
- After Cancel on a question (Move to Recycle Bin, Re-transcribe), the focus goes back to the button that asked it.
- No string with a number that needs a plural form; one is reworded instead.
- Export loses the accent; Write summary and Ask keep theirs.
- Insights stay folded until opened (insights R2 already says so).

## Gates for every stage

- The mock shots at 960 x 640 (the window's default), 640 x 440 (its minimum) and 1200 x 850, dark and light, with en, ru and es at 960 x 640: `_prive/ui-review/mock/shoot.mjs`.
- A harness check that a text typed in My notes of one note is never saved into another after a switch.
- `node scripts/ui-check.mjs` against a test launch, and `node scripts/check-all.mjs`.
- Local Codex and GitHub Codex; a fresh Fable review of each branch.

## Stages

1. **Split the Notes page, no behaviour change.** `pages/Notes.svelte` becomes the page, `NoteList.svelte` (search, filters, rows) and `NoteDetail.svelte` (the selected note, keyed by its id at its root), with the lines and Highlights in `Transcript.svelte`. One `RecordControl` on the page.
2. **Notes toolbar, dates and Home's recent notes.** The toolbar row with Filters folded behind a button that shows how many are set; the drop hint in the empty list and in Import's description; dates through one formatter in `lib/` with node tests; Recent notes on Home from the list the page already has.
3. **Tabs on the note page.** The header and command bar (Export, Re-transcribe, Move to Recycle Bin set apart, each question inline under the bar); Notes and Transcript as a tablist with arrow keys; both panels stay mounted, the hidden one with `hidden`, so nothing typed is lost; a recording note opens on Transcript; a time in the summary or an answer opens Transcript at its line.
4. **Settings groups.** Headings, the jump list, Delete collection's question.
5. **Real-window check** on a hidden desktop, dark, light and 640 px, before the last merge.

The UX writing of each stage lands with it, in en, ru and es.
