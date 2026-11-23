// The user's changes on the note page (docs/specs/note.md R18 to R20).
import { test } from "node:test";
import assert from "node:assert/strict";
import {
  askRetranscribe,
  automaticName,
  editQueue,
  editsSaved,
  endOpenEdits,
  lineTextToSave,
  nameToSave,
  noteShown,
  openEdit,
  openEdits,
  saveEdit,
  startsFrom,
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

/** Re-transcribe's steps, logged in order, with the note as saved holding `edited` and the question answered `yes`. */
function steps(edited: boolean, yes: boolean, refuse = false) {
  const log: string[] = [];
  let closed: string | null = null;
  const deps = {
    close: () => {
      if (closed === "n1") {
        return false;
      }
      closed = "n1";
      log.push("close");
      return true;
    },
    reopen: () => {
      closed = null;
      log.push("reopen");
    },
    read: async () => (log.push("read"), { edited }),
    ask: async () => (log.push("ask"), yes),
    start: async () => {
      log.push("start");
      if (refuse) {
        throw new Error("refused");
      }
    },
  };
  return { log, deps, closed: () => closed };
}

/** A line's words still typed in note n1, saved once its turn comes. */
function typedLine(log: string[]) {
  openEdit("line/n1/l2/600", () => "The budget is fine.", (text) =>
    void editQueue.run("n1", async () => {
      await Promise.resolve();
      log.push(`save: ${text}`);
    }),
  );
}

// spec: note R20, recording R32
test("Re-transcribe saves a correction still open and the changes asked for, then reads the note and runs it", async () => {
  const { log, deps, closed } = steps(false, false);
  typedLine(log);
  await askRetranscribe("n1", deps);
  assert.deepEqual(log, ["close", "save: The budget is fine.", "read", "start", "reopen"], "no question when not edited");
  assert.equal(closed(), null, "open again once the run is asked for; the shell refuses changes while it waits");
});

// spec: note R20
test("Re-transcribe of an edited note asks first: Re-transcribe runs it, Cancel keeps the changes and reopens it", async () => {
  const yes = steps(true, true);
  await askRetranscribe("n1", yes.deps);
  assert.deepEqual(yes.log, ["close", "read", "ask", "start", "reopen"]);

  const no = steps(true, false);
  typedLine(no.log);
  await askRetranscribe("n1", no.deps);
  assert.deepEqual(no.log, ["close", "save: The budget is fine.", "read", "ask", "reopen"], "the correction is saved");
  assert.equal(no.closed(), null);
});

// spec: note R20, recording R32
test("one Re-transcribe of a note decides at a time, and one refused reopens the transcript and says why", async () => {
  const { log, deps } = steps(true, true);
  let answer!: (yes: boolean) => void;
  deps.ask = () => (log.push("ask"), new Promise((resolve) => (answer = resolve)));
  const first = askRetranscribe("n1", deps);
  await new Promise((resolve) => setTimeout(resolve, 0));
  await askRetranscribe("n1", deps); // a second click while the question waits
  answer(false);
  await first;
  assert.deepEqual(log, ["close", "read", "ask", "reopen"]);

  const refused = steps(false, false, true);
  await assert.rejects(askRetranscribe("n1", refused.deps), /refused/);
  assert.deepEqual(refused.log, ["close", "read", "start", "reopen"]);
});

// spec: note R18 R19 R20
test("a field opened again while its change still saves starts from that change, and from the note once it is back", async () => {
  let release!: () => void;
  const held = new Promise<void>((resolve) => (release = resolve));
  const saving = saveEdit("n2", "line/n2/l2/600", "The budget is fine.", () => held);
  assert.equal(startsFrom("line/n2/l2/600", "The budjet is fine."), "The budget is fine.", "the change asked for");
  release();
  assert.equal(await saving, true);
  assert.equal(startsFrom("line/n2/l2/600", "The budjet is fine."), "The budget is fine.", "saved, not shown yet");
  noteShown("n1");
  assert.equal(startsFrom("line/n2/l2/600", "The budjet is fine."), "The budget is fine.", "another note shown");
  noteShown("n2");
  assert.equal(startsFrom("line/n2/l2/600", "Words of a new transcript"), "Words of a new transcript", "shown again");

  const failed = saveEdit("n2", "speaker/n2/p2", "Ana", () => Promise.reject(new Error("disk full")));
  assert.equal(await failed, false);
  assert.equal(startsFrom("speaker/n2/p2", "Person 2"), "Person 2", "a failed change is no start");
});

// spec: note R4 R18 R19 R20
test("what reads or sends a note waits for its changes still saving and hears whether the newest of them saved", async () => {
  assert.equal(await editsSaved("n3"), true, "nothing asked");
  let fail!: (e: Error) => void;
  const held = new Promise<void>((_, reject) => (fail = reject));
  void saveEdit("n3", "title/n3", "Budget", () => held);
  // A name still typed is ended as Enter would and goes after it.
  openEdit("speaker/n3/p2", () => "Ana", (name) => void saveEdit("n3", "speaker/n3/p2", name, async () => {}));
  const waited = editsSaved("n3");
  fail(new Error("disk full"));
  assert.equal(await waited, true, "the title failed, the newest change, the name, saved");

  void saveEdit("n3", "speaker/n3/p2", "Bob", () => Promise.reject(new Error("disk full")));
  assert.equal(await editsSaved("n3"), false);
  assert.equal(await editsSaved("n3"), true, "a failure said once does not hold back what comes after");
});

// spec: note R20
test("Re-transcribe runs nothing when the changes asked for could not be saved, and says so", async () => {
  const { log, deps } = steps(false, true);
  void saveEdit("n1", "line/n1/l2/600", "x", () => Promise.reject(new Error("disk full")));
  await assert.rejects(askRetranscribe("n1", deps), (e: unknown) => e === S.noteChangeFailed());
  assert.deepEqual(log, ["close", "reopen"]);
});
