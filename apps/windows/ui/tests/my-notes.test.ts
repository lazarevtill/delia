// The My notes autosave of the note page (docs/specs/note.md).
import { mock, test } from "node:test";
import assert from "node:assert/strict";
import { SAVE_AFTER_MS, drafts } from "../src/lib/my-notes.ts";
import config from "../../../../shared/config/notes.json" with { type: "json" };

const DELAY = 1000;

/** A save that records each call and answers when the test says so. */
function saves() {
  const calls: { id: string; text: string; answer: (error?: string) => void }[] = [];
  const save = (id: string, text: string) =>
    new Promise<void>((resolve, reject) => {
      calls.push({ id, text, answer: (error) => (error === undefined ? resolve() : reject(error)) });
    });
  return { calls, save };
}

/** Lets the queued saves run. */
const settle = () => new Promise((resolve) => setImmediate(resolve));

test("the save delay comes from shared/config/notes.json", () => {
  assert.equal(SAVE_AFTER_MS, config.myNotesSaveMs);
  assert.ok(SAVE_AFTER_MS > 0);
});

// spec: note R12
test("a change is saved once, the delay after the first change, with the latest text", async (t) => {
  t.mock.timers.enable({ apis: ["setTimeout"] });
  const { calls, save } = saves();
  const notes = drafts(save, DELAY);
  notes.edit("a", "H");
  t.mock.timers.tick(DELAY - 1);
  notes.edit("a", "Hi");
  await settle();
  assert.equal(calls.length, 0, "not before the delay");
  t.mock.timers.tick(1);
  notes.edit("a", "Hi 😀");
  await settle();
  assert.deepEqual(calls.map((c) => c.text), ["Hi 😀"], "typing does not push the save back");
  calls[0].answer();
  await settle();
  t.mock.timers.tick(DELAY * 5);
  await settle();
  assert.equal(calls.length, 1, "nothing left to save");
  assert.equal(notes.text("a", "Hi 😀"), "Hi 😀");
});

// spec: note R12
test("typing then quickly switching notes saves each text to its own note", async (t) => {
  t.mock.timers.enable({ apis: ["setTimeout"] });
  const { calls, save } = saves();
  const notes = drafts(save, DELAY);
  notes.edit("a", "for A");
  void notes.flush("a"); // A's editor closes
  void notes.flush("b"); // B's editor opens, with nothing to save
  notes.edit("b", "for B");
  await settle();
  assert.deepEqual(calls.map((c) => [c.id, c.text]), [["a", "for A"]], "at once, without the delay");
  calls[0].answer();
  t.mock.timers.tick(DELAY);
  await settle();
  assert.deepEqual(calls.map((c) => [c.id, c.text]), [
    ["a", "for A"],
    ["b", "for B"],
  ]);
  calls[1].answer();
  t.mock.timers.tick(DELAY * 5);
  await settle();
  assert.equal(calls.length, 2, "A's timer saved nothing more");
});

// spec: note R12
test("one save at a time, in the order of the changes", async (t) => {
  t.mock.timers.enable({ apis: ["setTimeout"] });
  const { calls, save } = saves();
  const notes = drafts(save, DELAY);
  notes.edit("a", "one");
  void notes.flush("a");
  await settle();
  notes.edit("a", "one two");
  void notes.flush("a");
  await settle();
  assert.deepEqual(calls.map((c) => c.text), ["one"], "the second waits for the first");
  calls[0].answer();
  await settle();
  assert.deepEqual(calls.map((c) => c.text), ["one", "one two"]);
  calls[1].answer();
  await settle();
  assert.equal(notes.text("a", "one two"), "one two");
});

// spec: note R12
test("a failed save says why, keeps the text and is tried again", async (t) => {
  t.mock.timers.enable({ apis: ["setTimeout"] });
  const { calls, save } = saves();
  const notes = drafts(save, DELAY);
  const heard: (string | null)[] = [];
  const hear = (error: string | null) => void heard.push(error);
  const unwatch = notes.watch("a", hear);
  notes.edit("a", "Мои заметки");
  t.mock.timers.tick(DELAY);
  await settle();
  calls[0].answer("The note could not be saved. Access is denied.");
  await settle();
  assert.deepEqual(heard, ["The note could not be saved. Access is denied."]);
  t.mock.timers.tick(DELAY * 5);
  await settle();
  assert.equal(calls.length, 1, "no retry on a timer");

  // The editor closes and opens again: the text is still there, and its save is tried again.
  unwatch();
  void notes.flush("a");
  await settle();
  calls[1].answer("still failing");
  await settle();
  assert.deepEqual(heard, ["The note could not be saved. Access is denied."], "a closed editor hears nothing");
  assert.equal(notes.text("a", "saved before"), "Мои заметки");
  notes.watch("a", hear);
  void notes.flush("a");
  await settle();
  calls[2].answer();
  await settle();
  assert.deepEqual(calls.map((c) => c.text), ["Мои заметки", "Мои заметки", "Мои заметки"]);
  assert.equal(heard.at(-1), null, "saved");
  // spec: note R12, R27. No draft is left; the text the save wrote is the note's, also before the page reads it again.
  assert.equal(notes.text("a", "saved before"), "Мои заметки", "the text written, before the note is read again");
  assert.equal(notes.text("b", "from the note"), "from the note", "a note never written here");
});

