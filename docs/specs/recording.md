# Recording and transcription

Windows recording and transcription in `apps/windows/crates/delia-notes`, `apps/windows/crates/delia-audio` and `apps/windows/crates/delia-core`, the Mac WAV reader in `apps/mac/Packages/DeliaKit/Sources/DeliaAudio/Wav.swift`, and fixtures in `shared/fixtures/recording/`.

The Mac app has no recording or transcription pipeline. Its packages implement the WAV reader described under Code and a separate [speech module](speech.md) used by tests and the bench. The rules below describe Windows, with Mac's WAV-reader coverage noted separately.

## What the user sees

- Record on Home and Notes, whatever the speech models are doing (R30). With a draft open in Notes, Record records into it ([Note file](note.md) R14); otherwise it makes a new note.
- While recording: the elapsed time, both sources with their level, and any warning. The recording note, selected in Notes, shows a live transcript: the microphone as Me, the computer's sound as Others (R34).
- Pause and Resume, next to Stop and in the detail of the note being recorded. While paused, "Paused" shows beside the elapsed time, which keeps counting (R36).
- The tray menu: Record or Stop, Pause or Resume while recording, Open Delia, Open last note and Quit Delia, and while recording, the elapsed time and each source's state. The tray icon shows the recording art while recording (R37).
- After Stop finishes closing devices and joining the recording threads, the list shows "Transcribing", including while the note waits behind another note or for its speech engine (R30). The detail shows progress once the runner reports it.
- A note waiting for its speech engine (R30) says so in the list and the detail: "Transcribing · waiting for the speech model" (`notes.waiting.model`) while that engine's setup step is pending or running, and "Transcription pending" (`notes.waiting.pending`) once the step failed or was skipped. A pending note's detail has Retry download, which retries the step, or runs it again when it was skipped ([Guided setup](setup.md) R4, R6).
- A failed note shows why. Retry is shown when the note has an error other than `audio-missing`.
- The audio is kept on the computer for re-transcription, under the retention budget (R31), and never leaves it.

## Pipeline order

1. The final transcript: the microphone, then the computer's sound.
2. Speakers and voice prints.
3. The note is saved.
4. The audio is kept or swept by the retention budget (R31).

The pipeline is a state machine: the stage and an event give the next stage and the effects. The Windows notes runner carries out the effects and reports the outcome as the next event. `deleteAudio` invokes the retention sweep; it does not unconditionally delete this note's audio.

## Rules

