// The names a speakers answer suggests for a note's speakers (docs/specs/summary.md R23).
import { test } from "node:test";
import assert from "node:assert/strict";
import { suggestedNames } from "../src/lib/speakers.ts";
import fixture from "../../../../shared/fixtures/summary/speakers.json" with { type: "json" };

// spec: summary R23
test("a line `<label>: <name>` suggests a name for a speaker Delia named, never the user's own", () => {
  for (const c of fixture.cases) {
    const found = suggestedNames(c.answer, c.speakers, fixture.maxNameChars);
    assert.deepEqual(Object.fromEntries(found), c.expected, c.name);
  }
});
