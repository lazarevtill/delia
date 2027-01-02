// The pure helpers of the Notes page (docs/specs/recording.md, docs/specs/note.md).
import { test } from "node:test";
import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import { fileURLToPath } from "node:url";
import {
  activity,
  afterTrash,
  atBottom,
  byDay,
  canTrash,
  deletesRow,
  clock,
  errorLabel,
  jumpToLive,
  latest,
  liveLines,
  progressbar,
  lengthText,
  minutes,
  NOTE_TABS,
  noteTabs,
  newerStatus,
  openTab,
  tabAfterKey,
  toggleRow,
  noteWarnings,
  pauseAction,
  recordHeld,
  withLive,
  progressLabel,
  recent,
  rowMeta,
  rowPeople,
  rowsBetween,
  runningProgress,
  speakerName,
  startText,
  dateLocale,
  emptyNotes,
  statusLabel,
  transcribeBar,
  recordInto,
  recordingElsewhere,
  startsInMyNotes,
  stoppedLine,
  lossLength,
  lossLines,
  shownWarnings,
  waiting,
  waitingView,
  warningLabel,
  warningsLabel,
} from "../src/lib/notes.ts";
import type { NoteFile, NoteListItem, NotesChanged, NotesLine, ProgressView, StatusView } from "../src/lib/note-file.ts";
import type { StepState, StepView } from "../src/lib/setup.ts";
import { S } from "../src/lib/strings.ts";
import events from "./fixtures/events.json" with { type: "json" };
import notesConfig from "../../../../shared/config/notes.json" with { type: "json" };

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