- **R1** `stop` on a recording note emits `markProcessing` then `prepareAudio`, and the stage becomes preparing.
- **R2** `audioPrepared` lists each recorded source, the microphone first, then the computer's sound, each as its chunks in time order. Chunks are decoded one at a time in that order. Each `chunkDone` for the chunk in progress emits the `decode` of the next chunk.
- **R3** A chunk of exact digital silence (every sample 0.0) is never decoded. A source whose chunks are all silent, or that has no chunk, emits no `decode`.
- **R4** After the last chunk, `diarize` is emitted when `audioPrepared` said `diarize: true`, otherwise `saveReady`. When no chunk is decoded (R3), `audioPrepared` itself emits that `diarize` or `saveReady`, so a silent recording is diarized too when `diarize` is true. `diarized` emits `saveReady`.
- **R5** Only `saved` emits `deleteAudio`, that is, once the ready note with its final transcript is on disk.
- **R6** `stepFailed` while preparing, transcribing, diarizing or saving emits `markFailed` with the event's code and detail, and the stage becomes failed. Nothing after it runs: no later `decode`, `diarize`, `saveReady` or `deleteAudio`. The audio stays on disk.
- **R7** A failed chunk fails the whole run (R6). A transcript is never saved as complete when one of its chunks failed.
- **R8** `stepFailed` while deleting audio leaves the note ready: the stage becomes done, with no effect.
- **R9** `retry` on a failed note emits `markProcessing` and `prepareAudio`, and every chunk runs again from the start.
- **R10** `audioPrepared` with no source emits `markFailed` with `audio-missing`.
- **R11** A note's saved status sets the starting stage. Recording and processing start at recording, so `stop` resumes them; ready starts at done; failed starts at failed. A draft ([Note file](note.md) R13) starts at done, as nothing runs before a recording.
- **R12** An event that is not valid in the current stage changes nothing and emits nothing. This covers any event in done, `stop` outside recording, `retry` outside failed, `audioPrepared` outside preparing, `chunkDone` for a chunk other than the one in progress, and `diarized`, `saved` or `audioDeleted` in any other stage.
- **R13** Each source has its own 16 kHz mono PCM16 WAV (`mic.wav`, `system.wav`). The tracks share a monotonic origin taken after the note is first saved and before devices open. Packets fill gaps with silence and drop overlaps beyond `alignToleranceMs`. Stop first acquires the recorder lock, which device recovery can hold. It then reads the note's wall-clock end and the tracks' shared monotonic cutoff, before closing either device or joining the threads. WAVs are cut back to that cutoff; padding uses the alignment tolerance, so a shortfall of at most `alignToleranceMs` can remain. A failed final write becomes a warning (R17). The cutoff is not taken by the UI click itself.
- **R14** A WAV cut short by a crash is read up to the end of its data. Creation flushes a 44-byte header from the writer buffer; `finish` syncs the file. Unsynced data can be lost on a power failure. The reader requires at least 44 bytes and `RIFF`, then interprets the remaining whole byte pairs as PCM16. It ignores the declared length and does not validate the other WAV format fields.
- **R15 (manual)** The microphone is Windows' default communications capture device, else the default capture device. The computer's sound is the loopback of the default communications playback device, else of the default playback device.
- **R16** A source whose device failed, disappeared or changed is reopened on the current device, at most once per `reopenAfterMs`, while the other source keeps recording.
- **R17** Capture problems become warnings on their source:
  - a WASAPI discontinuity is `interrupted`, unless no packet had come yet, or it is the computer's sound after `loopbackIdleMs` or more with no packet: a loopback delivers nothing while nothing plays, so the discontinuity lost no audio
  - a device error or change is `disconnected`
  - a full writer queue is `overrun`
  - a failed disk write is `write-failed`; the source keeps recording once the disk takes writes again, and the audio lost meanwhile reads as silence on the timeline (R13)

  Each warning is kept once, and at most `maxWarningsPerSource` per source.

- **R18** Consecutive words of one speaker join a line only when the next word starts less than `pauseSeconds` after the previous one ends and its end keeps the line strictly under `maxLineSeconds`. A word that cannot join starts its own line; a single long word is not split.
- **R19** Microphone words are the user's, Me. A word from the computer's sound goes to the voice whose turn contains its midpoint, else to the nearest turn strictly less than `assignWithinSeconds` away, else to one voice shared by the others.
- **R20** A microphone line is echo, and is dropped, when the computer's sound has the same words at the same time:
  - For a line of two words or more: at least `echoShare` of its normalized words appear in system lines overlapping it within `echoMarginSeconds`.
  - For a single word: that normalized word appears in a system line overlapping it within `echoMarginOneWordSeconds`.

  Normalization is the speech test normalization ([Speech](speech.md)). Matching uses membership, not word order or occurrence counts; each repeated microphone word can match the same system word.
