# Highlights

The transcript lines the user highlights on Windows, each with an optional comment: the file in `apps/windows/crates/delia-store/src/marks_file.rs`, read and written by `apps/windows/crates/delia-store/src/notes.rs`, the export in `markdown_marked` of `apps/windows/crates/delia-core/src/markdown.rs`, the commands in `apps/windows/shell/src/marks.rs`, the note page's marks in `apps/windows/ui/src/pages/Notes.svelte` and `apps/windows/ui/src/components/Highlights.svelte` with their state in `apps/windows/ui/src/lib/marks.ts`, the limits in `shared/config/marks.json` and the fixtures in `shared/fixtures/marks/`.

## What the user sees

- On Windows, each line of a ready note's transcript has a star that highlights it or takes its highlight off. Highlights, under the transcript, lists the lines highlighted in the transcript's order, each with its time, which shows the line and plays from it, a comment with Save, and Remove. The Markdown export lists them after the summary.

## Rules

- **R1** A note's marks are `notes/<id>/marks.json`, beside its note file, whose schema it leaves as it is: `{"version": 1, "marks": [{"line", "startMs", "comment"}]}`, in the order the lines were highlighted, each mark the line's id and start and the comment, null or text that is not blank, without white space at either end and at most `maxCommentChars` characters; a line is marked once, and a note has at most `maxMarks` marks. A missing file is no marks; one this version cannot read is renamed to `marks.json.bad` and is none; one a newer version wrote is left as it is, never written over, and the page says so (`marks.error.newer`), as the summary file is ([Summary and follow-ups](summary.md) R11). The file goes with its note to the Recycle Bin ([Note file](note.md) R17).
- **R2** Only a ready note's lines are highlighted: the star highlights a line the note has now, with its start, or takes its highlight off; a highlight's Save takes its comment, trimmed and none when blank, in the mark's place; Remove takes the mark away. A comment over `maxCommentChars` (`marks.error.comment-long`) and a mark past `maxMarks` (`marks.error.full`) are refused, a line the note no longer has, by the id and start clicked, is refused (`notes.error.changed`), and a save that fails says why (`marks.error.save`), also on a page opened while it ran, which reads the marks again once one is saved. A highlight also drops the marks of lines the note no longer has, by id and start, which Highlights does not show (R3), so they fill no limit. Each change is made under one lock, saved whole and then heard by the window as `marks-changed` with the note's id; the page reads the marks again, keeping only its newest read of the note shown, and its stars wait for that note's marks to be read. A note's changes are saved in turn, also while another page is shown, and the window's close waits for every change queued, as for My notes ([Note file](note.md) R12); a comment typed stays until it is saved, and a save that ends after a newer comment was typed leaves the newer one, and one refused stays to be corrected, while another note or page is shown too; each line's comment, by its id and start, is its own. A mark shows only on the line with its id and its start, so a line re-transcribed under the same id ([Recording and transcription](recording.md) R32) is not taken for it.
- **R3** Highlights lists the lines marked, in the transcript's order, each with its speaker, its time and its text as the transcript shows it, a line of only filler words hidden while Filler words is on ([Filler words](fillers.md) R2); a mark of a line the note no longer has, by its id and start, is left out. Its time scrolls the transcript to the line and, while the note's audio is kept, plays from its start ([Playback](playback.md) R2). The Markdown export ([Note file](note.md) R4), once the note's highlight saves under way have ended, puts them after the summary as `## <export.highlights>`, one item a line, `- **<speaker>** (<m:ss>): <text>`, then ` — <comment>` when it has one, and nothing when none is left.

## Settings and defaults

`shared/config/marks.json`:

| Key | Default | Meaning |
|---|---|---|
| `maxMarks` | 500 | The most lines a note has highlighted (R1). |
| `maxCommentChars` | 1000 | The longest comment (R1). |

## Fixtures

`shared/fixtures/marks/marks.json`, replayed by the Windows tests; the Mac has it pending: `{"rules", "limits", "files": [{"name", "bytes", "valid"}], "changes": [{"name", "before", "line", "startMs", "marked", "comment", "expected": {"after"} | {"error"}}], "export": [{"name", "note", "summary", "marks", "labels", "highlights", "markdown"}]}`, with the expected exports beside it.

## Code

- Windows: R1's file in `apps/windows/crates/delia-store/src/marks_file.rs`, read and written by `NoteStore::load_marks` and `NoteStore::save_marks` in `apps/windows/crates/delia-store/src/notes.rs`; R2's change in `MarksFile::changed`; R3's export in `markdown_marked` of `apps/windows/crates/delia-core/src/markdown.rs`; all tested against the fixture in `apps/windows/crates/delia-store/tests/marks_fixtures.rs`; the commands `notes_marks` and `notes_mark`, and the marks the export takes, in `apps/windows/shell/src/marks.rs`, read by `notes_export` in `apps/windows/shell/src/notes.rs`; the page's stars in `apps/windows/ui/src/pages/Notes.svelte`, its list in `apps/windows/ui/src/components/Highlights.svelte`, and `apps/windows/ui/src/lib/marks.ts` tested in `apps/windows/ui/tests/marks.test.ts`.
