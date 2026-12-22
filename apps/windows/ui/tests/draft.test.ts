// A Settings form's draft (docs/specs/summary.md R19, vocabulary.md R1).
import { test } from "node:test";
import assert from "node:assert/strict";
import { keptForm } from "../src/lib/draft.ts";

type Form = { id: string | null; name: string };

// spec: summary R19; vocabulary R1
test("a save that ends after its page was left drops the draft it wrote and never a newer one", () => {
  const form = keptForm<Form>();
  const first = { id: null, name: "Sales" };
  form.keep(first);
  form.saved({ ...first });
  assert.equal(form.take(), null, "it is saved, so nothing is left to restore");

  // Back on Settings, more is typed, and the page is left again before the first save ends.
  form.keep(first);
  assert.deepEqual(form.take(), first);
  form.keep({ id: null, name: "Sales call" });
  form.saved(first);
  assert.deepEqual(form.take(), { id: null, name: "Sales call" });
});

// spec: summary R19
test("the page shown when a save ends hears what it wrote, and one left since hears nothing", () => {
  const form = keptForm<Form>();
  const heard: string[] = [];
  const leave = form.shownOn((written) => heard.push(`first ${written.name}`));
  const leaveSecond = form.shownOn((written) => heard.push(`second ${written.name}`));
  leave();
  form.saved({ id: null, name: "a" });
  leaveSecond();
  form.saved({ id: null, name: "b" });
  assert.deepEqual(heard, ["second a"]);
});