- **R21** Lines are in time order, with ids `l1`, `l2`, …. Me comes first among the speakers, when Me has lines or there are no system words. The others follow as "Person 2", "Person 3", … in the order they first speak, with colours 0, 1, 2, … (as [the note file](note.md) fixes them: `me` 0, `p2` 1, `p3` 2).
- **R22** At launch, every note saved as recording or processing is run from `stop`, so a call cut short by a crash or a quit still gets its transcript; one saved as recording becomes processing in memory before it waits its turn, and a save is attempted. A failed save is logged; the next launch can still read recording from disk. A missing end time becomes the start plus its longest recording. Audio left in the folder of a ready note is swept by the retention budget (R31). A failed note keeps its audio and waits for Retry.
- **R23** The warnings recorded during the call stay in the note, after processing and after its audio is swept (R31).
- **R24** A recording in which no word was heard is saved ready, with Me as its only speaker and no lines.
- **R25** Recording starts when at least one source opens: it depends only on audio and storage, never on a speech model (R30). A source that can't be opened gets the warning `unavailable`, and the other one records alone. When neither opens, Record fails and the new note folder is removed on a best-effort basis. The note is saved as recording before its devices open, so a crash while they open leaves a note R22 resumes. A failed initial save also attempts to remove the folder. Record on a draft ([Note file](note.md) R14) records into the draft instead of a new note: the draft is saved as the recording before its devices open, and when neither opens, or a save fails, it is a draft again, with the My notes typed meanwhile.
- **R26 (manual)** A recording starts only from the user's click on Record. No code path in the app starts one on its own.
- **R27** The English reference, played through the default playback device while Delia records, comes back through capture, the pipeline and the saved note. Its word error rate on the computer's-sound lines is at most 3 points above Parakeet's on the file itself, and the note keeps its audio afterwards (R31).
- **R28** The meeting language is a setting, Auto by default, kept in `settings.json`. For an invalid settings file, Delia attempts to rename it to `settings.json.bad`, replacing an earlier one; a failed rename is ignored. A file that another program holds at launch is waited for (storage `heldAttempts`, `heldRetryMs`), and left where it is if it is still held. Either way the defaults apply. A change is saved before it is taken: one that can't be saved is refused with `settings.error.save`, and the setting stays as it was.
- **R29** Auto transcribes with Parakeet first. While GigaAM is installed or downloading (its setup step pending or running), Auto reads the microphone's speech: when at least `auto.cyrillicShare` of the letters of its first `auto.detectSeconds` of microphone speech, counted from the first word it hears, are Cyrillic, the run starts over with GigaAM. A GigaAM still downloading is waited for (R30), and the detection runs again once it is installed; a GigaAM whose download failed or was skipped leaves the run on Parakeet, which transcribes Russian too. When it stays on Parakeet, the chunks the detection read are not decoded again. A quiet start with no words does not count, and the detection reads only the microphone. Russian transcribes with GigaAM. Both sources use the same engine. A note takes the setting when it starts recording. Its language can be changed while it is recording or failed, to a language whose engine is installed (otherwise the change is refused with the words of R30), and the next run uses the new one. The detection span includes pauses after the first word; a shorter recording is judged from the words available. Words starting before the span ends contribute their alphabetic characters; only U+0400–U+04FF counts as Cyrillic. A read or decode failure in detection stops that pass and can still choose GigaAM from the words already collected. A per-note language change updates memory and attempts a save. A save failure is logged but does not reject the change. It does not switch the live decoder already running.
- **R30** Record never waits for a model: it is available whenever no recording runs, and a note records whether or not the engine of its language is installed. A run whose engine is not installed waits instead of failing: the note stays processing with its audio, the run ends, and the note runs again from `stop` (R11) by itself once setup installs that engine; notes waiting for one engine run in the order they began to wait. A missing engine is never a failure, so the runner sets no `model-missing`. The wait is kept in memory only: at launch R22 runs the note again, and it waits again while its engine is missing. Live lines start once the engine is installed (R34). The engine of a note being recorded or waiting downloads first ([Guided setup](setup.md) R17). A language change (R29) and Re-transcribe (R32) need the chosen engine installed; otherwise they are refused with `record.needs-model` or `record.needs-gigaam`.
- **R31** `audioRetentionBytes` is the target budget for the WAV bytes of ready notes. Recording, processing and failed notes do not count and are not swept. At launch and after each ready save, the oldest ready note with audio is selected while the total exceeds the budget; equal start times use lexicographic id order. Both WAV deletions are attempted independently. A failed deletion leaves that file, may still remove the other, and skips that note for the rest of the sweep. Undeletable files can leave the total above budget. After a save, `notes-changed` is sent for each fully successful deletion; a partial deletion sends no such event. The note stays ready (R8).
- **R32** A ready note can be queued for re-transcription when either WAV path exists. The selected language's model must be installed at the command check. At execution, a note that is no longer ready or has neither WAV stays unchanged. Otherwise the note takes the language and the runner processes the WAVs that remain, skipping a missing source. A successful save replaces lines and speakers and keeps warnings. One surviving WAV can therefore replace a transcript made from two sources. The check does not establish that all original audio is present. Auto follows R29.
- **R33** After the last chunk, speakers come from the computer's sound when it holds at least `callWords` words: its voices are told apart and merged ([Voice prints](voice-prints.md) R2), and the microphone stays Me. Otherwise, when the microphone holds at least `roomWords` words and more than one voice, everyone is on the microphone, as Person 1, Person 2, …: each microphone word goes to the voice whose turn contains its midpoint, else to the nearest turn however far, and the computer's words, if any, are one more person shared by the others, with microphone lines that echo them dropped (R20). Below both word thresholds the diarizer is not called. A microphone with enough words is diarized to count its voices; if only one is found, the transcript uses Me. Diarization runs only when the diarizer model is installed, so `audioPrepared` says `diarize: true` only then (R4); each person whose voice has a centroid keeps it as a voice print, in a room recording the user included ([Voice prints](voice-prints.md) R4). The runner releases its decoder reference before the diarizer loads; a concurrent live transcript can still hold the shared decoder. The diarizer reads that source one part of at most `diarizer.partSeconds` at a time, because its clustering compares every pair of the voice samples it takes from a part, so its memory grows with the square of the part's length: a source that fits one part is diarized whole; a longer one is cut where a chunk is cut ([Speech to text](speech.md) R2), in the middle of the quietest window of each part's last seconds, and its parts' voices are joined into persons by voice print ([Voice prints](voice-prints.md) R6). The note shows "Telling voices apart" (`notes.stage.speakers`) meanwhile. Progress events carry each part's start offset, but the page does not display numeric progress for this stage.
- **R34** While recording, each source's newest stretch is transcribed once it is at least `live.minSeconds` long and ends on a pause (its last `live.quietTailSeconds` stay under `live.quietPeak`) or reaches `live.maxSeconds`; a stretch at the limit is cut in the middle of its quietest `live.cutWindowSeconds` in its last `live.cutSearchSeconds`, as speech R2 cuts a chunk, because a stretch cut inside a word can decode to no words at all. Its lines appear at once, in the order of their start whichever source is decoded first: the microphone as Me, the computer's sound as Others (`notes.speaker.others`), with the ids `live-1`, `live-2`, …. A stretch that stays under `live.quietPeak` throughout is skipped. The live buffer holds at most `live.keepSeconds`, and the WAV keeps everything. The note's engine loads on a background thread after devices open, so Record does not wait for model loading; an engine not installed yet loads once setup installs it, and the live lines start then (R30). One decoder per engine serves both the live transcript and the runner. Auto uses Parakeet throughout the live transcript. Live load/decode failures leave capture running; old buffered audio can be dropped before decoding, and the final run reads the WAVs.
- **R35** The final transcript replaces the live lines when the note is saved ready. A failed run keeps them.
- **R36** Pause closes both devices completely; the recording keeps its note and its timeline's origin. The Pause's instant on the timeline is read before either device closes, as Stop reads its own (R13): each WAV ends there, cut back or padded, and is handed to the OS, so a crash during the pause keeps everything before it. While paused, no source is reopened (R16) and no warning is added. Resume reopens each source on its current device, on the same note and timeline, and the pause becomes exact digital silence in both WAVs (R13), whose chunks are never decoded (R3). A source that does not reopen gets `unavailable` and the other records alone, as at Record (R25), while R16 goes on trying; when neither reopens, the recording stays paused and Resume is refused with `record.error.no-audio`. Pause while paused and Resume while recording change nothing; with no recording, both are refused with `record.error.not-recording`. Stop works while paused: the recording ends at Stop's own instant and both WAVs are padded with silence to it. At Pause the live stretch in progress ends and is transcribed (R34); after it, the live buffer does not grow and nothing is decoded until Resume. The elapsed time counts the pause, as the WAVs, the note's length and its line times do. Nothing of the pause is saved in the note: Quit while paused stops the recording as Stop does, and after a crash R22 runs the note, its WAVs ending at the Pause. Pause and Resume are in the Record control on Home and Notes, in the detail of the note being recorded, which says "Paused" (`record.paused`) while it is, and in the tray menu (R37). Meeting detection never resumes a paused recording and never stops one by its grace. Windows implements this rule; the Mac does not yet.
- **R37** The tray menu holds Record, Open Delia, Open last note and Quit Delia. While recording, Stop and Pause, or Resume while paused, take Record's place, and above them the menu shows the elapsed time as "Recording 1:01" or "Paused 1:01" (`tray.recording`, `tray.paused`) and each source with its state (`tray.source`): its device, "Not connected" (`record.source.off`), or "Paused" (`record.paused`) while paused, when both are closed on purpose; these lines are disabled, as they only tell. The elapsed time is the recorder's, the one the window shows (R36), and the menu follows each report the recorder sends, every `monitorIntervalMs`; at rest no report comes, so nothing updates the menu and no timer runs. Record, Stop, Pause and Resume are the window's own (R25, R36), and Record makes a new note, as Record anywhere but on an open draft does ([Note file](note.md) R14). A Record or Resume that fails says why in a dialog, in the words the window uses; a Stop, Pause or Resume that finds no recording, because it ended meanwhile, says nothing. Open last note opens the window on the last note in Notes: the newest note of the list ([Note file](note.md) R7) that is not a draft, which while recording is the note being recorded. A draft is left out because it holds no call: it is the first run's page for My notes ([Note file](note.md) R13, R14), which Open Delia shows during the first run, while "last note" means the last call. With no such note, Open last note is disabled. An open window goes to the note as a click in its list does, so the My notes of the note it leaves are saved ([Note file](note.md) R12); a closed window is made again on it. The tray icon is the recording art from Record to Stop, paused or not, and the solid art otherwise ([Brand identity](../brand/identity.md)). Windows implements this rule; the Mac does not yet.

