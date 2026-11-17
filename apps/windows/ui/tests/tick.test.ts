// The tasks an answer shows with a box, in the order the shell ticks them (docs/specs/summary.md R16, R18).
import { test } from "node:test";
import assert from "node:assert/strict";
import { tasks } from "../src/lib/markdown.ts";
import fixture from "../../../../shared/fixtures/summary/tick.json" with { type: "json" };

// spec: summary R18
test("the page numbers an answer's tasks as the shell ticks them", () => {
  for (const c of fixture.cases) {
    const shown = tasks(c.text);
    assert.equal(shown.length, c.tasks, c.name);
    const expected = c.expected.text;
    if (expected !== undefined) {
      const after = tasks(expected);
      assert.equal(after[c.index], c.checked, c.name);
      after.forEach((ticked, i) => i === c.index || assert.equal(ticked, shown[i], `${c.name}: task ${i} stays`));
    }
  }
});
