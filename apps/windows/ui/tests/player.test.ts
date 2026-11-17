// The note page's player (docs/specs/playback.md R2 to R4).
import { test } from "node:test";
import assert from "node:assert/strict";
import { clipRange, lineAt, nextRun } from "../src/lib/player.ts";

const lines = [
  { id: "l1", startMs: 0, endMs: 2000 },
  { id: "l2", startMs: 2500, endMs: 4000 },
  { id: "l3", startMs: 3500, endMs: 6000 },
];

// spec: playback R2
test("the line being heard is the last one started that has not ended", () => {
  assert.equal(lineAt(lines, 0), "l1");
  assert.equal(lineAt(lines, 2200), null, "between lines");
  assert.equal(lineAt(lines, 3700), "l3", "two lines overlap: the later");
  assert.equal(lineAt(lines, 6000), null, "after the last");
});

// spec: playback R3
test("a speaker's runs play in turn and stop after the last", () => {
  const runs: [number, number][] = [
    [1000, 2000],
    [5000, 6000],
  ];
  assert.equal(nextRun(runs, 1500), null, "inside a run");
  assert.equal(nextRun(runs, 2000), 5000, "a run ended: the next");
  assert.equal(nextRun(runs, 0), 1000, "before the first");
  assert.equal(nextRun(runs, 6000), "stop");
});

// spec: playback R4
test("a clip spans the selected lines, from the first's start to the last's end", () => {
  assert.deepEqual(clipRange(lines, new Set(["l2", "l1"])), { startMs: 0, endMs: 4000 });
  assert.deepEqual(clipRange(lines, new Set(["l3"])), { startMs: 3500, endMs: 6000 });
  assert.equal(clipRange(lines, new Set()), null);
});