## Settings and defaults

`shared/config/recording.json`:

| Key | Default | Meaning |
|---|---|---|
| `monitorIntervalMs` | 1000 | How often a recording checks its sources' devices (R16) and reports their levels, and so how often the elapsed time and the sources' states change in the window and the tray menu (R37). A level with no audio for this long shows as 0. |
| `reopenAfterMs` | 2000 | The shortest time between two attempts to reopen a source (R16). |
| `deviceAnswerMs` | 5000 | How long opening a device may take before it counts as failed. |
| `writerQueue` | 256 | How many packets of audio wait for the WAV writer; one more is dropped as `overrun` (R17). |
| `alignToleranceMs` | 20 | How far a packet may land from the end of what is written before a gap is filled with silence or early audio is dropped (R13). |
| `maxCaptureLatencyMs` | 1000 | The longest a device may report between capturing a packet and handing it over; a longer one is a bad timestamp, and the packet lands when it arrives (R13). |
| `loopbackIdleMs` | 100 | How long the computer's sound may deliver no packet before a discontinuity counts as idle rather than `interrupted` (R17). |
| `maxWarningsPerSource` | 16 | The most warnings a source keeps (R17). |
| `probeSeconds` | 2 | How long setup's device tests listen ([Guided setup](setup.md) R16). |
| `audioRetentionBytes` | 2147483648 | Target WAV budget for ready notes (R31); above it the oldest deletable audio is swept. |
| `live.intervalMs` | 1000 | How often the live transcript takes each source's newest stretch (R34). |
| `live.minSeconds` | 1.5 | The shortest stretch the live transcript decodes (R34). |
| `live.quietTailSeconds`, `live.quietPeak` | 0.5, 0.01 | A stretch ends on a pause when its last 0.5 s stay under this peak; a stretch under it throughout is skipped (R34). |
| `live.maxSeconds` | 12 | The longest live stretch (R34). |
| `live.cutWindowSeconds`, `live.cutSearchSeconds` | 0.1, 8 | Where a stretch at the limit is cut: the middle of its quietest window this long, in its last 8 s (R34). |
| `live.keepSeconds` | 30 | The most audio of a source the live buffer holds (R34). |

