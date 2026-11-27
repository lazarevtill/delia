// Home's meetings from the connected calendar (docs/specs/calendar.md R11), replaying shared/fixtures/calendar/home.json
// and shared/fixtures/calendar-overlap/home.json.
import { test } from "node:test";
import assert from "node:assert/strict";
import { type EventView, nextChange, nextMidnight, overlapsOf, todaysMeetings } from "../src/lib/calendar.ts";
import fixture from "../../../../shared/fixtures/calendar/home.json" with { type: "json" };
import overlap from "../../../../shared/fixtures/calendar-overlap/home.json" with { type: "json" };

function events(rows: { id: string; startMs: number; endMs: number }[]): EventView[] {
  return rows.map((r) => ({ ...r, title: r.id, conference: false, attendees: [], agenda: "" }));
}

// spec: calendar R11
test("the meetings of the day that have not ended, by start", () => {
  for (const c of fixture.list) {
    assert.deepEqual(
      todaysMeetings(events(c.events), c.nowMs, c.dayEndMs).map((e) => e.id),
      c.ids,
      c.name,
    );
  }
});

// spec: calendar R11
test("the list changes next when a shown meeting starts or ends, or at the day's end", () => {
  for (const c of fixture.next) {
    assert.equal(nextChange(events(c.shown), c.nowMs, c.dayEndMs), c.next, c.name);
  }
});

// spec: calendar R11
test("the day ends at the next local midnight", () => {
  const morning = new Date(2026, 10, 18, 9, 30).getTime();
  assert.equal(nextMidnight(morning), new Date(2026, 10, 19).getTime());
  assert.equal(nextMidnight(new Date(2026, 11, 31, 23, 59).getTime()), new Date(2027, 0, 1).getTime());
});

// spec: calendar R11
test("each listed meeting names the listed meetings it overlaps", () => {
  for (const c of overlap.cases) {
    const shown = todaysMeetings(
      c.events.map((e) => ({ ...e, conference: false, attendees: [], agenda: "" })),
      c.nowMs,
      c.dayEndMs,
    );
    assert.deepEqual(
      shown.map((m) => ({ id: m.id, titles: overlapsOf(m, shown) })),
      c.overlaps,
      c.name,
    );
  }
});

// spec: calendar R11 R12
test("the meetings starting within the heads-up are listed after midnight too", () => {
  for (const c of overlap.ahead) {
    const events = c.events.map((e) => ({ ...e, conference: false, attendees: [], agenda: "" }));
    assert.deepEqual(
      todaysMeetings(events, c.nowMs, c.dayEndMs, c.headsUpMinutes * 60_000).map((e) => e.id),
      c.ids,
      c.name,
    );
  }
});
