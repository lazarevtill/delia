// The sources of an answer across calls (docs/specs/ask.md R8), against shared/fixtures/ask-sources/marks.json.
import { test } from "node:test";
import assert from "node:assert/strict";
import { runs } from "../src/lib/markdown.ts";
import { citedRuns, cites, splitSources } from "../src/lib/sources.ts";
import fixture from "../../../../shared/fixtures/ask-sources/marks.json" with { type: "json" };

// spec: ask R8
test("a mark of the calls carried is a source, with the first time of the sentence it ends", () => {
  for (const c of fixture.cases) {
    assert.deepEqual(splitSources(c.text, c.calls), c.parts, c.name);
  }
});

// spec: ask R8
test("an answer with no mark shown as a source falls back to the list of calls", () => {
  for (const c of fixture.cites) {
    assert.equal(cites(c.text, c.calls), c.cites, c.name);
  }
});

// spec: ask R8
test("links are never sources and a range starts at its first moment", () => {
  assert.equal(cites("See [1](0:04) and ![2](img.png)", 2), false);
  assert.equal(cites("See [1](0:04) and [2]", 2), true);
  assert.deepEqual(splitSources("Agreed (0:04–0:50) [1]", 1), [
    { text: "Agreed (0:04–0:50) " },
    { call: 1, time: "0:04", ms: 4000 },
  ]);
});

// spec: ask R8, summary R16 R22
test("a source keeps its sentence across emphasis, code and literal links", () => {
  for (const c of fixture.formatted) {
    const line = runs(c.text);
    for (const style of ["strong", "em", "code"] as const) {
      const words = line.filter((r) => r[style]).map((r) => r.text).join("");
      assert.equal(words, c[style], c.name);
    }
    assert.deepEqual(citedRuns(line, c.calls).flatMap((r) => r.source ? [r.source] : []), c.sources, c.name);
  }
});