The speech settings, from the chunk length to the threads and the transcript build, are in `shared/config/speech.json`: [Speech to text](speech.md).

## Failure and privacy

- A failed step keeps the audio for Retry. Final ready saves commit to disk before updating memory. Other note updates, including Stop, warnings, live lines, language and failure status, keep their memory changes and emit `notes-changed` even if saving fails. Those changes can be lost at restart.
- Audio never leaves the computer.
- A source that loses its device keeps its place on the timeline: the gap until it is reopened is silence (R13, R16), and the other source records on.

## Fixtures

The Windows tests replay every file in `shared/fixtures/recording/`. Mac has no consumer, as recorded in `shared/fixtures/pending.json`. A pipeline fixture looks like this:

```json
{
  "rules": ["R1", "R2"],
  "status": "recording",
  "start": {"type": "recording"},
  "trace": [
    {"event": {"type": "stop"},
     "effects": [{"type": "markProcessing"}, {"type": "prepareAudio"}],
     "stage": {"type": "preparing"}}
  ]
}
```

- `rules` names the rules the fixture pins. `status` is the note's saved status, and `start` the stage the pipeline starts at (R11).
- Each trace entry is one event, the effects it emits, compared in order, and `stage`: the stage after the event. A trace has at least one entry.
- Events:
  - `{"type": "stop"}`, `{"type": "retry"}`
  - `{"type": "audioPrepared", "silent": [[false, true], [false]], "diarize": false}`: one list per source, one flag per chunk, true for exact digital silence
  - `{"type": "chunkDone", "source": 0, "chunk": 1}`
  - `{"type": "diarized"}`, `{"type": "saved"}`, `{"type": "audioDeleted"}`
  - `{"type": "stepFailed", "code": "decode-failed", "detail": "…"}`
