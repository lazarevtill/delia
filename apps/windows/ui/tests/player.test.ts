// The note page's player (docs/specs/playback.md R2 to R4), against shared/fixtures/playback/player.json.
import { mock, test } from "node:test";
import assert from "node:assert/strict";
import { clipRange, heardIn, lineAt, nextRun, player } from "../src/lib/player.ts";
import fixture from "../../../../shared/fixtures/playback/player.json" with { type: "json" };

const runs = fixture.runs as [number, number][];

// spec: playback R2
test("the line heard belongs to the note it was heard in", () => {
  const heard = { note: "1762070400000", line: "l2" };
  assert.equal(heardIn(heard, "1762070400000"), "l2");
  // Another note opened: its own l2 is not the one being heard.
  assert.equal(heardIn(heard, "1762333200000"), null);
  assert.equal(heardIn(null, "1762070400000"), null);
});

// spec: playback R2
test("the line being heard is the last one started that has not ended", () => {
  for (const c of fixture.heard) {
    assert.equal(lineAt(fixture.lines, c.ms), c.line, c.name);
  }
});

// spec: playback R3
test("a speaker's runs play in turn and stop after the last", () => {
  for (const c of fixture.next) {
    assert.equal(nextRun(runs, c.ms), c.next, c.name);
  }
});

// spec: playback R4
test("a clip spans the earliest start and latest end among the selected lines", () => {
  for (const c of fixture.clips) {
    assert.deepEqual(clipRange(fixture.lines, new Set(c.selected)), c.clip, c.name);
  }
});

// spec: playback R4. Spreading every time into Math.min or Math.max can exceed the browser's argument limit.
test("selecting a long transcript does not turn every line into a function argument", () => {
  const lines = Array.from({ length: 160_000 }, (_, i) => ({ id: String(i), startMs: i, endMs: i + 1 }));
  lines[1].endMs = 200_000;
  const chosen = new Set(lines.map((line) => line.id));
  chosen.delete("0");
  assert.deepEqual(clipRange(lines, chosen), { startMs: 1, endMs: 200_000 });
});

// spec: playback R3
test("the end of the run being played is kept by a timer, not only by the time reports", () => {
  mock.timers.enable({ apis: ["setTimeout"] });
  try {
    const audio = { currentTime: 0, paused: false, playbackRate: 2, play: async () => {}, pause() { this.paused = true; } };
    player.attach(audio as unknown as HTMLAudioElement);
    player.playRuns([
      [1000, 2000],
      [5000, 6000],
    ]);
    assert.equal(audio.currentTime, 1);
    player.heard(1000);
    // No time report comes; at 2x the run's second of sound ends after half a second, and the next run starts.
    audio.currentTime = 2;
    mock.timers.tick(500);
    assert.equal(audio.currentTime, 5);
    audio.currentTime = 6;
    mock.timers.tick(500);
    assert.equal(audio.paused, true, "after the last run");
  } finally {
    player.attach(null);
    mock.timers.reset();
  }
});

// spec: playback R2
test("a player taken off the page is paused, so it never plays on hidden", () => {
  const audio = { currentTime: 0, paused: false, playbackRate: 1, play: async () => {}, pause() { this.paused = true; } };
  player.attach(audio as unknown as HTMLAudioElement);
  player.attach(null);
  assert.equal(audio.paused, true);
});
