// The user's changes on the note page (docs/specs/note.md R18 to R20).
import { test } from "node:test";
import assert from "node:assert/strict";
import { editQueue, endOpenEdits, openEdit, openEdits, titleToSave } from "../src/lib/edits.ts";

// spec: note R18
test("a title is saved without its outer whitespace, and a blank or unchanged one goes back", () => {
  assert.equal(titleToSave("  Budget review \n", "Call · 11-06 09:00"), "Budget review");
  assert.equal(titleToSave(" \t ", "Call · 11-06 09:00"), null, "blank");
  assert.equal(titleToSave(" Call · 11-06 09:00 ", "Call · 11-06 09:00"), null, "unchanged");
  assert.equal(titleToSave("Встреча 😀", "Call"), "Встреча 😀");
});

// spec: note R18 R20
test("an edit ended by Enter is saved once, also when the blur follows, and one Esc cancelled is not", () => {
  const saved: string[] = [];
  let typed = "first";
  const enter = openEdit("title", () => typed, (text) => saved.push(text));
  assert.equal(openEdits.size, 1, "open while typed");
  enter.end(); // Enter
  typed = "changed after";
  enter.end(); // the blur that follows
  assert.deepEqual(saved, ["first"]);
  assert.equal(openEdits.size, 0);

  const esc = openEdit("title", () => "dropped", (text) => saved.push(text));
  esc.cancel(); // Esc
  esc.end(); // the blur that follows
  assert.deepEqual(saved, ["first"], "nothing saved after Esc");
  assert.equal(openEdits.size, 0);
});

// spec: note R12 R18
test("a close ends every edit still typed, as Enter would, before it waits for the saves, each to its own note", async () => {
  const order: string[] = [];
  let release!: () => void;
  const held = new Promise<void>((resolve) => (release = resolve));
  // The title of note a, still typed when the page went on to note b, and a line of b still typed at the close.
  for (const [note, text] of [
    ["a", "Title of a"],
    ["b", "Line of b"],
  ]) {
    openEdit(`${note}/edit`, () => text, (typed) =>
      void editQueue.run(note, async () => {
        await held;
        order.push(`${note}: ${typed}`);
      }),
    );
  }
  endOpenEdits();
  assert.equal(openEdits.size, 0);
  const flushed = editQueue.flushAll().then(() => order.push("closed"));
  release();
  await flushed;
  assert.deepEqual(order, ["a: Title of a", "b: Line of b", "closed"]);
});