- Effects:
  - `markProcessing`, `prepareAudio`, `diarize`, `saveReady`, `deleteAudio`
  - `{"type": "decode", "source": 0, "chunk": 0}`
  - `{"type": "markFailed", "code": "…", "detail": "…"}`
- Stages: `recording`, `preparing`, `{"type": "transcribing", "source": 0, "chunk": 0}`, `diarizing`, `saving`, `deletingAudio`, `done`, `failed`.
- Error codes: `audio-missing`, `audio-unreadable`, `model-missing`, `decode-failed`, `diarize-failed`, `save-failed`, `delete-failed`.

`start-stages.json` holds the starting stages of R11 instead: `{"rules": ["R11"], "cases": [{"status": "processing", "stage": {"type": "recording"}}]}`.

Two files pin pure rules outside the state machine. These two and `start-stages.json` must exist, each with at least one case; a replay that misses one fails:

- `retention.json` (R31): `{"rules": ["R31"], "cases": [{"name": "…", "budget": 50, "notes": [{"id": "a", "startMs": 1, "status": "ready", "bytes": 40, "stuck": false}], "swept": ["a"]}]}`. The sweep is replayed with every delete succeeding: while the ready notes' bytes are over `budget`, the oldest ready note that still has audio and is not `stuck` (its delete failed) goes, ties in id order; `swept` lists them in order.
- `auto-language.json` (R29): `{"rules": ["R29"], "detectSeconds": 20, "cyrillicShare": 0.6, "cases": [{"name": "…", "words": [{"text": "…", "start": 0, "end": 0.5}], "enough": false, "russian": true}]}`. `enough`: the words span `detectSeconds`, from the first word's start to the last word's end. `russian`: at least `cyrillicShare` of the letters of the words starting within `detectSeconds` of the first word are Cyrillic (U+0400 to U+04FF); no letters is not Russian.

