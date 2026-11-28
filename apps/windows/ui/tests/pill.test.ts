// The Settings switch of the pill (docs/specs/recording.md R40).
import { test } from "node:test";
import assert from "node:assert/strict";
import { pillSwitch } from "../src/lib/pill.ts";
import { fromShell, toShell } from "../src/lib/appearance.ts";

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
// spec: mcp R1
test("settled waits for every change asked for so far, saved or refused", async () => {
  const { saves, pill } = harness();
  void pill.change(false);
  void pill.change(true);
  let done = false;
  void pill.settled().then(() => (done = true));
  await settle();
  assert.equal(done, false, "two saves still to come");
  saves[0].reject("disk full");
  await settle();
  assert.equal(done, false, "the second still saving");
  saves[1].resolve();
  await settle();
  assert.equal(done, true);
});

test("a read that fails says why", async () => {
  const { reads, errors, pill } = harness();
  const reading = pill.refresh();
  reads[0].reject("The settings could not be read.");
  await reading;
  assert.deepEqual(errors, ["The settings could not be read."]);
});

// spec: setup R24
test("a Settings list saves its choices in the order picked, Windows' own among them, and ends on what is saved", async () => {
  const read = calls<void, string | null>();
  const save = calls<string | null, void>();
  const [reads, saves] = [read.asked, save.asked];
  const shown: string[] = [];
  // As Settings' lists: "" is Windows' own, which the shell saves and reads as none.
  const list = pillSwitch<string>(
    () => read.call().then(fromShell),
    (chosen) => save.call(toShell(chosen)),
    (chosen) => shown.push(chosen),
    () => {},
  );
  const first = list.change("ru");
  const second = list.change("");
  await settle();
  saves[0].resolve();
  await settle();
  assert.deepEqual(
    saves.map((save) => save.arg),
    ["ru", null],
  );
  saves[1].resolve();
  await settle();
  reads[0].resolve(null);
  await Promise.all([first, second]);
  assert.deepEqual(shown, ["ru", "", ""]);
});

// spec: setup R24
// spec: recording R40
test("a read that starts while a pick is saving, as the page made again in the language before does, reads after it", async () => {
  const read = calls<void, string | null>();
  const save = calls<string | null, void>();
  const [reads, saves] = [read.asked, save.asked];
  const shown: string[] = [];
  const list = pillSwitch<string>(
    () => read.call().then(fromShell),
    (chosen) => save.call(toShell(chosen)),
    (chosen) => shown.push(chosen),
    () => {},
  );
  const first = list.change("ru");
  const second = list.change("");
  await settle();
  // Русский is saved, so the page is made again in it and reads the list, while Windows' own still saves.
  saves[0].resolve();
  await settle();
  const reading = list.refresh();
  await settle();
  assert.equal(reads.length, 0, "no read while a pick is saving");
  saves[1].resolve();
  await settle();
  assert.equal(reads.length, 1);
  reads[0].resolve(null);
  await Promise.all([first, second, reading]);
  assert.deepEqual(shown, ["ru", "", ""], "the list ends on what is saved");
});

// spec: setup R24
// spec: recording R40
test("a pick that fails while the page made again reads the list says why, and the list shows what is saved", async () => {
  const read = calls<void, string | null>();
  const save = calls<string | null, void>();
  const [reads, saves] = [read.asked, save.asked];
  const shown: string[] = [];
  const errors: string[] = [];
  const list = pillSwitch<string>(
    () => read.call().then(fromShell),
    (chosen) => save.call(toShell(chosen)),
    (chosen) => shown.push(chosen),
    (error) => errors.push(error),
  );
  const first = list.change("ru");
  const second = list.change("es");
  await settle();
  saves[0].resolve();
  await settle();
  const reading = list.refresh();
  await settle();
  saves[1].reject("The setting could not be saved.");
  await settle();
  assert.deepEqual(errors, ["The setting could not be saved."]);
  reads[0].resolve("ru");
  await Promise.all([first, second, reading]);
  assert.deepEqual(shown, ["ru", "es", "ru"]);
});
