// The pure helpers of the Notes page (docs/specs/recording.md, docs/specs/note.md).
import { test } from "node:test";
import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import { fileURLToPath } from "node:url";
import {
  afterTrash,
  atBottom,
  canTrash,
  clock,
  errorLabel,
  jumpToLive,
  latest,
  liveLines,
  progressbar,
  minutes,
  newerStatus,
  noteWarnings,
  pauseAction,
  progressLabel,
  speakerName,
  statusLabel,
  recordInto,
  startsInMyNotes,
  waitingView,
  warningLabel,
} from "../src/lib/notes.ts";
import type { NoteFile, NotesChanged, ProgressView, StatusView } from "../src/lib/note-file.ts";
import type { StepState, StepView } from "../src/lib/setup.ts";
import { S } from "../src/lib/strings.ts";
import events from "./fixtures/events.json" with { type: "json" };

function fixture(): NoteFile {
  const path = new URL("../../../../shared/fixtures/note/valid/ready-call.json", import.meta.url);
  return JSON.parse(readFileSync(path, { encoding: "utf-8" })) as NoteFile;
}

test("clock formats minutes and hours", () => {
  assert.equal(clock(0), "0:00");
  assert.equal(clock(75000), "1:15");
  assert.equal(clock(3725000), "1:02:05");
});

test("minutes count a short call as one and round up", () => {
  const start = 1_762_070_400_000;
  assert.equal(minutes(start, null), 1);
  assert.equal(minutes(start, start + 89999), 1);
  assert.equal(minutes(start, start + 90000), 2);
});

// The shell's Rust test serializes each event into this same fixture, so a shape the window does not read fails
// one side or the other: here at type-check time, there at `cargo test`.
const changed: NotesChanged = events["notes-changed"];
const openNote: NotesChanged = events["open-note"];
const progressEvent = events["notes-progress"] as ProgressView;
const recorderStatus = events["recorder-status"] as StatusView;

test("the events carry what the window reads", () => {
  assert.equal(changed.id, "1762070400000");
  assert.equal(openNote.id, "1762070400000");
  assert.equal(progressLabel(progressEvent.stage, progressEvent.doneMs, progressEvent.totalMs), S.notesStageMicrophone("0:28", "1:00"));
  assert.equal(recorderStatus.sources[0].level, 120);
});

test("newerStatus keeps the status with the larger seq, whichever arrives last", () => {
  const older = { ...recorderStatus, seq: 3, recording: null };
  assert.equal(newerStatus(recorderStatus, older), recorderStatus);
  assert.equal(newerStatus(older, recorderStatus), recorderStatus);
});

test("latest keeps only the answer to the newest ask, whichever arrives last", async () => {
  const ask = latest<string>();
  let answerFirst: (value: string) => void = () => {};
  const first = ask(() => new Promise((resolve) => (answerFirst = resolve)));
  const second = ask(async () => "ready");
  assert.equal(await second, "ready");
  answerFirst("processing");
  assert.equal(await first, undefined, "an older answer that lands last is dropped");
  assert.equal(await ask(async () => "next"), "next");
});

test("every status, warning and error code of the note file has its own label", () => {
  const statuses = ["draft", "recording", "processing", "ready", "failed"].map(statusLabel);
  assert.equal(new Set(statuses).size, 5);
  assert.ok(!statuses.includes("draft"), "a draft has a label of its own");
  const warnings = ["interrupted", "disconnected", "unavailable", "overrun", "write-failed"].map((code) =>
    warningLabel("microphone", code),
  );
  assert.equal(new Set(warnings).size, 5);
  const errors = ["audio-missing", "audio-unreadable", "model-missing", "decode-failed", "diarize-failed", "save-failed"].map(
    (code) => errorLabel(code, "x"),
  );
  assert.equal(new Set(errors).size, 6);
  assert.equal(errorLabel("from-a-newer-app", ""), S.errorUnexpected("from-a-newer-app"), "an unknown code is shown as it is");
  assert.equal(statusLabel("from-a-newer-app"), "from-a-newer-app");
});

test("noteWarnings lists a note's warnings in source order", () => {
  assert.deepEqual(noteWarnings(fixture()), [{ kind: "system", code: "interrupted" }]);
});

test("speakerName shows an unknown speaker by its id", () => {
  const note = fixture();
  assert.equal(speakerName(note, "me"), "Me");
  assert.equal(speakerName(note, "p9"), "p9");
});

// spec: recording R30
test("a note waiting for its engine waits while the download comes, and offers Retry download once it cannot", () => {
  const step = (state: StepState): StepView => ({ id: "model-parakeet", state, reason: null, needsUser: false, progress: null });
  const waits = { label: S.notesWaitingModel(), action: null };
  assert.deepEqual(waitingView(step("pending")), waits);
  assert.deepEqual(waitingView(step("running")), waits);
  assert.deepEqual(waitingView(undefined), waits, "before the step list arrives");
  // A failed download is retried; a skipped one runs again.
  assert.deepEqual(waitingView(step("failed")), { label: S.notesWaitingPending(), action: "retry" });
  assert.deepEqual(waitingView(step("skipped")), { label: S.notesWaitingPending(), action: "runAgain" });
});