`pause.json` (R13, R36) pins one source's WAV through pauses, and is replayed by the track tests of `delia-audio` rather than the pipeline replay: `{"rules": ["R13", "R36"], "cases": [{"name": "…", "events": [{"type": "packet", "atMs": 0, "ms": 2000}, {"type": "pause", "atMs": 2000}, {"type": "resume"}, {"type": "stop", "atMs": 6000}], "sound": [[0, 2000]], "lengthMs": 6000}]}`. A `packet` is `ms` of sound captured at `atMs`, as a device delivers it; `pause` and `stop` carry the instant read before the devices close; after `resume`, the next packet stands for the reopened device. `sound` lists the stretches, in milliseconds, that hold the packets' audio; every other sample of the `lengthMs` WAV is exact digital silence.

| File | Rules | What it pins |
|---|---|---|
| `happy-path.json` | R1 R2 R4 R5 | recording; `stop`; `audioPrepared` `[[false, false], [false]]`, no diarize; decodes 0/0, 0/1, 1/0; `saveReady`; `saved` → `deleteAudio`; `audioDeleted` → done |
| `silence.json` | R3 | `[[false, true, false], [true, true], []]`: decodes 0/0 then 0/2, then `saveReady` |
| `muted-start.json` | R2 R3 | `[[true, false], [false]]` (the microphone starts muted): `audioPrepared` emits decode 0/1, then decode 1/0, then `saveReady` |
| `all-silent.json` | R3 R4 | `[[true], [true]]`: `audioPrepared` emits `saveReady` at once |
| `all-silent-diarize.json` | R3 R4 | `[[true], [true]]` with `diarize: true`: `audioPrepared` emits `diarize` at once, `diarized` emits `saveReady` |
| `one-source.json` | R2 | `[[false]]` (one WAV missing): decode 0/0, then `saveReady` |
| `diarize.json` | R4 | `diarize: true`: the last `chunkDone` emits `diarize`, `diarized` emits `saveReady` |
| `failed-chunk.json` | R6 R7 | `stepFailed decode-failed` on 0/1 → `markFailed`; then `chunkDone 0/2`, `saved`, `audioDeleted` emit nothing |
| `failed-diarize.json` | R6 | `diarize-failed` while diarizing → `markFailed` |
| `failed-save.json` | R5 R6 | `save-failed` while saving → `markFailed`; a later `saved` emits nothing |
| `failed-prepare.json` | R6 | `model-missing` while preparing → `markFailed` |
| `delete-fails.json` | R8 | `stepFailed delete-failed` while deleting audio → done, no effect |
| `retry.json` | R9 R11 | status failed starts at failed; `retry` → `markProcessing`, `prepareAudio`; a full run to done |
| `no-audio.json` | R10 | `audioPrepared` `[]` → `markFailed audio-missing`, with an empty `detail` |
| `start-stages.json` | R11 | recording → recording, processing → recording, ready → done, failed → failed, draft → done |
| `stray-events.json` | R12 | while transcribing 0/1: `stop`, `retry`, `audioPrepared`, `chunkDone 0/0`, `chunkDone 1/0`, `saved`, `diarized`, `audioDeleted`; then in done, `stop` and `retry`. Each emits nothing and leaves the stage as it was |
| `pause.json` | R13 R36 | pause then resume; audio a closing device delivers after the Pause's instant, cut; Stop while paused, padded to the stop; two pauses in one call; a Pause before the first packet |
| `tray-menu.json` | R37 | the tray menu's items, in order, for a recorder status and whether a last note exists: at rest before and after the first call, the first call recording with the computer's sound not connected, and paused. Each item is a command with whether it is enabled, the elapsed time, a source with its device or `null`, or a separator; the texts are the app's |