// spec: note R12
test("empty, emoji and very long notes go to the save as typed", async (t) => {
  t.mock.timers.enable({ apis: ["setTimeout"] });
  const { calls, save } = saves();
  const notes = drafts(save, DELAY);
  const long = "Долгая заметка 😀 and some ASCII text.\n".repeat(100_000);
  for (const text of ["", "👩‍💻 Привет\r\n\t", long]) {
    notes.edit("a", text);
    void notes.flush("a");
    await settle();
    calls.at(-1)!.answer();
    await settle();
  }
  assert.deepEqual(calls.map((c) => c.text), ["", "👩‍💻 Привет\r\n\t", long]);
});

// spec: note R12
test("a window close saves every note's text at once, one after another, and never fails", async (t) => {
  t.mock.timers.enable({ apis: ["setTimeout"] });
  const { calls, save } = saves();
  const notes = drafts(save, DELAY);
  notes.edit("a", "A, typed just before the close");
  notes.edit("b", "B 😀");
  let closed = false;
  const closing = notes.flushAll().then(() => (closed = true));
  await settle();
  assert.deepEqual(calls.map((c) => [c.id, c.text]), [["a", "A, typed just before the close"]], "without the delay");
  calls[0].answer("The note could not be saved. The disk is full.");
  await settle();
  assert.deepEqual(calls.map((c) => [c.id, c.text]), [
    ["a", "A, typed just before the close"],
    ["b", "B 😀"],
  ]);
  assert.equal(closed, false, "the close waits for the last save");
  calls[1].answer();
  await closing;
  t.mock.timers.tick(DELAY * 5);
  await settle();
  assert.equal(calls.length, 2, "no timer is left to save again");
});

// spec: note R12
test("a window close during a save waits for it, then saves the newer text", async (t) => {
  t.mock.timers.enable({ apis: ["setTimeout"] });
  const { calls, save } = saves();
  const notes = drafts(save, DELAY);
  notes.edit("a", "one");
  void notes.flush("a");
  await settle();
  notes.edit("a", "one two");
  const closing = notes.flushAll();
  await settle();
  assert.deepEqual(calls.map((c) => c.text), ["one"]);
  calls[0].answer();
  await settle();
  assert.deepEqual(calls.map((c) => c.text), ["one", "one two"]);
  calls[1].answer();
  await closing;
});

test("a window close with nothing typed saves nothing", async () => {
  const save = mock.fn(async () => {});
  await drafts(save, DELAY).flushAll();
  assert.equal(save.mock.callCount(), 0);
});

test("flush with nothing typed saves nothing", async () => {
  const save = mock.fn(async () => {});
  const notes = drafts(save, DELAY);
  await notes.flush("a");
  assert.equal(save.mock.callCount(), 0);
  assert.equal(notes.text("a", "kept"), "kept");
});

// spec: note R4 R12
test("an export waits for its note's save, after any save before it, and hears when it failed", async () => {
  const { calls, save } = saves();
  const notes = drafts(save, DELAY);
  notes.edit("b", "another note");
  void notes.flush("b");
  notes.edit("a", "typed just before Export");
  let saved: boolean | undefined;
  const waiting = notes.saved("a").then((ok) => (saved = ok));
  await settle();
  assert.equal(saved, undefined, "the other note's save runs first");
  calls[0].answer();
  await settle();
  assert.equal(calls[1].text, "typed just before Export");
  assert.equal(saved, undefined, "then its own save");
  calls[1].answer();
  await waiting;
  assert.equal(saved, true);

  notes.edit("a", "again");
  const failing = notes.saved("a");
  await settle();
  calls[2].answer("The note could not be saved.");
  assert.equal(await failing, false, "the text is still not saved");
  assert.equal(await drafts(save, DELAY).saved("c"), true, "nothing typed: nothing to wait for");
});
