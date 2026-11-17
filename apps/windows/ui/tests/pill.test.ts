// The Settings switch of the pill (docs/specs/recording.md R40).
import { test } from "node:test";
import assert from "node:assert/strict";
import { pillSwitch } from "../src/lib/pill.ts";

/** Calls the test answers when it wants, in any order. */
function calls<A, T>() {
  const asked: { arg: A; resolve: (value: T) => void; reject: (error: unknown) => void }[] = [];
  const call = (arg: A) => new Promise<T>((resolve, reject) => asked.push({ arg, resolve, reject }));
  return { asked, call };
}

const settle = () => new Promise((resolve) => setImmediate(resolve));

function harness() {
  const reads = calls<void, boolean>();
  const saves = calls<boolean, void>();
  const shown: boolean[] = [];
  const errors: string[] = [];
  const pill = pillSwitch(
    () => reads.call(),
    (on) => saves.call(on),
    (on) => shown.push(on),
    (error) => errors.push(error),
  );
  return { reads: reads.asked, saves: saves.asked, shown, errors, pill };
}

// spec: recording R40
test("two quick changes are saved in the order clicked, and the switch ends on what is saved", async () => {
  const { reads, saves, shown, pill } = harness();
  const first = pill.change(false);
  const second = pill.change(true);
  await settle();
  assert.deepEqual(
    saves.map((save) => save.arg),
    [false],
    "the second waits for the first",
  );
  saves[0].resolve();
  await settle();
  assert.deepEqual(
    saves.map((save) => save.arg),
    [false, true],
  );
  assert.equal(reads.length, 0, "no read after a change a newer one follows");
  saves[1].resolve();
  await settle();
  assert.equal(reads.length, 1);
  reads[0].resolve(true);
  await Promise.all([first, second]);
  assert.deepEqual(shown, [false, true, true]);
});

// spec: recording R40
test("an older change's failure neither says so nor reads back over a newer choice", async () => {
  const { reads, saves, shown, errors, pill } = harness();
  const first = pill.change(false);
  const second = pill.change(true);
  await settle();
  saves[0].reject("The setting could not be saved.");
  await settle();
  assert.deepEqual(errors, []);
  assert.equal(shown.at(-1), true, "the newer choice still shows");
  saves[1].resolve();
  await settle();
  reads[0].resolve(true);
  await Promise.all([first, second]);
  assert.deepEqual(shown, [false, true, true]);
});

// spec: recording R40
test("a read that lands after a change never replaces it", async () => {
  const { reads, saves, shown, pill } = harness();
  const reading = pill.refresh();
  const changing = pill.change(false);
  reads[0].resolve(true);
  await reading;
  assert.deepEqual(shown, [false], "the page's first read lands late");
  await settle();
  saves[0].resolve();
  await settle();
  reads[1].resolve(false);
  await changing;
  assert.deepEqual(shown, [false, false]);
});

// spec: recording R40
test("the newest change that fails says why, and the switch shows what is saved", async () => {
  const { reads, saves, shown, errors, pill } = harness();
  const changing = pill.change(false);
  await settle();
  saves[0].reject("The setting could not be saved.");
  await settle();
  reads[0].resolve(true);
  await changing;
  assert.deepEqual(errors, ["The setting could not be saved."]);
  assert.deepEqual(shown, [false, true]);
});

// spec: recording R40
test("a read that fails says why", async () => {
  const { reads, errors, pill } = harness();
  const reading = pill.refresh();
  reads[0].reject("The settings could not be read.");
  await reading;
  assert.deepEqual(errors, ["The settings could not be read."]);
});

// spec: people R3
test("a list is saved the same way: changes in order, and only the newest is followed by what is saved", async () => {
  const reads = calls<void, string[]>();
  const saves = calls<string[], void>();
  const shown: string[][] = [];
  const people = pillSwitch<string[]>(
    () => reads.call(),
    (list) => saves.call(list),
    (list) => shown.push(list),
    () => {},
  );
  const first = people.change(["Ana"]);
  const second = people.change(["Ana", "Bob"]);
  const third = people.change(["Bob"]);
  await settle();
  saves.asked[0].resolve();
  await settle();
  saves.asked[1].resolve();
  await settle();
  saves.asked[2].resolve();
  await settle();
  assert.deepEqual(saves.asked.map((save) => save.arg), [["Ana"], ["Ana", "Bob"], ["Bob"]], "saved in the order made");
  assert.equal(reads.asked.length, 1, "only the newest change reads back what is saved");
  reads.asked[0].resolve(["Bob"]);
  await Promise.all([first, second, third]);
  assert.deepEqual(shown.at(-1), ["Bob"]);
  assert.ok(!shown.slice(3).some((list) => list.length === 0), "no older answer empties the list");
});
