# Playback

Hearing a call's kept recording in the note page and saving a part of it: the byte range in `apps/windows/crates/delia-core/src/playback.rs`, the two tracks mixed on demand in `apps/windows/crates/delia-audio/src/mix.rs`, the protocol and the clip command in `apps/windows/shell/src/playback.rs`, the player in `apps/windows/ui/src/components/Player.svelte` with its state in `apps/windows/ui/src/lib/player.ts`, the transcript's times and the clip in `apps/windows/ui/src/pages/Notes.svelte`, a speaker's Play in `apps/windows/ui/src/components/SpeakerInsights.svelte`, on the Mac the rules in `apps/mac/Packages/DeliaCore/Sources/DeliaCore/Playback.swift`, the settings in `shared/config/playback.json` and the fixtures in `shared/fixtures/playback/`.

## What the user sees

- On Windows, a ready note whose audio is kept ([Recording and transcription](recording.md) R31) has its recording under its title: the system's play, pause, position and volume controls, and a speed from 1× to 2×. Each transcript line's time plays from that line, and the line being heard is marked. Speaker insights have Play for each speaker, which plays only that speaker's runs, one after another. Save clip saves the lines selected in the transcript as a WAV where the Save As dialog says.

## Rules

- **R1** The window asks for a note's audio at `http://<scheme>.localhost/<note id>`, with `scheme` of `shared/config/playback.json`, and the shell answers from the note's two kept tracks, opened for the request and read through their handles, as one 16 kHz mono 16-bit WAV that is never written: its length is the longer track's, each sample the sum of the two tracks' samples at that place on their one timeline, held within full scale, a missing or ended track adding silence. A request with no `Range` gets the whole WAV (200); one with a single `bytes=` range gets those bytes (206, with `Content-Range`): `a-b` up to the end, `a-` at most `maxPartBytes` from `a`, `-n` the last `n`; a range that starts past the end, ends before it starts, holds two ranges or another unit is refused (416). A note that is not in the list, or whose audio is no longer kept once its tracks are open, is not found (404), so no request names a path of its own and none gets a recording cut short by a sweep. The window's content security policy lets media come from that address only.
- **R2 (manual)** While a ready note's audio is kept, the note page shows the player: the system's audio controls over R1's address and a speed of `speeds`, which the player plays at with the pitch kept. A transcript line's time is a button that plays from the line's start, named for screen readers. The line being heard, the last one that started at or before the player's time and has not ended, is marked, and only in the note it was heard in, as transcripts share line ids. A recording that cannot be read says the audio is no longer kept (`playback.gone`). A player taken off the page, as when another note is shown, is paused first.
- **R3** A speaker's Play in Speaker insights ([Speaker insights](insights.md) R1) plays that speaker's runs in order: from the first run's start, on to the next run's start when the player leaves a run, and pausing after the last. The end of the run being played is kept by a timer set for it at the playing speed, not only by the player's time reports, so another speaker is not heard in between. Playing from a line, or another speaker's Play, ends it.
- **R4** Save clip takes the lines of the transcript the user's selection touches, a selection that holds nothing touching none; with none it says to select lines first (`playback.clip-select`). The clip spans the first selected line's start to the last's end, as a WAV of R1's mix, written where the Save As dialog says, which confirms before overwriting, to a file beside it that then takes its place, so a write that fails leaves an earlier file there as it was; a cancel writes nothing. The tracks are opened once the dialog closes and read through their handles, so a sweep meanwhile takes nothing from the clip; a note whose audio is then no longer kept is refused (`playback.gone`), and a write that fails says why (`playback.clip-failed`).

## Settings and defaults

`shared/config/playback.json`:

| Key | Default | Meaning |
|---|---|---|
| `scheme` | `delia-audio` | The protocol the window asks for a note's audio by (R1); `apps/windows/shell/tauri.conf.json`'s `media-src` names it too, which `python tools/delia.py check` checks. |
| `maxPartBytes` | 1048576 | The most bytes an open range gets (R1). |
| `clipPartSeconds` | 10 | The sound a clip is mixed and written by at a time, so a long clip is never held whole (R4). |
| `speeds` | 1, 1.25, 1.5, 1.75, 2 | The speeds the player offers (R2). |

## Fixtures

`shared/fixtures/playback/`, replayed by the Windows tests, and `mix.json` and `player.json` by the Mac's, which has no byte ranges:

- `ranges.json` (R1): `{"rules", "cases": [{"name", "header", "total", "maxPart", "expected": {"start", "end", "partial"} | null}]}`.
- `mix.json` (R1, R4): `{"rules", "sampleRate", "mixes": [{"name", "mic", "system", "mixed"}], "clips": [{"name", "mic", "system", "startMs", "endMs", "samples"}]}`: the two tracks' 16-bit samples, a missing one null, the mix of them, and a clip's samples.
- `player.json` (R2 to R4): `{"rules", "lines", "heard": [{"name", "ms", "line"}], "runs", "next": [{"name", "ms", "next"}], "clips": [{"name", "selected", "clip"}]}`: the line heard at a time, where a speaker's runs go next, and a clip's span.

## Code

- Windows: the range (R1) in `byte_range` of `apps/windows/crates/delia-core/src/playback.rs`, tested against the fixture in `apps/windows/crates/delia-core/tests/playback_fixtures.rs`; the mix and the clip's WAV (R1, R4) in `apps/windows/crates/delia-audio/src/mix.rs`, tested there against `mix.json`; the protocol `serve` and the command `notes_save_clip` in `apps/windows/shell/src/playback.rs`, with the Save As dialog of `apps/windows/shell/src/export.rs`; the line being heard, a speaker's runs and the clip's span (R2 to R4) in `apps/windows/ui/src/lib/player.ts`, tested in `apps/windows/ui/tests/player.test.ts`.
- Mac: the line heard (R2), a speaker's next run (R3), a clip's span, the mix, a clip's samples and the clip's WAV header (R1, R4) in `heardLine`, `nextRun`, `clipSpan`, `mixed`, `clipRange` and `wavHeader` of `apps/mac/Packages/DeliaCore/Sources/DeliaCore/Playback.swift`, tested against `player.json` and `mix.json` in `apps/mac/Packages/DeliaCore/Tests/DeliaCoreTests/PlaybackTests.swift`.
