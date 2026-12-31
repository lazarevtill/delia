# Filler words

Hide filler words in the displayed transcript and export without losing the saved transcript. Start in `apps/windows/crates/delia-core/src/fillers.rs`.

Compare the displayed line with the saved text before diagnosing a recognition problem. Hiding fillers changes presentation and export; it does not transcribe again or permanently remove the original words.

## What the user sees

- On Windows, Settings has Hide filler words in transcripts, on at first. While it is on, the note page's transcript and the Markdown export leave out "um", "uh", "э", "эм", "eh" and the like, and a line of nothing else; the saved transcript keeps every word, so turning it off shows them again. Edit text on a line opens the line as it was saved, filler words included, and saves what the field holds.
- On the Mac, Settings has the same switch in a section of its own, and the note page and Export as Text… follow it. Edit text on a line opens the line as it was saved, filler words included, and saves what the field holds.

## Rules

- **R1** A line without its filler words is its words, the parts between white space, without each one whose letters and digits, its punctuation at either end set apart, are in lower case one of `words` of `shared/config/fillers.json`, unless the word is written in capitals and has two letters or more, as an abbreviation such as "ER" is; the words left are joined by single spaces. A line with no filler stays exactly as it is. A filler's `.`, `!`, `?` or `…` goes to the end of the word before it, after that word's closing quotes or brackets and in place of a comma, colon or semicolon before them, and is dropped when there is no word before it or that word already ends its sentence, inside its closing quotes or brackets too. A filler that opened the line with a capital gives the capital to the first letter of the first word left. A filler's punctuation after its letters from its first closing quote or bracket on goes to the end of the word before it, after the sentence end it takes and, before a closing bracket, in place of a comma, colon or semicolon that word ends with; a closing quote keeps that word's comma. A filler's punctuation before its letters, as an opening quote or bracket, goes to the start of the next word left. A quote or bracket that opens just before fillers and closes just after them goes with them. The note page and the export take words out by the same rule and the same fixture.
- **R2** The switch is a setting, `hideFillers` in `settings.json`, on when the file has none, saved before it is taken ([Recording and transcription](recording.md) R28); the window hears `fillers-changed` with the new state, and the note page, listening before its first read, keeps the state it heard over a read that answers later. While it is on, the note page shows each transcript line by R1 and leaves out a line R1 leaves empty, on Windows saying so when that leaves none (`notes.only-fillers`), and the Markdown export ([Note file](note.md) R4) takes the lines the same way, as does the transcript's find bar (note R26). Edit text on a line, on both platforms, opens the line as it was saved, filler words included, and saves what the field holds (note R20). The note file, the search ([Search](search.md) R1), the summary request, Ask anything, Send to webhook and the local MCP server read the transcript as it was saved. On the Mac, which observes the setting instead of hearing an event, the note page follows each saved change at once, keeping the reader on the same line at its offset, or with its end in view when the line is now shorter than that, also through a change that leaves no line to show until a line's edit or a new transcript, a line no longer shown gives the reader's place to the nearest line shown.

The interfaces and the exporter use Unicode White_Space between words and Unicode Alphabetic or Number for the first and last character of a word. A next-line character (U+0085) separates two words. A zero-width no-break space (U+FEFF) inside a word keeps the word together. Each implementation lowercases the whole word, including a final Greek sigma, and compares the resulting spelling exactly, without Unicode normalization. On the Mac the visibility check can stop at the first ordinary word, and a line without a match keeps its original text.

## Settings and defaults

`shared/config/fillers.json`:

| Key | Default | Meaning |
|---|---|---|
| `words` | um, umm, uh, uhh, uhm, erm, hmm, mmm, э, ээ, эээ, эм, эмм, хм, ммм, eh, ehm, emm | The filler words of every language, in lower case (R1); none is also a unit or a word of its own, as "mm", "мм" or "'em" are. |

## Fixtures

`shared/fixtures/fillers/fillers.json`, replayed by the Windows tests, the shell's and the page's, and by the Mac's: `{"rules", "words", "cases": [{"name", "text", "expected"}]}`, with its own short list so a change of the shipped one changes no case.

## Code

- Windows: R1 in `without_fillers` of `apps/windows/crates/delia-core/src/fillers.rs`, tested against the fixture in `apps/windows/crates/delia-core/tests/fillers_fixtures.rs`, and in `withoutFillers` of `apps/windows/ui/src/lib/fillers.ts`, tested against it in `apps/windows/ui/tests/fillers.test.ts`; R2's switch, `fillers_get` and `fillers_set`, and the export's `tidy` in `apps/windows/shell/src/fillers.rs`, read by `notes_export` in `apps/windows/shell/src/notes.rs`; the setting in `apps/windows/crates/delia-store/src/settings.rs`.
- Mac: R1 in `withoutFillers` of `apps/mac/Packages/DeliaCore/Sources/DeliaCore/Fillers.swift`, and `onlyFillers`, whether R1 leaves a line empty, both tested against the fixture in `apps/mac/Packages/DeliaCore/Tests/DeliaCoreTests/FillersTests.swift`; R2's setting, `hideFillers` of `MacSettings` in `apps/mac/App/AppSettings.swift`, its switch, `FillersSection` in `apps/mac/App/Pages/SettingsPage.swift`, the transcript's lines in `apps/mac/App/Pages/TranscriptView.swift`, and the export's in `exportMarkdown` of `apps/mac/App/Export.swift`, with the words of `shared/config/fillers.json` read at launch by `AppRuntime` in `apps/mac/App/DeliaApp.swift`.

## Source reference

The filler words a transcript is shown and exported without: the rule in `apps/windows/crates/delia-core/src/fillers.rs` and, for the note page, `apps/windows/ui/src/lib/fillers.ts`, the switch and the export's use in `apps/windows/shell/src/fillers.rs`, the transcript in `apps/windows/ui/src/components/NoteDetail.svelte` and `apps/windows/ui/src/components/Transcript.svelte`, the switch in `apps/windows/ui/src/pages/Settings.svelte`, on the Mac the rule in `apps/mac/Packages/DeliaCore/Sources/DeliaCore/Fillers.swift`, the setting in `apps/mac/App/AppSettings.swift`, the switch in `apps/mac/App/Pages/SettingsPage.swift`, the transcript in `apps/mac/App/Pages/TranscriptView.swift` and the export in `apps/mac/App/Export.swift`, the words in `shared/config/fillers.json` and the fixtures in `shared/fixtures/fillers/`.