// spec: note R7
test("a call's length reads in hours and minutes from an hour on", () => {
  assert.equal(lengthText(1), S.notesLengthMinutes("1"));
  assert.equal(lengthText(59), S.notesLengthMinutes("59"));
  assert.equal(lengthText(60), S.notesLengthHoursEven("1"));
  assert.equal(lengthText(1198), S.notesLengthHours("19", "58"));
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

// spec: note R23
test("noteWarnings gives one line per warning, microphone first, a warning of both sources naming both", () => {
  assert.deepEqual(noteWarnings(fixture()), [{ code: "interrupted", kinds: ["system"] }]);
  const note = fixture();
  // The file lists the computer's sound first; the microphone still leads.
  note.sources = [
    { ...note.sources[1], kind: "system", warnings: ["overrun", "interrupted"] },
    { ...note.sources[0], kind: "microphone", warnings: ["interrupted"] },
  ];
  assert.deepEqual(noteWarnings(note), [
    { code: "interrupted", kinds: ["microphone", "system"] },
    { code: "overrun", kinds: ["system"] },
  ]);
  // A source that lists a warning twice still names only itself.
  note.sources = [{ ...note.sources[0], kind: "system", warnings: ["interrupted", "interrupted"] }];
  assert.deepEqual(noteWarnings(note), [{ code: "interrupted", kinds: ["system"] }]);
  note.sources = note.sources.map((source) => ({ ...source, warnings: [] }));
  assert.deepEqual(noteWarnings(note), []);
});

// spec: note R29
test("each source that lost sound has a line with its longest places in order, and says how many it leaves out", () => {
  const loss = (source: string, startMs: number, lengthMs: number) => ({ source, startMs, lengthMs });
  assert.deepEqual(lossLines([]), []);
  const microphone = loss("microphone", 12_000, 2_300);
  const system = Array.from({ length: 14 }, (_, i) => loss("system", i * 10_000, i < 2 ? 100 : 500));
  assert.deepEqual(lossLines([...system, microphone]), [
    { source: "microphone", places: [microphone], more: 0 },
    { source: "system", places: system.slice(2), more: 2 },
  ]);
  assert.equal(lossLength(2_340, "en-US"), "2.3 sec");
  assert.equal(lossLength(59_900, "ru"), "59,9 с");
  assert.equal(lossLength(90_000, "en-US"), "1.5 min");
});

// spec: note R29
test("once the places are known, they stand for the warnings that sound may be missing", () => {
  const source = { kind: "system", devices: [], received: true, peakPermille: 1, warnings: ["interrupted", "disconnected", "overrun"] };
  const note = { sources: [source] } as unknown as NoteFile;
  assert.deepEqual(shownWarnings(note, null), noteWarnings(note), "an earlier recording: not known");
  assert.deepEqual(shownWarnings(note, []), [{ code: "disconnected", kinds: ["system"] }]);
});

// spec: note R23
test("a warning of one source names it, one of both sources is one sentence of its own", () => {
  assert.equal(warningsLabel("interrupted", ["system"]), warningLabel("system", "interrupted"));
  const codes = ["interrupted", "disconnected", "unavailable", "overrun", "write-failed"];
  const both = codes.map((code) => warningsLabel(code, ["microphone", "system"]));
  assert.deepEqual(both, [
    S.notesWarningBothInterrupted(),
    S.notesWarningBothDisconnected(),
    S.notesWarningBothUnavailable(),
    S.notesWarningBothOverrun(),
    S.notesWarningBothWriteFailed(),
  ]);
  assert.equal(new Set(both).size, codes.length);
  // A code from a newer app still names both sources.
  assert.equal(
    warningsLabel("from-a-newer-app", ["microphone", "system"]),
    `${warningLabel("microphone", "from-a-newer-app")}; ${warningLabel("system", "from-a-newer-app")}`,
  );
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
test("a recording offers Pause, a paused one Resume, and no recording neither; a Resume or a Stop under way holds it", () => {
  assert.equal(recorderStatus.paused, true, "the event carries whether the recording is paused");
  assert.deepEqual(pauseAction({ ...recorderStatus, paused: false }), {
    command: "notes_pause",
    label: S.recordPause(),
    held: false,
  });
  assert.deepEqual(pauseAction(recorderStatus), { command: "notes_resume", label: S.recordResume(), held: false });
  assert.equal(pauseAction({ ...recorderStatus, recording: null, paused: false }), null);
  // A Resume opening the devices shows Pause, held; a Stop taken holds Pause or Resume.
  assert.deepEqual(pauseAction({ ...recorderStatus, resuming: true }), {
    command: "notes_pause",
    label: S.recordPause(),
    held: true,
  });
  assert.deepEqual(pauseAction({ ...recorderStatus, saving: true }), {
    command: "notes_resume",
    label: S.recordResume(),
    held: true,
  });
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

// spec: note R23 setup R13 recording R34
test("a note opens on the tab the user chose for it, else Transcript while it records, Summary when ready and My notes otherwise", () => {
  assert.deepEqual(NOTE_TABS, ["summary", "notes", "transcript"]);
  assert.deepEqual(noteTabs("ready"), ["summary", "notes", "transcript"], "a ready note has its summary");
  for (const status of ["recording", "processing", "failed"] as const) {
    assert.deepEqual(noteTabs(status), ["notes", "transcript"], `${status}: no summary yet`);
  }
  assert.deepEqual(noteTabs("draft"), ["notes"], "a draft has My notes alone");
  assert.equal(openTab("recording", undefined), "transcript", "the live lines");
  assert.equal(openTab("ready", undefined), "summary", "what a ready note is opened for");
  for (const status of ["draft", "processing", "failed"] as const) {
    assert.equal(openTab(status, undefined), "notes", status);
  }
  for (const status of ["recording", "processing", "ready", "failed"] as const) {
    for (const chosen of noteTabs(status)) {
      assert.equal(openTab(status, chosen), chosen, `${status}, ${chosen} chosen`);
    }
  }
  assert.equal(openTab("processing", "summary"), "notes", "Summary chosen while ready, the note transcribed again");
  for (const chosen of NOTE_TABS) {
    assert.equal(openTab("draft", chosen), "notes", `a draft, back from a recording that never opened, ${chosen} chosen`);
  }
});

// spec: note R23
test("Left, Right, Home and End move between the tabs and wrap at the ends; other keys do nothing", () => {
  const tabs = ["a", "b", "c"];
  assert.equal(tabAfterKey("ArrowRight", tabs, "a"), "b");
  assert.equal(tabAfterKey("ArrowRight", tabs, "c"), "a", "Right on the last wraps to the first");
  assert.equal(tabAfterKey("ArrowLeft", tabs, "b"), "a");
  assert.equal(tabAfterKey("ArrowLeft", tabs, "a"), "c", "Left on the first wraps to the last");
  assert.equal(tabAfterKey("Home", tabs, "c"), "a");
  assert.equal(tabAfterKey("End", tabs, "a"), "c");
  for (const key of ["ArrowUp", "ArrowDown", "Tab", "Enter", " ", "a"]) {
    assert.equal(tabAfterKey(key, tabs, "b"), null, key);
  }
  assert.equal(tabAfterKey("ArrowRight", NOTE_TABS, "notes"), "transcript");
  assert.equal(tabAfterKey("ArrowLeft", NOTE_TABS, "summary"), "transcript");
  assert.equal(tabAfterKey("ArrowLeft", noteTabs("processing"), "notes"), "transcript", "only the tabs shown");
});

// spec: note R7
test("a row's menu moves with Up and Down, wrapping at the ends, and Home and End", () => {
  const items = ["a", "b", "c"];
  const vertical = ["ArrowUp", "ArrowDown"] as const;
  assert.equal(tabAfterKey("ArrowDown", items, "c", vertical), "a");
  assert.equal(tabAfterKey("ArrowUp", items, "a", vertical), "c");
  assert.equal(tabAfterKey("Home", items, "b", vertical), "a");
  assert.equal(tabAfterKey("End", items, "b", vertical), "c");
  assert.equal(tabAfterKey("ArrowRight", items, "b", vertical), null);
  // The focus on the menu itself, as after a click on its label: Up starts from the last item, Down from the first.
  assert.equal(tabAfterKey("ArrowUp", items, "menu", vertical), "c");
  assert.equal(tabAfterKey("ArrowDown", items, "menu", vertical), "a");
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
  const list = [{ id: "4" }, { id: "3" }, { id: "2" }, { id: "1" }];
  assert.equal(afterTrash(list, ["3"], "3"), "2", "the next one");
  assert.equal(afterTrash(list, ["1"], "1"), "2", "the last: the one before");
  assert.equal(afterTrash([{ id: "1" }], ["1"], "1"), null, "the only one");
  assert.equal(afterTrash(list, ["9"], "9"), null, "not in the list");
  assert.equal(afterTrash(list, ["3"], "1"), null, "the note shown stays");
  assert.equal(afterTrash(list, ["3"], null), null, "none shown");
  assert.equal(afterTrash(list, ["3", "2"], "3"), "1", "the next one not deleted with it");
  assert.equal(afterTrash(list, ["2", "1"], "2"), "3", "else the one before not deleted with it");
  assert.equal(afterTrash(list, ["4", "3", "2", "1"], "2"), null, "all of them");
});

// spec: note R7 R17. Count reads rather than timing the machine.
test("deleting a large selection finds the nearest survivor without rescanning the selection for each row", () => {
  const rows = Array.from({ length: 1000 }, (_, i) => ({ id: String(i) }));
  let reads = 0;
  const ids = new Proxy(rows.slice(1).map((r) => r.id), {
    get(target, key, receiver) {
      if (typeof key === "string" && /^\d+$/.test(key)) reads++;
      return Reflect.get(target, key, receiver);
    },
  });
  assert.equal(afterTrash(rows, ids, "400"), "0");
  assert.ok(reads <= 2 * ids.length, `read ${reads} IDs for ${ids.length} selected rows`);
});

// spec: note R7
test("Shift chooses the rows between two, in the list's order", () => {
  const list = [{ id: "4" }, { id: "3" }, { id: "2" }, { id: "1" }];
  assert.deepEqual(rowsBetween(list, ["3"], "1"), ["3", "2", "1"]);
  assert.deepEqual(rowsBetween(list, ["1"], "3"), ["3", "2", "1"], "upwards too");
  assert.deepEqual(rowsBetween(list, ["2"], "2"), ["2"]);
  assert.deepEqual(rowsBetween(list, ["9"], "2"), ["2"], "from a row not listed: the row alone");
  assert.deepEqual(rowsBetween(list, ["9", undefined, "4"], "2"), ["4", "3", "2"], "from the first of them listed");
  assert.deepEqual(rowsBetween(list, ["2"], "9"), [], "to a row not listed: none");
});

// spec: note R7, R17
test("Delete alone on a row deletes, once however long it is held", () => {
  const press = { key: "Delete", ctrlKey: false, shiftKey: false, altKey: false, metaKey: false, repeat: false };
  assert.equal(deletesRow(press), true);
  assert.equal(deletesRow({ ...press, repeat: true }), false, "a held key's repeats delete no row after it");
  assert.equal(deletesRow({ ...press, ctrlKey: true }), false);
  assert.equal(deletesRow({ ...press, shiftKey: true }), false);
  assert.equal(deletesRow({ ...press, altKey: true }), false);
  assert.equal(deletesRow({ ...press, metaKey: true }), false);
  assert.equal(deletesRow({ ...press, key: "Backspace" }), false);
});

// spec: note R7
test("Ctrl adds a row to the choice or takes it out, starting from the note shown", () => {
  const list = [{ id: "4" }, { id: "3" }, { id: "2" }, { id: "1" }];
  assert.deepEqual(toggleRow(list, [], "2", "4"), ["4", "2"], "the note shown is chosen first");
  assert.deepEqual(toggleRow(list, [], "2", null), ["2"], "none shown");
  assert.deepEqual(toggleRow(list, [], "2", "9"), ["2"], "the note shown is not listed");
  assert.deepEqual(toggleRow(list, [], "4", "4"), [], "the note shown alone, taken out");
  assert.deepEqual(toggleRow(list, [], "3", "4", true), ["3"], "a choice emptied by Ctrl does not take the note shown back");
  assert.deepEqual(toggleRow(list, ["4", "2"], "3", "4"), ["4", "2", "3"]);
  assert.deepEqual(toggleRow(list, ["4", "2"], "4", "4"), ["2"]);
});

// ICU puts a narrow no-break space before AM in some versions and a space in others.
const plain = (text: string) => text.replace(/\s/g, " ");

// spec: note R21
// spec: note R21
test("dates and times take the system's regional format when it is in the UI language, else the UI language's", () => {
  assert.equal(dateLocale("en", "en-GB"), "en-GB");
  assert.equal(dateLocale("ru", "ru-RU"), "ru-RU");
  assert.equal(dateLocale("en", "ru-RU"), "en");
  assert.equal(dateLocale("es", "ES-mx"), "ES-mx");
  assert.equal(dateLocale("en", ""), "en");
});

test("a note's start shows in the UI language, the year only when it is not the current year", () => {
  const thisYear = new Date(2025, 5, 15);
  const nextYear = new Date(2026, 0, 1);
  assert.equal(plain(startText("2025-11-02 09:05", thisYear, "en")), "Nov 2, 9:05 AM");
  assert.equal(plain(startText("2025-11-02 21:05", thisYear, "ru")), "2 нояб., 21:05");
  assert.equal(plain(startText("2025-11-02 09:05", thisYear, "es")), "2 nov, 9:05");
  assert.equal(plain(startText("2025-11-02 09:05", nextYear, "en")), "Nov 2, 2025, 9:05 AM");
  assert.equal(plain(startText("2025-11-02 09:05", nextYear, "ru")), "2 нояб. 2025 г., 9:05");
  assert.equal(plain(startText("2025-11-02 09:05", nextYear, "es")), "2 nov 2025, 9:05");
  // The local start is shown as written, never moved by the page's time zone: the last minute of the year stays there.
  assert.equal(plain(startText("2025-12-31 23:59", thisYear, "en")), "Dec 31, 11:59 PM");
  // A start the shell did not write as YYYY-MM-DD HH:MM, or no real day or time, shows as it is.
  for (const odd of ["0050-11-02 09:05", "2025-13-01 10:00", "2025-02-30 10:00", "2025-11-02 24:00", "2025-11-02T09:05", "", "soon"]) {
    assert.equal(startText(odd, thisYear, "en"), odd);
  }
});

// Note R7, R21: the day headers replayed from shared/fixtures/note-days/days.json.
interface DayCase {
  name: string;
  now: string;
  lang: string;
  notes: [string, string][];
  days?: [string, string[]][];
  keys?: string[];
  uniqueKeys?: boolean;
  zones?: string[];
}
const dayCases = (
  JSON.parse(readFileSync(new URL("../../../../shared/fixtures/note-days/days.json", import.meta.url), "utf8")) as {
    cases: DayCase[];
  }
).cases;
const header = (label: string) =>
  label === "{today}" ? S.notesDayToday() : label === "{yesterday}" ? S.notesDayYesterday() : label;
const localTime = (text: string) => {
  const [day, time] = text.split("T");
  const [y, mo, d] = day.split("-").map(Number);
  const [h, mi, s] = time.split(":").map(Number);
  return new Date(y, mo - 1, d, h, mi, s ?? 0);
};

// spec: note R7 R21
test("the list's notes go under day headers in the list's order, as the shared cases say", () => {
  const before = process.env.TZ;
  try {
    for (const c of dayCases) {
      for (const zone of c.zones ?? [before]) {
        if (zone === undefined) {
          delete process.env.TZ;
        } else {
          process.env.TZ = zone;
        }
        const groups = byDay(
          c.notes.map(([id, startLocal]) => ({ id, startLocal })),
          localTime(c.now),
          c.lang,
        );
        const where = `${c.name}${zone ? ` (${zone})` : ""}`;
        if (c.days !== undefined) {
          assert.deepEqual(
            groups.map((g) => [plain(g.label), g.notes.map((n) => n.id)]),
            c.days.map(([label, ids]) => [header(label), ids]),
            where,
          );
        }
        if (c.keys !== undefined) {
          assert.deepEqual(
            groups.map((g) => g.key),
            c.keys,
            where,
          );
        }
        if (c.uniqueKeys) {
          assert.equal(new Set(groups.map((g) => g.key)).size, groups.length, where);
        }
      }
    }
  } finally {
    if (before === undefined) {
      delete process.env.TZ;
    } else {
      process.env.TZ = before;
    }
  }
});

// spec: note R7, search R3
test("Notes shows its first empty state with no note at all, and says none match only when a search leaves none", () => {
  // No note at all: the mascot, one line and Record, whatever a search left set says.
  assert.equal(emptyNotes(0, 0, false, true), "first");
  assert.equal(emptyNotes(0, 0, true, true), "first");
  // A list not read yet holds no note, and says nothing of it, as a window opened on Notes waits for it.
  assert.equal(emptyNotes(0, 0, false, false), null);
  // Notes, but the search, a filter or the collection leaves none: says so, with Clear filters.
  assert.equal(emptyNotes(3, 0, true, true), "unmatched");
  // The list itself, searched or not.
  assert.equal(emptyNotes(3, 3, false, true), null);
  assert.equal(emptyNotes(3, 1, true, true), null);
  // Before the search has filled `listed`, the page never says none match.
  assert.equal(emptyNotes(3, 0, false, true), null);
});

// spec: note R7
test("a row names the call's first two people and how many more", () => {
  assert.equal(rowPeople([]), "");
  assert.equal(rowPeople(["Ana Ruiz"]), "Ana Ruiz");
  assert.equal(rowPeople(["Ana Ruiz", "Tom Becker"]), S.notesRowPeopleTwo("Ana Ruiz", "Tom Becker"));
  assert.equal(rowPeople(["Ana Ruiz", "Tom Becker", "Боб", "Li"]), S.notesRowPeopleMore("Ana Ruiz", "Tom Becker", "2"));
  assert.equal(S.notesRowPeopleMore("Ana Ruiz", "Tom Becker", "2"), "Ana Ruiz, Tom Becker +2");
});

const listItem = (id: string, status: NoteListItem["status"], waitingFor: string | null = null): NoteListItem => ({
  id,
  title: `Call ${id}`,
  startMs: 1_762_070_400_000,
  endMs: status === "draft" ? null : 1_762_070_400_000 + 63 * 60_000,
  startLocal: "2025-11-02 09:05",
  status,
  waitingFor,
});

// spec: note R21 R22, recording R30
test("a row's line says the start, the length and the status as the list says them, a draft with no length", () => {
  const now = new Date(2025, 5, 15);
  const start = startText("2025-11-02 09:05", now);
  const step = (state: StepView["state"]): StepView => ({ id: "model-parakeet", state, reason: null, needsUser: false, progress: null });
  // A ready note, as most are, says only when and how long.
  assert.equal(rowMeta(listItem("1", "ready"), [], now), S.notesMeta(start, S.notesLengthHours("1", "3")));
  assert.equal(rowMeta(listItem("2", "draft"), [], now), S.notesMetaDraft(start, S.notesStatusDraft()));
  assert.equal(rowMeta(listItem("3", "failed"), [], now), S.notesMetaStatus(start, S.notesLengthHours("1", "3"), S.notesStatusFailed()));
  // A note waiting for its engine says what it waits for, from that engine's step.
  const waits = listItem("4", "processing", "model-parakeet");
  assert.equal(rowMeta(waits, [step("running")], now), S.notesMetaStatus(start, S.notesLengthHours("1", "3"), S.notesWaitingModel()));
  assert.equal(rowMeta(waits, [step("failed")], now), S.notesMetaStatus(start, S.notesLengthHours("1", "3"), S.notesWaitingPending()));
  assert.deepEqual(waiting(waits, [step("skipped")]), { step: "model-parakeet", label: S.notesWaitingPending(), action: "runAgain" });
  assert.equal(waiting(listItem("5", "processing"), [step("failed")]), null, "a note transcribed now waits for nothing");
  assert.equal(waiting(listItem("6", "ready", "model-parakeet"), [step("failed")]), null, "only a processing note waits");
  assert.equal(waiting(undefined, []), null);
});

// spec: note R22
test("Home's Recent notes are the list's first notes, as many as shared/config/notes.json says", () => {
  const count = notesConfig.home.recentNotes;
  assert.ok(Number.isInteger(count) && count > 0);
  const many = Array.from({ length: count + 3 }, (_, i) => listItem(String(100 - i), "ready"));
  assert.deepEqual(
    recent(many).map((n) => n.id),
    many.slice(0, count).map((n) => n.id),
    "the newest first, in the list's order",
  );
  const few = many.slice(0, count - 1);
  assert.deepEqual(recent(few), few, "fewer notes: all of them");
  assert.deepEqual(recent([]), [], "no notes: none, and no section");
});

const report = (id: string, stage: ProgressView["stage"], doneMs = 28_000, totalMs = 60_000): ProgressView => ({
  id,
  stage,
  doneMs,
  totalMs,
});

// spec: note R24, recording R30
test("only the report of a note being transcribed is its progress, never one kept from a run that ended", () => {
  const mic = report("1", "microphone");
  assert.equal(runningProgress(listItem("1", "processing"), mic), mic);
  assert.equal(runningProgress(listItem("1", "ready"), mic), null, "the last report of a run that ended");
  assert.equal(runningProgress(listItem("2", "processing"), mic), null, "another note's report");
  assert.equal(runningProgress(listItem("1", "processing", "model-parakeet"), mic), null, "a note that waits for its engine");
  assert.equal(runningProgress(listItem("1", "processing"), null), null);
  assert.equal(runningProgress(undefined, mic), null);
});

// spec: note R24 recording R45
test("the header's bar counts a source's transcribed time, and a stage with no number is a still, full bar", () => {
  assert.deepEqual(transcribeBar(report("1", "microphone")), {
    text: progressLabel("microphone", 28_000, 60_000),
    value: 28_000,
    max: 60_000,
    still: false,
  });
  assert.equal(transcribeBar(report("1", "system", 130_000, 120_000)).value, 120_000, "a report past its total stays within it");
  for (const stage of ["speakers", "saving", "paused"] as const) {
    assert.deepEqual(
      transcribeBar(report("1", stage)),
      { text: progressLabel(stage, 28_000, 60_000), value: 1, max: 1, still: true },
      stage,
    );
  }
  assert.equal(transcribeBar(report("1", "microphone", 0, 0)).still, true, "a source with no length has nothing to count");
});

// spec: note R22 R24 recording R45
test("a row of a note being transcribed says its stage, never its time, and a wait still says what it waits for", () => {
  const now = new Date(2025, 5, 15);
  const start = startText("2025-11-02 09:05", now);
  const running = listItem("1", "processing");
  const stages = new Map<ProgressView["stage"], string>([
    ["microphone", S.notesStageMicrophoneShort()],
    ["system", S.notesStageSystemShort()],
    ["speakers", S.notesStageSpeakers()],
    ["saving", S.notesStageSaving()],
    ["paused", S.notesStagePaused()],
  ]);
  for (const [stage, label] of stages) {
    assert.equal(rowMeta(running, [], now, report("1", stage)), S.notesMetaStatus(start, S.notesLengthHours("1", "3"), label), stage);
  }
  assert.equal(new Set(stages.values()).size, 5, "each stage has its own words");
  // The line is the same at every chunk of one stage.
  assert.equal(rowMeta(running, [], now, report("1", "system", 1_000)), rowMeta(running, [], now, report("1", "system", 59_000)));
  assert.equal(rowMeta(running, [], now, report("2", "system")), S.notesMetaStatus(start, S.notesLengthHours("1", "3"), S.notesStatusProcessing()));
  assert.equal(rowMeta(listItem("1", "ready"), [], now, report("1", "saving")), S.notesMeta(start, S.notesLengthHours("1", "3")));
  const waits = listItem("1", "processing", "model-parakeet");
  const step: StepView = { id: "model-parakeet", state: "running", reason: null, needsUser: false, progress: null };
  assert.equal(rowMeta(waits, [step], now, report("1", "microphone")), S.notesMetaStatus(start, S.notesLengthHours("1", "3"), S.notesWaitingModel()));
});

// spec: note R24
test("the sidebar's line names the stage of the note transcribed and how many more wait, never a time", () => {
  const notes = [listItem("4", "ready"), listItem("3", "processing"), listItem("2", "processing"), listItem("1", "processing")];
  const running = notes[2];
  assert.equal(activity([listItem("1", "ready"), listItem("2", "recording"), listItem("3", "draft")], null, []), null);
  assert.deepEqual(activity(notes, report("2", "microphone"), []), {
    note: running,
    text: S.notesActivityQueued(S.notesStageMicrophoneShort(), "2"),
  });
  // A chunk later the text is the same; only a new stage or count changes it.
  assert.deepEqual(activity(notes, report("2", "microphone", 59_000), []), activity(notes, report("2", "microphone"), []));
  assert.deepEqual(activity([running], report("2", "speakers"), []), { note: running, text: S.notesStageSpeakers() });
  // Nothing reported yet, or a report kept from a run that ended: the first note being transcribed, by its status.
  assert.deepEqual(activity(notes, report("4", "saving"), []), {
    note: notes[1],
    text: S.notesActivityQueued(S.notesStatusProcessing(), "2"),
  });
  // A note that waits for its engine says what it waits for, never a number.
  const waits = listItem("5", "processing", "model-parakeet");
  const failed: StepView = { id: "model-parakeet", state: "failed", reason: "x", needsUser: false, progress: null };
  assert.deepEqual(activity([waits], null, [failed]), { note: waits, text: S.notesWaitingPending() });
});

// spec: note R25
test("a note that stopped by itself at its call's end says so with its end in local hours and minutes", () => {
  const at = (hour: number, minute: number) => new Date(2026, 10, 26, hour, minute, 30).getTime();
  assert.equal(stoppedLine("call-ended", at(11, 42)), S.notesStoppedCallEnded("11:42"));
  // spec: recording R34
  assert.equal(stoppedLine("quiet", at(11, 42)), S.notesStoppedQuiet("10"), "after a long quiet");
  assert.equal(stoppedLine("call-ended", at(9, 5)), S.notesStoppedCallEnded("09:05"), "two digits each");
  assert.equal(stoppedLine(null, at(11, 42)), null, "a note that did not stop by itself");
  assert.equal(stoppedLine("call-ended", null), null, "no end yet");
  assert.equal(stoppedLine("some-later-reason", at(11, 42)), null, "a reason this version does not know");
});

// spec: recording R46. While a recording runs, the sidebar's foot names it with its time, paused or not, on every page
// but the one showing its note, which has its own controls.
test("the sidebar names a recording shown elsewhere", () => {
  const status = { seq: 1, recording: "7", elapsedMs: 724_000, paused: false, sources: [], progress: null } as StatusView;
  assert.deepEqual(recordingElsewhere(status, "home", null), { id: "7", text: S.trayRecording("12:04") });
  assert.deepEqual(recordingElsewhere(status, "notes", "3"), { id: "7", text: S.trayRecording("12:04") });
  assert.deepEqual(recordingElsewhere({ ...status, paused: true }, "settings", "7"), { id: "7", text: S.trayPaused("12:04") });
  assert.equal(recordingElsewhere(status, "notes", "7"), null, "Notes shows its note");
  assert.equal(recordingElsewhere({ ...status, recording: null }, "home", null), null, "no recording");
});

// spec: recording R36
test("a clip being written holds Record and never Stop", () => {
  const running = { ...recorderStatus, paused: false };
  const idle = { ...running, recording: null };
  assert.equal(recordHeld(running, false, true), false, "Stop works while a clip is written");
  assert.equal(recordHeld(idle, false, true), true, "Record waits for the page's action");
  assert.equal(recordHeld(running, true, false), true, "its own Stop is under way");
  assert.equal(recordHeld({ ...running, saving: true }, false, false), true, "a Stop was taken");
  assert.equal(recordHeld(idle, false, false), false);
});

// spec: recording R34
test("a live line joins the note being recorded by its start, once, and no other note", () => {
  const line = (id: string, startMs: number) => ({ id, speaker: "me", startMs, endMs: startMs + 500, text: id });
  const recording: NoteFile = { ...fixture(), status: "recording", lines: [line("live-1", 0), line("live-3", 5000)] };
  const ids = (note: NoteFile) => note.lines.map((l) => l.id);
  const told = [line("live-3", 5000), line("live-2", 2000), line("live-4", 9000), line("live-5", 5000)];
  const next = withLive(recording, told);
  assert.deepEqual(ids(next), ["live-1", "live-2", "live-3", "live-5", "live-4"]);
  assert.notEqual(next, recording, "a fresh snapshot tells the page to update");
  assert.deepEqual(ids(recording), ["live-1", "live-3"], "the old snapshot stays unchanged");
  assert.equal(withLive(recording, [line("live-1", 0)]), recording, "nothing new");
  const ready = fixture();
  assert.equal(withLive(ready, told), ready);
  assert.equal(events["notes-line"].line.id satisfies NotesLine["line"]["id"], "live-2");
});
