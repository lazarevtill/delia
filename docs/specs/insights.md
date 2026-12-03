# Speaker insights

Read per-speaker talk time, pace, and other estimates from a ready transcript. Start in `apps/windows/crates/delia-core/src/insights.rs`.

These metrics are derived from the transcript and speaker grouping. Check the source line and [Voice prints](voice-prints.md) before treating a speaker name or count as authoritative.

## What the user sees

- On Windows, a ready note with transcript lines has Speaker insights in its Transcript tab, under the player and above the lines ([Note file](note.md) R23), folded until opened: each speaker, most talk first, with their share of the talk, a timeline of when they spoke across the recording, their talk time, longest monologue, words a minute, marked fast over the limit, and how many questions they asked.
- On the Mac, the same Speaker insights sit in a bar over the transcript, in its inspector or below My notes in a narrow window, on the window's background, so a line scrolled under the bar never shows through it, folded until opened, which a click anywhere on its title does; the open list scrolls once it is taller than half the transcript's area.
- While the note shows its player ([Playback](playback.md) R2), each speaker has Play, which plays only their runs, one after another ([Playback](playback.md) R3).

## Rules

- **R1** The insights read the note's transcript lines by their start. A speaker's talk time is the sum of their lines' lengths, a line that ends before it starts counting none, and their share is that time as a whole percent of every speaker's, rounded, 0 when nobody's lines have length. Their words are the parts of their lines' text between white space that hold a letter or a digit, and their questions each run of `?` or `？` in their text. Their pace is their words a minute of talk time, rounded, once they talked at least `minPaceSeconds`, and it is fast over `fastWpm`. A run is a speaker's lines in a row, no other speaker's line between them, each starting at most `monologueGapMs` after the run so far ends; it spans from its first line's start to the latest end, and the longest monologue is the longest run. The speakers come most talk first, then in the order they first speak.
- **R2 (manual)** The panel shows R1 for a ready note with lines, each speaker by the note's name for them, the times as the transcript writes them, and each run on a bar as long as the recording, or its last line's end when that is later or the note has no end. The timeline has a text name for screen readers, and in a Windows contrast theme its runs take the highlight colour; on the Mac, with Increase Contrast, its runs and edge take the text colour.

## Settings and defaults

`shared/config/insights.json`:

| Key | Default | Meaning |
|---|---|---|
| `monologueGapMs` | 2000 | The longest pause between one speaker's lines in a row that keeps them one monologue (R1). |
| `minPaceSeconds` | 10 | The least talk time with a pace (R1). |
| `fastWpm` | 175 | The pace over which it is marked fast (R1). |

## Fixtures

`shared/fixtures/insights/insights.json`, replayed by the Windows and Mac tests: `{"rules", "limits", "cases": [{"name", "lines": [{"speaker", "startMs", "endMs", "text"}], "expected": [{"speaker", "talkMs", "share", "words", "wpm", "fast", "longestMs", "questions", "segments"}]}]}`.

## Code

- Windows: R1 in `insights` of `apps/windows/crates/delia-core/src/insights.rs`, tested against the fixture in `apps/windows/crates/delia-core/tests/insights_fixtures.rs`, read by `notes_insights` in `apps/windows/shell/src/notes.rs` with the limits of `shared/config/insights.json`; R2 in `apps/windows/ui/src/components/SpeakerInsights.svelte`, which reads it again when the note or its transcript changes.
- Mac: R1 in `insights` of `apps/mac/Packages/DeliaCore/Sources/DeliaCore/Insights.swift`, tested against the fixture in `apps/mac/Packages/DeliaCore/Tests/DeliaCoreTests/InsightsTests.swift`, with the limits of `shared/config/insights.json` read at launch by `AppRuntime` in `apps/mac/App/DeliaApp.swift`; R2 in `apps/mac/App/Pages/SpeakerInsightsView.swift`, a bar over the transcript of `apps/mac/App/Pages/NotePage.swift`, which works R1 out again from the transcript as it stands only while it is open; drawn in a window of the test process in `apps/mac/AppTests/TranscriptViewRenderTests.swift`, which pins the reader's line below the open bar, many speakers fitting, and a line scrolled under the bar never showing through it.

## Source reference

How much each speaker of a call talked, for how long at a stretch, how fast and how many questions they asked: the rule in `apps/windows/crates/delia-core/src/insights.rs`, the command `notes_insights` in `apps/windows/shell/src/notes.rs`, the panel in `apps/windows/ui/src/components/SpeakerInsights.svelte`, shown by `apps/windows/ui/src/components/NoteDetail.svelte`, on the Mac the rule in `apps/mac/Packages/DeliaCore/Sources/DeliaCore/Insights.swift` and the panel in `apps/mac/App/Pages/SpeakerInsightsView.swift`, shown by `apps/mac/App/Pages/NotePage.swift`, the limits in `shared/config/insights.json` and the fixtures in `shared/fixtures/insights/`.
