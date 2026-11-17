// A note's highlights (docs/specs/marks.md R2, R3), against shared/fixtures/marks/marks.json.
import { test } from "node:test";
import assert from "node:assert/strict";
import {
  commentDrafts,
  draftKey,
  dropSaved,
  highlights,
  markOf,
  markQueue,
  markSaves,
  type Mark,
} from "../src/lib/marks.ts";
import fixture from "../../../../shared/fixtures/marks/marks.json" with { type: "json" };
import note from "../../../../shared/fixtures/note/valid/ready-call.json" with { type: "json" };

const marks = fixture.export[0].marks as Mark[];

// spec: marks R3
test("the highlights are the lines marked, in the transcript's order, a gone or re-transcribed line left out", () => {
  assert.deepEqual(
    highlights(note.lines, marks).map((h) => [h.line.id, h.mark.comment]),
    [
      ["l1", null],
      ["l4", "Close"],
    ],
  );
});

// spec: marks R2
test("a line's mark is the one with its id and its start", () => {
  assert.equal(markOf(marks, { id: "l4", startMs: 3725000 })?.comment, "Close");
  assert.equal(markOf(marks, { id: "l2", startMs: 81000 }), null, "l2 was marked at another start");
});

// spec: marks R2
test("a note's saves run in turn, each says whether it saved, and the export waits for them all", async () => {
  const saves = markSaves();
  const order: string[] = [];
  let release!: () => void;
  const first = saves.run("1", () => new Promise<void>((resolve) => (release = () => (order.push("first"), resolve()))));
  const second = saves.run("1", async () => {
    order.push("second");
    throw new Error("disk full");
  });
  let ended = false;
  const waiting = saves.ended("1").then(() => (ended = true));
  await Promise.resolve();
  assert.equal(ended, false, "the export waits while a save runs");
  release();
  assert.deepEqual([await first, await second], [true, false]);
  await waiting;
  assert.deepEqual(order, ["first", "second"]);
  assert.equal(await saves.run("2", async () => {}), true, "each note its own");
});

// spec: marks R2
test("the window's one queue keeps every note's saves across pages, and a close waits for them all", async () => {
  let releaseA!: () => void;
  let releaseB!: () => void;
  void markQueue.run("a", () => new Promise<void>((resolve) => (releaseA = resolve)));
  void markQueue.run("b", () => new Promise<void>((resolve) => (releaseB = resolve)));
  let flushed = false;
  const closing = markQueue.flushAll().then(() => (flushed = true));
  await new Promise((resolve) => setTimeout(resolve, 0));
  releaseA();
  await new Promise((resolve) => setTimeout(resolve, 0));
  assert.equal(flushed, false, "the close waits for note b's save");
  releaseB();
  await closing;
  assert.equal(flushed, true);
});

// spec: marks R2
test("a saved comment's draft goes, unless a newer one was typed meanwhile", () => {
  const l1 = { id: "l1", startMs: 1000 };
  commentDrafts.set(draftKey("n", l1), "newer");
  assert.equal(dropSaved("n", l1, "older"), false, "a newer draft stays");
  assert.equal(commentDrafts.get(draftKey("n", l1)), "newer");
  assert.equal(dropSaved("n", l1, "newer"), true);
  assert.equal(commentDrafts.has(draftKey("n", l1)), false);
  assert.equal(dropSaved("n", l1, "newer"), true, "none left is gone too");
});

// spec: marks R2
test("a comment's draft is its line's, by id and start, so a line re-transcribed under the same id starts empty", () => {
  assert.notEqual(draftKey("n", { id: "l1", startMs: 1000 }), draftKey("n", { id: "l1", startMs: 2000 }));
  assert.notEqual(draftKey("n", { id: "l1", startMs: 1000 }), draftKey("m", { id: "l1", startMs: 1000 }));
});

// spec: marks R2
test("a page shown while a save runs hears how it ended, also one opened after the page that asked for it", async () => {
  const saves = markSaves();
  let fail!: (e: unknown) => void;
  const asked = saves.run("1", () => new Promise<void>((_, reject) => (fail = reject)));
  const heard: [string, string | null][] = [];
  const unwatch = saves.watch((id, error) => heard.push([id, error]));
  await new Promise((resolve) => setTimeout(resolve, 0));
  fail("disk full");
  assert.equal(await asked, false);
  assert.equal(await saves.run("1", async () => {}), true);
  assert.deepEqual(heard, [
    ["1", "disk full"],
    ["1", null],
  ]);
  unwatch();
  await saves.run("1", async () => {});
  assert.equal(heard.length, 2, "an unwatched page hears nothing");
});
