// Filler words (docs/specs/fillers.md R1), as the export takes them out.
import { test } from "node:test";
import assert from "node:assert/strict";
import { withoutFillers } from "../src/lib/fillers.ts";
import fixture from "../../../../shared/fixtures/fillers/fillers.json" with { type: "json" };

// spec: fillers R1
test("a line loses its filler words and keeps its sentence, as the export does", () => {
  for (const c of fixture.cases) {
    assert.equal(withoutFillers(c.text, fixture.words), c.expected, c.name);
  }
});
