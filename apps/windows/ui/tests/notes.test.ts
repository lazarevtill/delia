// The pure helpers of the Notes page (docs/specs/recording.md, docs/specs/note.md).
import { test } from "node:test";
import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import { fileURLToPath } from "node:url";
import { clock, minutes, noteWarnings, percent, speakerName } from "../src/lib/notes.ts";
import type { NoteFile } from "../src/lib/note-file.ts";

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

test("percent is floored, 0 without a total, at most 100", () => {
  assert.equal(percent(5000, 0), 0);
  assert.equal(percent(30000, 0), 0);
  assert.equal(percent(1, 3), 33);
  assert.equal(percent(150, 100), 100);
});

test("noteWarnings lists a note's warnings in source order", () => {
  assert.deepEqual(noteWarnings(fixture()), [{ kind: "system", code: "interrupted" }]);
});

test("speakerName shows an unknown speaker by its id", () => {
  const note = fixture();
  assert.equal(speakerName(note, "me"), "Me");
  assert.equal(speakerName(note, "p9"), "p9");
});
