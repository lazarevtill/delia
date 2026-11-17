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

// spec: summary R16 R20 collections R4
test("the template picker starts at the saved summary's template, else the collection's, else the default, else the first built-in", () => {
  for (const c of templates.starts) {
    const collection = "collection" in c ? (c.collection as string | null) : null;
    assert.equal(startTemplate(c.builtIn, c.custom, c.default, c.saved, collection), c.start, c.name);
  }
});

// spec: summary R19
test("the user's own templates go by the name they gave", () => {
  const own = [{ id: "custom-1", name: "Sales", instructions: "Notes" }];
  assert.equal(templateName("custom-1", own), "Sales");
  assert.equal(templateName("custom-2", own), "custom-2");
});

// spec: summary R16 R20
test("the picker follows the start until the user chooses, and keeps a choice until a newer summary or it is gone", () => {
  const fresh = { template: "general", chosen: false, pickedFrom: null };
  const saved = { template: "custom-1", createdMs: 5 };
  // The templates could not be read yet: a provisional start, made again once they are.
  const provisional = pickTemplate(fresh, saved, null, null);
  assert.deepEqual(provisional, { template: "general", chosen: false, pickedFrom: 5 });
  assert.equal(pickTemplate(provisional, saved, ["custom-1"], "general").template, "custom-1");
  // No summary yet: the default, once known.
  assert.equal(pickTemplate(fresh, null, ["custom-2"], "custom-2").template, "custom-2");
  // The user chooses Standup: a read of the same summary keeps it, templates read or not.
  const chosen = { template: "standup", chosen: true, pickedFrom: 5 };
  assert.equal(pickTemplate(chosen, saved, null, null).template, "standup");
  assert.equal(pickTemplate(chosen, saved, ["custom-1"], "custom-1").template, "standup");
  // A newer summary starts it again.
  const newer = pickTemplate(chosen, { template: "one-on-one", createdMs: 9 }, ["custom-1"], null);
  assert.deepEqual(newer, { template: "one-on-one", chosen: false, pickedFrom: 9 });
  // The user's template it names was deleted: back to the start.
  const mine = { template: "custom-1", chosen: true, pickedFrom: 5 };
  assert.equal(pickTemplate(mine, saved, ["custom-1"], null).template, "custom-1");
  assert.equal(pickTemplate(mine, { template: "standup", createdMs: 5 }, [], null).template, "standup");
});
