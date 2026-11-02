# Recording and transcription

Recording a call and turning it into a saved transcript: what the user sees, the pipeline state machine both apps implement, and its fixtures in `shared/fixtures/recording/`.

## What the user sees

- Record on Home and Notes.
- While recording: the elapsed time, both sources with their level, and any warning.
- After Stop, the note shows "Transcribing" with its progress, then the transcript.
- A failed note shows why, with Retry.
- The audio is deleted once the note is saved.

## Pipeline order

1. The final transcript: the microphone, then the computer's sound.
2. Speakers and voice prints.
3. The note is saved.
4. The audio is deleted.

The pipeline is a state machine: the stage and an event give the next stage and the effects. Each app carries out the effects and reports the outcome as the next event.

## Rules

- **R1** `stop` on a recording note emits `markProcessing` then `prepareAudio`, and the stage becomes preparing.
- **R2** `audioPrepared` lists each recorded source, the microphone first, then the computer's sound, each as its chunks in time order. Chunks are decoded one at a time in that order. Each `chunkDone` for the chunk in progress emits the `decode` of the next chunk.
- **R3** A chunk of exact digital silence (every sample 0.0) is never decoded. A source whose chunks are all silent, or that has no chunk, emits no `decode`.
- **R4** After the last chunk, `diarize` is emitted when `audioPrepared` said `diarize: true`, otherwise `saveReady`. `diarized` emits `saveReady`.
- **R5** Only `saved` emits `deleteAudio`, that is, once the ready note with its final transcript is on disk.
- **R6** `stepFailed` while preparing, transcribing, diarizing or saving emits `markFailed` with the event's code and detail, and the stage becomes failed. Nothing after it runs: no later `decode`, `diarize`, `saveReady` or `deleteAudio`. The audio stays on disk.
- **R7** A failed chunk fails the whole run (R6). A transcript is never saved as complete when one of its chunks failed.
- **R8** `stepFailed` while deleting audio leaves the note ready: the stage becomes done, with no effect.
- **R9** `retry` on a failed note emits `markProcessing` and `prepareAudio`, and every chunk runs again from the start.
- **R10** `audioPrepared` with no source emits `markFailed` with `audio-missing`.
- **R11** A note's saved status sets the starting stage. Recording and processing start at recording, so `stop` resumes them; ready starts at done; failed starts at failed.
- **R12** An event that is not valid in the current stage changes nothing and emits nothing. This covers any event in done, `stop` outside recording, `retry` outside failed, `audioPrepared` outside preparing, `chunkDone` for a chunk other than the one in progress, and `diarized`, `saved` or `audioDeleted` in any other stage.

## Settings and defaults

None yet.

## Failure and privacy

- A failed step keeps the audio for Retry.
- Audio never leaves the computer.

## Fixtures

Both apps' tests replay every file in `shared/fixtures/recording/`. A pipeline fixture looks like this:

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
- Each trace entry is one event, the effects it emits, compared in order, and `stage`: the stage after the event.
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

| File | Rules | What it pins |
|---|---|---|
| `happy-path.json` | R1 R2 R4 R5 | recording; `stop`; `audioPrepared` `[[false, false], [false]]`, no diarize; decodes 0/0, 0/1, 1/0; `saveReady`; `saved` → `deleteAudio`; `audioDeleted` → done |
| `silence.json` | R3 | `[[false, true, false], [true, true], []]`: decodes 0/0 then 0/2, then `saveReady` |
| `all-silent.json` | R3 R4 | `[[true], [true]]`: `audioPrepared` emits `saveReady` at once |
| `one-source.json` | R2 | `[[false]]` (one WAV missing): decode 0/0, then `saveReady` |
| `diarize.json` | R4 | `diarize: true`: the last `chunkDone` emits `diarize`, `diarized` emits `saveReady` |
| `failed-chunk.json` | R6 R7 | `stepFailed decode-failed` on 0/1 → `markFailed`; then `chunkDone 0/2`, `saved`, `audioDeleted` emit nothing |
| `failed-diarize.json` | R6 | `diarize-failed` while diarizing → `markFailed` |
| `failed-save.json` | R5 R6 | `save-failed` while saving → `markFailed`; a later `saved` emits nothing |
| `failed-prepare.json` | R6 | `model-missing` while preparing → `markFailed` |
| `delete-fails.json` | R8 | `stepFailed delete-failed` while deleting audio → done, no effect |
| `retry.json` | R9 R11 | status failed starts at failed; `retry` → `markProcessing`, `prepareAudio`; a full run to done |
| `no-audio.json` | R10 | `audioPrepared` `[]` → `markFailed audio-missing`, with an empty `detail` |
| `start-stages.json` | R11 | recording → recording, processing → recording, ready → done, failed → failed |
| `stray-events.json` | R12 | while transcribing 0/1: `stop`, `retry`, `audioPrepared`, `chunkDone 0/0`, `chunkDone 1/0`, `saved`, `diarized`, `audioDeleted`; then in done, `stop` and `retry`. Each emits nothing and leaves the stage as it was |

## Code

- Windows: `apps/windows/crates/delia-core`: the pipeline (R1 to R12) in `apps/windows/crates/delia-core/src/pipeline.rs`, the note statuses and error codes in their fixture spellings in `apps/windows/crates/delia-core/src/note.rs`, the fixture test in `apps/windows/crates/delia-core/tests/pipeline_fixtures.rs`.
