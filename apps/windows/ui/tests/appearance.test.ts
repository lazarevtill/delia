// Settings' Language list (docs/specs/setup.md R24).
import { test } from "node:test";
import assert from "node:assert/strict";
import { listSaved, opensList } from "../src/lib/appearance.ts";

const key = (key: string, more: Partial<{ altKey: boolean; ctrlKey: boolean; metaKey: boolean; isComposing: boolean }> = {}) => ({
  key,
  altKey: false,
  ctrlKey: false,
  metaKey: false,
  isComposing: false,
  ...more,
});

// spec: setup R24
test("a key that would pick another language on the closed list opens it instead, so only Enter or a click picks", () => {
  for (const moves of ["ArrowUp", "ArrowDown", "ArrowLeft", "ArrowRight", "Home", "End", "PageUp", "PageDown", "e", "Р", " "]) {
    assert.equal(opensList(key(moves)), true, moves);
    assert.equal(opensList(key(moves, { altKey: true })), false, `Alt+${moves} is Windows' own`);
  }
  assert.equal(opensList(key("E", { ctrlKey: true })), false, "a shortcut");
  assert.equal(opensList(key("1", { ctrlKey: true })), false, "the page's shortcut");
  assert.equal(opensList(key("a", { metaKey: true })), false);
  assert.equal(opensList(key("р", { isComposing: true })), false, "an IME composing");
  for (const stays of ["Tab", "Enter", "Escape", "F4", "Shift", "Unidentified"]) {
    assert.equal(opensList(key(stays)), false, stays);
  }
});

/** Calls the test answers when it wants. */
function calls<A, T>() {
  const asked: { arg: A; resolve: (value: T) => void; reject: (error: unknown) => void }[] = [];
  const call = (arg: A) => new Promise<T>((resolve, reject) => asked.push({ arg, resolve, reject }));
  return { asked, call };
}

const settle = () => new Promise((resolve) => setImmediate(resolve));

// spec: setup R24
test("a list's saves outlive the page a new language makes again, and only the page shown hears them", async () => {
  const read = calls<void, string | null>();
  const save = calls<string | null, void>();
  let failed = 0;
  const list = listSaved(
    () => read.call(),
    (chosen) => save.call(chosen),
    () => (failed += 1),
  );
  const before: string[] = [];
  const after: string[] = [];
  const errors: string[] = [];
  const leave = list.shownOn({ show: (chosen) => before.push(chosen), fail: (e) => errors.push(`before: ${e}`) });
  const first = list.change("dark");
  const second = list.change("");
  await settle();
  save.asked[0].resolve();
  await settle();
  // The page is made again while Windows' own still saves.
  leave();
  list.shownOn({ show: (chosen) => after.push(chosen), fail: (e) => errors.push(`after: ${e}`) });
  const reading = list.refresh();
  assert.deepEqual(
    save.asked.map((s) => s.arg),
    ["dark", null],
    "Windows' own is saved as none",
  );
  save.asked[1].reject("The setting could not be saved.");
  await settle();
  read.asked[0].resolve(null);
  await Promise.all([first, second, reading]);
  assert.deepEqual(before, ["dark", ""], "the page before saw only its own picks");
  assert.deepEqual(after, [""], "the page shown reads what is saved");
  assert.deepEqual(errors, ["after: The setting could not be saved."]);
  assert.equal(failed, 1);
  // A page's late let-go, after another took its place, leaves that one shown.
  const latest: string[] = [];
  list.shownOn({ show: (chosen) => latest.push(chosen), fail: () => {} });
  leave();
  const again = list.refresh();
  read.asked[1].resolve("dark");
  await again;
  assert.deepEqual(latest, ["dark"]);
  assert.deepEqual(after, [""], "a page another took the place of hears nothing");
});
