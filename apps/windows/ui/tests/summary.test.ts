// The summary pages' state (docs/specs/summary.md R16).
import { test } from "node:test";
import assert from "node:assert/strict";
import { latestRead } from "../src/lib/summary.ts";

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