## Code

- Mac: `apps/mac/Packages/DeliaKit`: the WAV reader (R14) in `apps/mac/Packages/DeliaKit/Sources/DeliaAudio/Wav.swift`, its tests in `apps/mac/Packages/DeliaKit/Tests/DeliaAudioTests/WavTests.swift`.
- Windows: `apps/windows/crates/delia-core`: the pipeline (R1 to R12) in `apps/windows/crates/delia-core/src/pipeline.rs`, the note statuses and error codes in their fixture spellings in `apps/windows/crates/delia-core/src/note.rs`, the transcript builder (R18 to R21) in `apps/windows/crates/delia-core/src/transcript.rs`, Auto's decision (R29) in `apps/windows/crates/delia-core/src/language.rs`, the retention sweep's order (R31) in `apps/windows/crates/delia-core/src/retention.rs`, the fixture test in `apps/windows/crates/delia-core/tests/pipeline_fixtures.rs`.
- Windows: `apps/windows/crates/delia-notes`: the recorder (R22, R25, R26) and Pause and Resume (R36), the one place every control calls, in `apps/windows/crates/delia-notes/src/recorder.rs` and `src/lib.rs`, the runner (R2 to R9, R22 to R24, R30, R33, R35) in `src/runner.rs`, the engines behind a trait in `src/engines.rs`, and the runner tests in `apps/windows/crates/delia-notes/tests/runner.rs`.
- Windows: the commands and the events of `apps/windows/shell/src/notes.rs` (R22 to R25, R36), whether an engine is downloading (R29) and the setup change that lets a waiting note run (R30) in `apps/windows/shell/src/setup.rs`, and the Record control, the Notes list and detail of `apps/windows/ui/src/components/RecordControl.svelte` and `apps/windows/ui/src/pages/Notes.svelte` with their helpers in `apps/windows/ui/src/lib/notes.ts` (R26: the only start is the Record click; R30: what a waiting note shows; R36: Pause or Resume; note R14: the draft Record records into), and the end-to-end loopback proof (R27) in `apps/windows/crates/delia-notes/tests/hw_loopback.rs`.
- Windows: the tray menu and icon (R37), with the replay of `tray-menu.json`, in `apps/windows/shell/src/tray.rs`, the window Open last note opens in `apps/windows/shell/src/lib.rs`, and its `open-note` listener in `apps/windows/ui/src/App.svelte`.
- Windows: the live buffer (R34) in `apps/windows/crates/delia-audio/src/live.rs`, the live transcript thread and the shared decoders in `apps/windows/crates/delia-notes/src/lib.rs`, the cut (R34, speech R2) in `apps/windows/crates/delia-core/src/cut.rs`.
- Windows: `apps/windows/crates/delia-audio`: the WAV timeline (R13), device recovery (R16), the queue and write warnings (R17) and a source's Pause and Resume (R36), with the replay of `pause.json`, in `apps/windows/crates/delia-audio/src/track.rs`, the WAV files (R14) in `apps/windows/crates/delia-audio/src/wav.rs`, the default devices (R15) in `apps/windows/crates/delia-audio/src/device.rs`, the stream and its warnings (R17) in `apps/windows/crates/delia-audio/src/capture.rs`, and the 16 kHz resampler in `apps/windows/crates/delia-audio/src/resample.rs`.
