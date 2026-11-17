// Home's meetings from the connected calendar (docs/specs/calendar.md R11).
import { test } from "node:test";
import assert from "node:assert/strict";
import { type EventView, nextChange, todaysMeetings } from "../src/lib/calendar.ts";

const HOUR = 3_600_000;

function event(id: string, startMs: number, endMs: number): EventView {
  return { id, title: id, startMs, endMs, conference: false, attendees: [], agenda: "" };
}

// A local day: today's midnight and tomorrow's, in this machine's time zone.
const midnight = new Date(2026, 10, 18).getTime();
const tomorrow = new Date(2026, 10, 19).getTime();
const now = midnight + 10 * HOUR;

// spec: calendar R11
test("the meetings of the local day that have not ended, by start", () => {
  const events = [
    event("later", now + 2 * HOUR, now + 3 * HOUR),
    event("ended", now - 2 * HOUR, now - HOUR),
    event("now", now - HOUR / 2, now + HOUR / 2),
    event("tomorrow", tomorrow + HOUR, tomorrow + 2 * HOUR),
    event("ends at now", now - HOUR, now),
  ];
  assert.deepEqual(
    todaysMeetings(events, now).map((e) => e.id),
    ["now", "later"],
  );
  assert.deepEqual(todaysMeetings([], now), []);
});

// spec: calendar R11
test("the list changes next when a shown meeting starts or ends, or at midnight", () => {
  const shown = [event("now", now - HOUR / 2, now + HOUR / 2), event("later", now + 2 * HOUR, now + 3 * HOUR)];
  assert.equal(nextChange(shown, now), now + HOUR / 2);
  assert.equal(nextChange([event("later", now + 2 * HOUR, now + 3 * HOUR)], now), now + 2 * HOUR);
  assert.equal(nextChange([], now), tomorrow);
  assert.equal(nextChange([event("late", now + HOUR, tomorrow + HOUR)], now + 1.5 * HOUR), tomorrow);
});
