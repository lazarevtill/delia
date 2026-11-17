// The people of a call as the note page edits them (docs/specs/people.md R3).
import { test } from "node:test";
import assert from "node:assert/strict";
import { LIMITS, addPerson, peopleSaves, removePerson } from "../src/lib/people.ts";
import config from "../../../../shared/config/people.json" with { type: "json" };

test("the limits come from shared/config/people.json", () => {
  assert.deepEqual(LIMITS, config);
});

// spec: people R3
test("a name is added trimmed, once ignoring case, and a blank one adds nothing", () => {
  assert.deepEqual(addPerson([], "  Ana Ruiz "), { people: ["Ana Ruiz"], error: null });
  assert.deepEqual(addPerson(["Ana Ruiz"], "ANA RUIZ"), { people: ["Ana Ruiz"], error: null });
  assert.deepEqual(addPerson(["Ana Ruiz"], " \t"), { people: ["Ana Ruiz"], error: null });
  assert.deepEqual(addPerson(["Ana Ruiz"], "Боб"), { people: ["Ana Ruiz", "Боб"], error: null });
});

// spec: people R3
test("a name past the limits is refused and the list stays", () => {
  const long = "N".repeat(config.maxNameChars + 1);
  assert.deepEqual(addPerson([], long), { people: [], error: "tooLong" });
  assert.deepEqual(addPerson([], "😀".repeat(config.maxNameChars)).error, null, "characters, not UTF-16 units");
  const full = Array.from({ length: config.maxAttendees }, (_, i) => `P${i}`);
  assert.deepEqual(addPerson(full, "One more"), { people: full, error: "tooMany" });
});

// spec: people R3
test("Remove takes out that person only", () => {
  assert.deepEqual(removePerson(["A", "B", "C"], 1), ["A", "C"]);
  assert.deepEqual(removePerson(["A"], 5), ["A"]);
});

/** Saves the test answers when it wants. */
function saves() {
  const asked: { id: string; list: string[]; resolve: () => void; reject: (e: string) => void }[] = [];
  const save = (id: string, list: string[]) =>
    new Promise<void>((resolve, reject) => asked.push({ id, list, resolve, reject }));
  return { asked, save };
}
const settle = () => new Promise((resolve) => setImmediate(resolve));

// spec: people R3
test("changes are saved one after another, across notes, in the order made", async () => {
  const { asked, save } = saves();
  const people = peopleSaves(save);
  void people.change("a", ["Ana"]);
  void people.change("b", ["Bob"]);
  void people.change("a", ["Ana", "Cleo"]);
  await settle();
  assert.deepEqual(asked.map((s) => [s.id, s.list]), [["a", ["Ana"]]], "one at a time");
  asked[0].resolve();
  await settle();
  asked[1].resolve();
  await settle();
  assert.deepEqual(asked.map((s) => [s.id, s.list]), [["a", ["Ana"]], ["b", ["Bob"]], ["a", ["Ana", "Cleo"]]]);
});

// spec: people R3
test("a note's newest list not saved yet outlives the page, until its save ends", async () => {
  const { asked, save } = saves();
  const people = peopleSaves(save);
  const first = people.change("a", ["Ana"]);
  const second = people.change("a", ["Ana", "Bob"]);
  assert.deepEqual(people.pending("a"), ["Ana", "Bob"], "a page opening now shows the newest list");
  assert.equal(people.pending("b"), undefined);
  await settle();
  asked[0].resolve();
  await first;
  assert.deepEqual(people.pending("a"), ["Ana", "Bob"], "still newer than what is saved");
  await settle();
  asked[1].reject("disk full");
  await assert.rejects(second, (e) => e === "disk full", "the failed save says why");
  assert.equal(people.pending("a"), undefined, "a save that ended, also one that failed, is pending no more");
});

// spec: people R3
test("a window close waits for every change queued", async () => {
  const { asked, save } = saves();
  const people = peopleSaves(save);
  void people.change("a", ["Ana"]);
  void people.change("a", ["Bob"]);
  let flushed = false;
  void people.flushAll().then(() => (flushed = true));
  await settle();
  asked[0].resolve();
  await settle();
  assert.equal(flushed, false, "the second is still to save");
  asked[1].resolve();
  await settle();
  assert.equal(flushed, true);
});

// spec: people R3
test("the page watching a note hears how each of its saves ended, also one an earlier page queued", async () => {
  const { asked, save } = saves();
  const people = peopleSaves(save);
  void people.change("a", ["Ana"]).catch(() => {});
  void people.change("a", ["Ana", "Bob"]).catch(() => {});
  void people.change("b", ["Cleo"]).catch(() => {});
  const heard: (string | null)[] = [];
  const unwatch = people.watch("a", (error) => heard.push(error));
  await settle();
  asked[0].resolve();
  await settle();
  asked[1].reject("disk full");
  await settle();
  asked[2].resolve();
  await settle();
  assert.deepEqual(heard, [null, "disk full"], "only note a's saves, in order");
  unwatch();
  void people.change("a", ["Dan"]).catch(() => {});
  await settle();
  asked[3].resolve();
  await settle();
  assert.deepEqual(heard, [null, "disk full"], "nothing after the page left");
});

// spec: people R3
test("saved(id) waits for the note's changes queued and says whether the last of them was saved", async () => {
  const { asked, save } = saves();
  const people = peopleSaves(save);
  assert.equal(await people.saved("a"), true, "nothing queued");
  void people.change("a", ["Ana"]).catch(() => {});
  let done: boolean | null = null;
  void people.saved("a").then((ok) => (done = ok));
  await settle();
  assert.equal(done, null, "it waits");
  asked[0].reject("disk full");
  await settle();
  assert.equal(done, false, "the last change of the note failed");
  void people.change("a", ["Bob"]).catch(() => {});
  await settle();
  asked[1].resolve();
  assert.equal(await people.saved("a"), true, "a later change saved");
});