// spec: recording R36
test("a recording offers Pause, a paused one Resume, and no recording neither", () => {
  assert.equal(recorderStatus.paused, true, "the event carries whether the recording is paused");
  assert.deepEqual(pauseAction({ ...recorderStatus, paused: false }), { command: "notes_pause", label: S.recordPause() });
  assert.deepEqual(pauseAction(recorderStatus), { command: "notes_resume", label: S.recordResume() });
  assert.equal(pauseAction({ ...recorderStatus, recording: null, paused: false }), null);
  assert.notEqual(S.recordPaused(), S.recordPause(), "the state and the action read differently");
});

// spec: note R13 R14
test("Record on a draft records into it, and anywhere else makes a new note", () => {
  const note = fixture();
  assert.equal(recordInto({ ...note, status: "draft" }), note.id);
  for (const status of ["recording", "processing", "ready", "failed"] as const) {
    assert.equal(recordInto({ ...note, status }), null, status);
  }
  assert.equal(recordInto(null), null, "no note open");
});

// spec: setup R13, note R13
test("a draft opens with the cursor in My notes, a note with a recording does not", () => {
  const note = fixture();
  assert.equal(startsInMyNotes({ ...note, status: "draft" }), true);
  for (const status of ["recording", "processing", "ready", "failed"] as const) {
    assert.equal(startsInMyNotes({ ...note, status }), false, status);
  }
});

// spec: recording R34
test("the live transcript follows only from the bottom, and Jump to live shows while it does not", () => {
  // A 1000 px page in a 400 px window: at the bottom only when scrolled 600 px, or within the pixel a scaled display
  // leaves; a page that fits is always at its bottom.
  assert.equal(atBottom(600, 400, 1000), true);
  assert.equal(atBottom(599.5, 400, 1000), true, "a fractional scroll position");
  assert.equal(atBottom(598, 400, 1000), false, "reading older lines");
  assert.equal(atBottom(0, 400, 300), true);
  const note = fixture();
  const recording = { ...note, status: "recording" as const };
  assert.equal(jumpToLive(recording, false), true);
  assert.equal(jumpToLive(recording, true), false, "already following");
  assert.equal(jumpToLive({ ...recording, lines: [] }, false), false, "no live line to jump to");
  for (const status of ["draft", "processing", "ready", "failed"] as const) {
    assert.equal(jumpToLive({ ...note, status }, false), false, status);
  }
  assert.equal(jumpToLive(null, false), false);
});

// spec: recording R34 R35
test("live lines are a polite live region while recording, and the final transcript is announced by nobody", () => {
  const note = fixture();
  assert.equal(liveLines({ ...note, status: "recording" }), "polite");
  for (const status of ["draft", "processing", "ready", "failed"] as const) {
    assert.equal(liveLines({ ...note, status }), undefined, status);
  }
});

test("a progress bar names its value in words and has none while its total is unknown", () => {
  assert.deepEqual(progressbar("Transcribing", 30_000, 120_000, "0:30 of 2:00"), {
    role: "progressbar",
    "aria-label": "Transcribing",
    "aria-valuemin": 0,
    "aria-valuemax": 120_000,
    "aria-valuenow": 30_000,
    "aria-valuetext": "0:30 of 2:00",
  });
  // A report past its total, as rounding can give, stays within it.
  assert.equal(progressbar("Transcribing", 130_000, 120_000, "")["aria-valuenow"], 120_000);
  // Nothing to measure yet: an indeterminate bar.
  const unknown = progressbar("Speakers", 0, 0, "Telling the voices apart");
  assert.equal(unknown["aria-valuenow"], undefined);
  assert.equal(unknown["aria-valuemax"], undefined);
  assert.equal(unknown["aria-valuetext"], "Telling the voices apart");
});

// spec: note R17
test("a note goes to the Recycle Bin unless it records or is transcribed, and the next one shows", () => {
  const note = (status: string) => ({ status }) as Parameters<typeof canTrash>[0];
  assert.equal(canTrash(note("ready")), true);
  assert.equal(canTrash(note("failed")), true);
  assert.equal(canTrash(note("draft")), true);
  assert.equal(canTrash(note("recording")), false);
  assert.equal(canTrash(note("processing")), false);
  assert.equal(canTrash(null), false);
  const list = [{ id: "3" }, { id: "2" }, { id: "1" }];
  assert.equal(afterTrash(list, "3", "3"), "2", "the next one");
  assert.equal(afterTrash(list, "1", "1"), "2", "the last: the one before");
  assert.equal(afterTrash([{ id: "1" }], "1", "1"), null, "the only one");
  assert.equal(afterTrash(list, "9", "9"), null, "not in the list");
  assert.equal(afterTrash(list, "3", "1"), null, "another note picked meanwhile stays");
});
