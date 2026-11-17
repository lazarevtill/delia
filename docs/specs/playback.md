# Playback

Hearing a call's kept recording in the note page and saving a part of it: the byte range in `apps/windows/crates/delia-core/src/playback.rs`, the two tracks mixed on demand in `apps/windows/crates/delia-audio/src/mix.rs`, the protocol and the clip command in `apps/windows/shell/src/playback.rs`, the player in `apps/windows/ui/src/components/Player.svelte` with its state in `apps/windows/ui/src/lib/player.ts`, the transcript's times and the clip in `apps/windows/ui/src/pages/Notes.svelte`, a speaker's Play in `apps/windows/ui/src/components/SpeakerInsights.svelte`, the settings in `shared/config/playback.json` and the fixtures in `shared/fixtures/playback/`.

## What the user sees

- On Windows, a ready note whose audio is kept ([Recording and transcription](recording.md) R31) has its recording under its title: the system's play, pause, position and volume controls, and a speed from 1× to 2×. Each transcript line's time plays from that line, and the line being heard is marked. Speaker insights have Play for each speaker, which plays only that speaker's runs, one after another. Save clip saves the lines selected in the transcript as a WAV where the Save As dialog says.

## Rules

- **R1** The window asks for a note's audio at `http://<scheme>.localhost/<note id>`, with `scheme` of `shared/config/playback.json`, and the shell answers from the note's two kept tracks as one 16 kHz mono 16-bit WAV that is never written: its length is the longer track's, each sample the sum of the two tracks' samples at that place on their one timeline, held within full scale, a missing or ended track adding silence. A request with no `Range` gets the whole WAV (200); one with a single `bytes=` range gets those bytes (206, with `Content-Range`): `a-b` up to the end, `a-` at most `maxPartBytes` from `a`, `-n` the last `n`; a range that starts past the end, ends before it starts, holds two ranges or another unit is refused (416). A note that is not in the list, or whose audio is no longer kept, is not found (404), so no request names a path of its own. The window's content security policy lets media come from that address only.
- **R2 (manual)** While a ready note's audio is kept, the note page shows the player: the system's audio controls over R1's address and a speed of `speeds`, which the player plays at with the pitch kept. A transcript line's time is a button that plays from the line's start, named for screen readers. The line being heard, the last one that started at or before the player's time and has not ended, is marked. A recording that cannot be read says the audio is no longer kept (`playback.gone`).
- **R3** A speaker's Play in Speaker insights ([Speaker insights](insights.md) R1) plays that speaker's runs in order: from the first run's start, on to the next run's start when the player leaves a run, and pausing after the last. Playing from a line, or another speaker's Play, ends it.
- **R4** Save clip takes the lines of the transcript the user's selection touches; with none it says to select lines first (`playback.clip-select`). The clip spans the first selected line's start to the last's end, as a WAV of R1's mix, written where the Save As dialog says, which confirms before overwriting; a cancel writes nothing. A note whose audio is no longer kept is refused (`playback.gone`), and a write that fails says why (`playback.clip-failed`).

## Settings and defaults

`shared/config/playback.json`:

| Key | Default | Meaning |
|---|---|---|
| `scheme` | `delia-audio` | The protocol the window asks for a note's audio by (R1); `apps/windows/shell/tauri.conf.json`'s `media-src` names it too. |
| `maxPartBytes` | 1048576 | The most bytes an open range gets (R1). |
| `speeds` | 1, 1.25, 1.5, 1.75, 2 | The speeds the player offers (R2). |

## Fixtures

`shared/fixtures/playback/ranges.json` (R1), replayed by the Windows tests; the Mac has it pending: `{"rules", "cases": [{"name", "header", "total", "maxPart", "expected": {"start", "end", "partial"} | null}]}`.

## Code

- Windows: the range (R1) in `byte_range` of `apps/windows/crates/delia-core/src/playback.rs`, tested against the fixture in `apps/windows/crates/delia-core/tests/playback_fixtures.rs`; the mix and the clip's WAV (R1, R4) in `apps/windows/crates/delia-audio/src/mix.rs`, tested there; the protocol `serve` and the command `notes_save_clip` in `apps/windows/shell/src/playback.rs`, with the Save As dialog of `apps/windows/shell/src/export.rs`; the line being heard, a speaker's runs and the clip's span (R2 to R4) in `apps/windows/ui/src/lib/player.ts`, tested in `apps/windows/ui/tests/player.test.ts`.
