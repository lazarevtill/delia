// The transcript's turns and paragraphs (docs/specs/note.md R28), replaying shared/fixtures/transcript-turns/turns.json.
import { test } from "node:test";
import assert from "node:assert/strict";
import { turnsOf } from "../src/lib/turns.ts";
import fixture from "../../../../shared/fixtures/transcript-turns/turns.json" with { type: "json" };

// spec: note R28
test("a speaker's lines in a row are one turn, in paragraphs that end with a sentence", () => {
  for (const c of fixture.cases) {
    const turns = turnsOf(c.lines, c.paragraphChars).map((turn) => {
      const paragraphs: string[][] = [];
      for (const { line, starts } of turn.lines) {
        if (starts) {
          paragraphs.push([]);
        }
        paragraphs.at(-1)?.push(line.id);
      }
      return { speaker: turn.speaker, paragraphs };
    });
    assert.deepEqual(turns, c.turns, c.name);
  }
});
