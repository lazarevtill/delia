// The transcript times in a summary or an answer (docs/specs/summary.md R22), against shared/fixtures/summary/times.json.
import { test } from "node:test";
import assert from "node:assert/strict";
import { lineForTime, splitTimes } from "../src/lib/times.ts";
import fixture from "../../../../shared/fixtures/summary/times.json" with { type: "json" };

// spec: summary R22
test("a time in parentheses, as the transcript writes it, is a time", () => {
  for (const c of fixture.cases) {
    assert.deepEqual(splitTimes(c.text), c.parts, c.name);
  }
});

// spec: summary R22
test("a time shows the last line started by the end of its second", () => {
  for (const c of fixture.targets) {
    assert.equal(lineForTime(fixture.lines, c.ms)?.id, c.line, c.name);
  }
  assert.equal(lineForTime([], 0), null);
});
