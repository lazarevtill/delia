// A note's highlights (docs/specs/marks.md R2, R3), against shared/fixtures/marks/marks.json.
import { test } from "node:test";
import assert from "node:assert/strict";
import { highlights, markOf, type Mark } from "../src/lib/marks.ts";
import fixture from "../../../../shared/fixtures/marks/marks.json" with { type: "json" };
import note from "../../../../shared/fixtures/note/valid/ready-call.json" with { type: "json" };

const marks = fixture.export[0].marks as Mark[];

// spec: marks R3
test("the highlights are the lines marked, in the transcript's order, a gone or re-transcribed line left out", () => {
  assert.deepEqual(
    highlights(note.lines, marks).map((h) => [h.line.id, h.mark.comment]),
    [
      ["l1", null],
      ["l4", "Close"],
    ],
  );
});

// spec: marks R2
test("a line's mark is the one with its id and its start", () => {
  assert.equal(markOf(marks, { id: "l4", startMs: 3725000 })?.comment, "Close");
  assert.equal(markOf(marks, { id: "l2", startMs: 81000 }), null, "l2 was marked at another start");
});
