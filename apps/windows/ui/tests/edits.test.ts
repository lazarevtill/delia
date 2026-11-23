// The user's changes on the note page (docs/specs/note.md R18 to R20).
import { test } from "node:test";
import assert from "node:assert/strict";
import {
  automaticName,
  editQueue,
  endOpenEdits,
  lineTextToSave,
  nameToSave,
  openEdit,
  openEdits,
  titleToSave,
} from "../src/lib/edits.ts";
import { withoutFillers } from "../src/lib/fillers.ts";
import { S } from "../src/lib/strings.ts";

// spec: note R19
test("a speaker's own name is Me, Others or Person and its number, and any other id names it", () => {
  assert.equal(automaticName({ id: "me", isMe: true }), S.notesSpeakerMe());
  assert.equal(automaticName({ id: "others", isMe: false }), S.notesSpeakerOthers());
  assert.equal(automaticName({ id: "p3", isMe: false }), S.notesSpeakerPerson("3"));
  assert.equal(automaticName({ id: "p1", isMe: false }), S.notesSpeakerPerson("1"), "a room's first person");
  assert.equal(automaticName({ id: "guest", isMe: false }), "guest");
});

// spec: note R19
test("a speaker's name is saved trimmed, empty for the name Delia gives, and not at all when it stays the same", () => {
  const p2 = { id: "p2", name: "Person 2", isMe: false };
  assert.equal(nameToSave("  Ana Ruiz ", p2), "Ana Ruiz");
  assert.equal(nameToSave("Person 2", p2), null, "unchanged");
  assert.equal(nameToSave("   ", p2), null, "empty is Person 2, the name it has");
  assert.equal(nameToSave("", { ...p2, name: "Ana Ruiz" }), "", "back to Person 2");
});

// spec: note R20, fillers R2
test("a line's words are saved trimmed, and blank or untouched words, also with fillers hidden, keep the old ones", () => {
  const saved = "Um, the budjet is, uh, fine.";
  assert.notEqual(withoutFillers(saved), saved, "the transcript shows it without its fillers");
  // The field opens on the words as saved, so Enter on it untouched saves nothing.
  assert.equal(lineTextToSave(saved, saved), null);
  assert.equal(lineTextToSave(` ${saved}\n`, saved), null);
  assert.equal(lineTextToSave(" \t", saved), null, "blank");
  assert.equal(lineTextToSave(" Um, the budget is, uh, fine. ", saved), "Um, the budget is, uh, fine.");
});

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
