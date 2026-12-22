# Vocabulary

Teach Delia how to write names and terms in new transcriptions. Start in `apps/windows/crates/delia-core/src/vocabulary.rs`.

Save a Heard as → Write as entry before transcribing. Existing text stays as saved until the note is transcribed again; this is a vocabulary rule, not live recognizer training.

## What the user sees

- On Windows, Settings has Vocabulary: rows of Heard as and Write as, each with Remove, Add word and Save vocabulary. Every call transcribed after a save, a call transcribed again included, is written that way; calls transcribed before stay as they are until transcribed again.
- On the Mac, Settings has the same Vocabulary section, its line under the title saying so in one sentence (`settings.vocabulary-hint`); the rows scroll once they are taller than 220 points, so Settings keeps its size. A file that cannot be set aside to `vocabulary.json.bad`, as when that name is taken by a folder, is kept as it is: the read fails and no save writes over it. A save that fails, or a file that could not be read at launch, says “Delia couldn't read or save your words, so nothing changed; try again.” (`vocabulary.not-saved`) in place of `vocabulary.error.save`, as the Mac shows no system error. The Mac writes by R2 only: FluidAudio's own vocabulary boosting is not used, as it rescores the words by their sound with a second model and so can change a word heard right into a term that sounds like it (its own notes name `Codex` on “Xcode” and `Sora` inside “Saurabh”), where R2 leaves every word it does not match as it was.

## Rules

- **R1** The vocabulary is `vocabulary.json` in the data folder: `{"version": 1, "entries": [{"heard", "written"}]}`. Save takes the rows as typed, each trimmed and its heard words apart by one space, and refuses them when a row is blank on either side (`vocabulary.error.blank`), longer than `maxChars` characters (`vocabulary.error.long`), heard as another row is, caselessly as R2 compares (`vocabulary.error.twice`), or there are more than `maxEntries` rows (`vocabulary.error.full`); a refused save keeps what was typed, and one that fails says why (`vocabulary.error.save`). A missing file is no vocabulary; one this version cannot read is renamed to `vocabulary.json.bad` and is none; one a newer version wrote is left as it is, never written over, and Settings says so (`vocabulary.error.newer`). On Windows, rows typed and not saved stay while the window lives, also when another page shows meanwhile, and Saved goes with the first change after it.
- **R2** A transcript line is written by the vocabulary as `replaced` does it, in one pass left to right: at each place a word starts, the first row in the user's order whose heard words are there, caselessly (each character in lower case, Greek's final sigma as any other), its words apart by any white space in the line and with no letter or digit just after them, is replaced by the row's written words, and the pass goes on after them; what a row wrote is never matched again, so a line grows by at most a row's written words for each of its words.
- **R3** When a run saves a note ready ([Recording and transcription](recording.md) R2, R32), each of its lines is written by the vocabulary saved then; the note file holds the written words, so search, the summary, Ask anything, the export, the webhook and the local MCP server read them. Live lines while recording and notes saved before stay as they were. At launch the notes open with the saved vocabulary, so the runs of notes left unfinished take it too.

## Settings and defaults

`shared/config/vocabulary.json`:

| Key | Default | Meaning |
|---|---|---|
| `maxEntries` | 200 | The most rows (R1). |
| `maxChars` | 80 | The longest heard or written words (R1). |

## Fixtures

`shared/fixtures/vocabulary/`, replayed by the Windows and Mac tests:

- `replace.json` (R2): `{"rules", "cases": [{"name", "text", "entries": [[heard, written]], "expected"}]}`.
- `entries.json` (R1): `{"rules", "limits", "cases": [{"name", "entries", "expected": {"entries"} | {"error"}}]}`.

## Code

- Windows: R2 in `replaced` of `apps/windows/crates/delia-core/src/vocabulary.rs`, tested against `replace.json` in `apps/windows/crates/delia-core/tests/vocabulary_fixtures.rs`; R1's file and check in `apps/windows/crates/delia-store/src/vocabulary_file.rs`, tested against `entries.json` in `apps/windows/crates/delia-store/tests/vocabulary_fixtures.rs`; R3 in `save_ready` of `apps/windows/crates/delia-notes/src/runner.rs`, with the vocabulary handed over by `Notes::set_vocabulary` in `apps/windows/crates/delia-notes/src/lib.rs`, tested in `apps/windows/crates/delia-notes/tests/runner.rs`; the commands `vocabulary_get` and `vocabulary_set` and the launch's hand-over in `apps/windows/shell/src/vocabulary.rs`; Settings' section in `apps/windows/ui/src/components/VocabularySettings.svelte`, in the Words and collections group of `apps/windows/ui/src/pages/Settings.svelte`.
- Mac: R1's check and R2 in `vocabularyChecked` and `vocabularyReplaced` of `apps/mac/Packages/DeliaCore/Sources/DeliaCore/Vocabulary.swift`, tested against both fixtures in `apps/mac/Packages/DeliaCore/Tests/DeliaCoreTests/VocabularyTests.swift`; R1's file in `loadVocabulary` and `saveVocabulary` of `apps/mac/Packages/DeliaKit/Sources/DeliaStore/VocabularyFile.swift`, tested in `apps/mac/Packages/DeliaKit/Tests/DeliaStoreTests/VocabularyFileTests.swift`; R3 in the save of `apps/mac/Packages/DeliaKit/Sources/DeliaNotes/NoteRunner.swift`, through `RunIO.vocabulary` and `TranscriptionCoordinator.vocabulary`, tested in `apps/mac/Packages/DeliaKit/Tests/DeliaNotesTests/RunnerTests.swift`; Settings' section and the launch's hand-over in `apps/mac/App/Vocabulary.swift`, tested in `apps/mac/AppTests/VocabularySettingsTests.swift`.

## Source reference

The user's vocabulary: names and terms as the transcript hears them, and as the user writes them, which each call transcribed from then on is written by; on Windows the rule in `apps/windows/crates/delia-core/src/vocabulary.rs`, the file in `apps/windows/crates/delia-store/src/vocabulary_file.rs`, the runs that take it in `apps/windows/crates/delia-notes/src/runner.rs`, the commands in `apps/windows/shell/src/vocabulary.rs`, Settings' section in `apps/windows/ui/src/components/VocabularySettings.svelte`; on the Mac the rule in `apps/mac/Packages/DeliaCore/Sources/DeliaCore/Vocabulary.swift`, the file in `apps/mac/Packages/DeliaKit/Sources/DeliaStore/VocabularyFile.swift`, the runs that take it in `apps/mac/Packages/DeliaKit/Sources/DeliaNotes/NoteRunner.swift` and Settings' section in `apps/mac/App/Vocabulary.swift`; the limits in `shared/config/vocabulary.json` and the fixtures in `shared/fixtures/vocabulary/`.
