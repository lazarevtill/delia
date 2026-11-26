// Find in the transcript (docs/specs/note.md R26): the matches, on the shared fixture, and the current match.
import { test } from "node:test";
import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import { type Match, currentIndex, findIn, follow, matches, pieces, ranges, step } from "../src/lib/find.ts";

const fixture = JSON.parse(
  readFileSync(new URL("../../../../shared/fixtures/note/find.json", import.meta.url), { encoding: "utf-8" }),
) as { cases: { name: string; text: string; query: string; marked: string }[] };

// spec: note R26
test("find marks each match in any case and without accents, left to right and never overlapping", () => {
  assert.ok(fixture.cases.length > 0);
  for (const c of fixture.cases) {
    const shown = pieces(c.text, findIn(c.text, c.query).map((r) => ({ ...r, current: false })))
      .map((p) => (p.mark === null ? p.text : `[${p.text}]`))
      .join("");
    assert.equal(shown, c.marked, c.name);
  }
});

const lines = [
  { id: "l1", startMs: 0, text: "The plan for Friday" },
  { id: "l2", startMs: 4000, text: "No word here" },
  { id: "l3", startMs: 9000, text: "A plan, and plan B" },
];

// spec: note R26
test("the matches are the lines' in their order, each with its line", () => {
  assert.deepEqual(
    matches(lines, "PLAN").map((m) => [m.line, m.start, m.end]),
    [
      ["l1", 4, 8],
      ["l3", 2, 6],
      ["l3", 12, 16],
    ],
  );
  assert.deepEqual(matches(lines, " "), []);
});

// spec: note R26
test("Next and Previous wrap at the ends", () => {
  assert.equal(step(0, 3, 1), 1);
  assert.equal(step(2, 3, 1), 0);
  assert.equal(step(0, 3, -1), 2);
  assert.equal(step(0, 1, 1), 0);
});

// spec: note R26 recording R34. Live lines arrive in the order of their start, so one can come before the current
// match; the final transcript replaces the live lines with lines of other ids.
test("the current match stays the one it was as lines arrive, else the first after it, else the last", () => {
  const found = matches(lines, "plan");
  assert.equal(currentIndex([], null), -1, "no match");
  assert.equal(currentIndex(found, null), 0, "a new query starts at the first");
  const second = found[1];
  const earlier = { id: "live-9", startMs: 2000, text: "plan" };
  const more = matches([lines[0], earlier, ...lines.slice(1)], "plan");
  assert.deepEqual(more[currentIndex(more, second)], second, "a line before it keeps it current");
  const replaced = matches(
    lines.map((l) => ({ ...l, id: `final-${l.id}` })),
    "plan",
  );
  assert.equal(currentIndex(replaced, second), 1, "its line gone, the first match from its start on");
  const late: Match = { line: "gone", startMs: 60_000, start: 0, end: 4 };
  assert.equal(currentIndex(found, late), 2, "nothing after it: the last");
});

// spec: note R26 recording R34. A text typed while nothing matches it yet: the first match to arrive is current from
// then on, so a line from the other source that starts before it does not take its place.
test("the first match to arrive is kept as earlier ones arrive", () => {
  let current: Match | null = follow(matches([], "plan"), null);
  assert.equal(current, null, "nothing to follow yet");
  const later = { id: "live-2", startMs: 5000, text: "the plan" };
  current = follow(matches([later], "plan"), current);
  assert.equal(current?.line, "live-2", "the first to arrive");
  const earlier = { id: "live-3", startMs: 1000, text: "a plan" };
  current = follow(matches([earlier, later], "plan"), current);
  assert.equal(current?.line, "live-2", "kept as an earlier one arrives");
  assert.equal(follow([], current), current, "kept while there is nothing to find, as with the bar closed");
});

// spec: note R26
test("each line gets its own matches, the current one marked apart", () => {
  const found = matches(lines, "plan");
  const byLine = ranges(found, 2);
  assert.deepEqual(byLine.get("l1"), [{ start: 4, end: 8, current: false }]);
  assert.deepEqual(byLine.get("l3"), [
    { start: 2, end: 6, current: false },
    { start: 12, end: 16, current: true },
  ]);
  assert.equal(byLine.get("l2"), undefined);
  assert.deepEqual(
    pieces("A plan, and plan B", byLine.get("l3") ?? []),
    [
      { text: "A ", mark: null },
      { text: "plan", mark: "match" },
      { text: ", and ", mark: null },
      { text: "plan", mark: "current" },
      { text: " B", mark: null },
    ],
  );
  assert.deepEqual(pieces("", []), [{ text: "", mark: null }], "an empty line is one piece");
});

// spec: note R26
test("a decomposed й is found as й and never as и", () => {
  assert.deepEqual(findIn("мой дом", "мой"), [{ start: 0, end: 4 }]);
  assert.deepEqual(findIn("мой дом", "мои"), []);
  assert.deepEqual(findIn("мой", "мой"), [{ start: 0, end: 3 }]);
});
