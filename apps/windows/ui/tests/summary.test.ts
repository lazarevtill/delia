// The summary pages' state (docs/specs/summary.md R16).
import { test } from "node:test";
import assert from "node:assert/strict";
import { latestRead, pickTemplate, startTemplate, templateName } from "../src/lib/summary.ts";
import templates from "../../../../shared/fixtures/summary/templates.json" with { type: "json" };

/** A load whose calls each answer, or fail, when the test says so. */
function loads() {
  const calls: { answer: (value: string) => void; fail: (error: string) => void }[] = [];
  const load = () =>
    new Promise<string>((resolve, reject) => {
      calls.push({ answer: resolve, fail: reject });
    });
  return { calls, load };
}

// spec: summary R16
test("an older read that answers after a newer one is dropped, so the page never goes back", async () => {
  const { calls, load } = loads();
  const read = latestRead(load);
  const first = read();
  const second = read();
  calls[1].answer("done");
  calls[0].answer("running");
  assert.equal(await second, "done");
  assert.equal(await first, null);
});

// spec: summary R16
test("an older read that fails after a newer one started is dropped too; the newest one's failure is kept", async () => {
  const { calls, load } = loads();
  const read = latestRead(load);
  const first = read();
  const second = read();
  calls[0].fail("old");
  calls[1].fail("new");
  assert.equal(await first, null);
  await assert.rejects(second, (e) => e === "new");
});

// spec: summary R16
test("a single read gives its answer", async () => {
  const { calls, load } = loads();
  const read = latestRead(load);
  const only = read();
  calls[0].answer("done");
  assert.equal(await only, "done");
});

// spec: summary R16 R20
test("the template picker starts at the saved summary's template, else the default, else the first built-in", () => {
  for (const c of templates.starts) {
    assert.equal(startTemplate(c.builtIn, c.custom, c.default, c.saved), c.start, c.name);
  }
});

// spec: summary R19
test("the user's own templates go by the name they gave", () => {
  const own = [{ id: "custom-1", name: "Sales", instructions: "Notes" }];
  assert.equal(templateName("custom-1", own), "Sales");
  assert.equal(templateName("custom-2", own), "custom-2");
});

// spec: summary R16 R20
test("the picker starts once, again for a newer summary or a template gone, and otherwise keeps the user's choice", () => {
  const fresh = { template: "general", started: false, pickedFrom: null };
  const saved = { template: "one-on-one", createdMs: 5 };
  // The first read starts at the saved summary's template, also when the user's templates could not be read.
  const first = pickTemplate(fresh, saved, [], null);
  assert.deepEqual(first, { template: "one-on-one", started: true, pickedFrom: 5 });
  // The user picks Standup; a read of the same summary, as after a tick, keeps it, read templates or not.
  const chosen = { ...first, template: "standup" };
  assert.equal(pickTemplate(chosen, saved, [], null).template, "standup");
  assert.equal(pickTemplate(chosen, saved, ["custom-1"], "custom-1").template, "standup");
  // A newer summary starts it again.
  assert.equal(pickTemplate(chosen, { template: "general", createdMs: 9 }, [], null).template, "general");
  // The user's template it shows was deleted: back to the start.
  const mine = { ...first, template: "custom-1" };
  assert.equal(pickTemplate(mine, saved, ["custom-1"], null).template, "custom-1");
  assert.equal(pickTemplate(mine, saved, [], null).template, "one-on-one");
  // No summary yet: the default.
  assert.equal(pickTemplate(fresh, null, ["custom-1"], "custom-1").template, "custom-1");
});
