// Home's meetings from the connected calendar (docs/specs/calendar.md R11), and the Meetings page's (R16), replaying shared/fixtures/calendar/home.json
// and shared/fixtures/calendar-overlap/home.json.
import { test } from "node:test";
import assert from "node:assert/strict";
import {
  dayAfterKey,
  noMeetings,
  earlierCalls,
  ownCalls,
  type EventView,
  type PageView,
  keptRead,
  meetingDays,
  monthDays,
  monthRange,
  nextChange,
  nextMidnight,
  openDay,
  overlapsOf,
  pageRange,
  homeLists,
  recordingsByMeeting,
  startLocalOf,
  stepMonth,
  todaysMeetings,
  weekStart,
} from "../src/lib/calendar.ts";
import { S } from "../src/lib/strings.ts";
import fixture from "../../../../shared/fixtures/calendar/home.json" with { type: "json" };
import months from "../../../../shared/fixtures/calendar-month/month.json" with { type: "json" };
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

// spec: calendar R16
test("the Meetings page reads whole local days from pastDays before today to aheadDays after it", () => {
  const now = new Date(2026, 11, 2, 15, 30).getTime();
  const { fromMs, toMs } = pageRange(now, 30, 7);
  assert.equal(fromMs, new Date(2026, 10, 2).getTime(), "the start of the local day 30 days before");
  assert.equal(toMs, new Date(2026, 11, 10).getTime(), "the end of the local day 7 days after");
  assert.equal(startLocalOf(new Date(2026, 0, 5, 9, 7).getTime()), "2026-01-05 09:07");
});

// spec: calendar R16; note R7
test("the page's meetings come under day headers, the latest day first, each day's earliest first, opening at today", () => {
  const now = new Date(2026, 11, 2, 12, 0);
  const at = (day: number, hour: number) => new Date(2026, 11, day, hour).getTime();
  const meetings = events([
    { id: "yesterday", startMs: at(1, 9), endMs: at(1, 10) },
    { id: "today-late", startMs: at(2, 16), endMs: at(2, 17) },
    { id: "today-early", startMs: at(2, 9), endMs: at(2, 10) },
    { id: "tomorrow", startMs: at(3, 9), endMs: at(3, 10) },
  ]);
  const days = meetingDays(meetings, now, "en");
  assert.deepEqual(
    days.map((d) => [d.day, d.meetings.map((m) => m.id)]),
    [
      ["2026-12-03", ["tomorrow"]],
      ["2026-12-02", ["today-early", "today-late"]],
      ["2026-12-01", ["yesterday"]],
    ],
  );
  assert.equal(days[1].label, S.notesDayToday());
  assert.equal(days[2].label, S.notesDayYesterday());
  assert.equal(openDay(days, "2026-12-02"), "2026-12-02", "today, with tomorrow above it");
  assert.equal(openDay(days.slice(0, 1).concat(days.slice(2)), "2026-12-02"), "2026-12-01", "else the day before");
  assert.equal(openDay(days.slice(0, 1), "2026-12-02"), "2026-12-03", "else the nearest coming day");
  assert.equal(openDay([], "2026-12-02"), null);
});

// spec: calendar R16; people R1
test("a row has Record only while Home lists that occurrence, by its id and its start", () => {
  const [shown, moved, other] = events([
    { id: "e1", startMs: 1000, endMs: 2000 },
    { id: "e1", startMs: 5000, endMs: 6000 },
    { id: "e2", startMs: 1000, endMs: 2000 },
  ]);
  assert.equal(homeLists([shown], shown), true);
  assert.equal(homeLists([shown], moved), false, "Home still lists it at its old start");
  assert.equal(homeLists([shown], other), false);
});

// spec: calendar R16
test("a meeting's notes are the listed ones whose meeting file names this occurrence, never a draft", () => {
  const [meeting] = events([{ id: "e1", startMs: 1000, endMs: 2000 }]);
  const notes = [
    { id: "a", status: "ready" },
    { id: "b", status: "draft" },
    { id: "c", status: "processing" },
    { id: "d", status: "ready" },
  ];
  const recorded = {
    a: { id: "e1", startMs: 1000 },
    b: { id: "e1", startMs: 1000 },
    c: { id: "e1", startMs: 500 },
    d: { id: "e2", startMs: 1000 },
  };
  assert.deepEqual(
    recordingsByMeeting(recorded, notes)(meeting).map((n) => n.id),
    ["a"],
    "a draft, a moved occurrence and another meeting have none",
  );
});

// spec: calendar R16. The month and the full list share one scan, in the order the notes are listed.
test("the calendar looks up each occurrence without rescanning the library", () => {
  const first = { id: "review 2", startMs: 34 };
  const repeat = { id: first.id, startMs: 35 };
  const moved = { id: first.id, startMs: 36 };
  const other = { id: "4 review 2", startMs: 3 };
  let reads = 0;
  const notes = ["second", "repeat", "draft", "first", "missing", "other"].map((id) => ({
    get id() { reads++; return id; },
    status: id === "draft" ? "draft" : id === "repeat" ? "processing" : "ready",
  }));
  const events = { second: first, repeat, draft: first, first, other };
  const saved = recordingsByMeeting(events, notes);
  const indexed = reads;
  assert.ok(indexed <= notes.length);
  assert.deepEqual(saved(first), [notes[0], notes[3]]);
  assert.deepEqual(saved(repeat), [notes[1]]);
  assert.deepEqual(saved(other), [notes[5]]);
  assert.deepEqual(saved(moved), []);
  assert.deepEqual(saved(first), [notes[0], notes[3]]);
  assert.equal(reads, indexed);
  const refreshed = recordingsByMeeting({ ...events, second: moved }, notes);
  assert.deepEqual(refreshed(first), [notes[3]]);
  assert.deepEqual(refreshed(moved), [notes[0]]);
});

// spec: calendar R16
test("the page shows each read the shell kept, in its order, and a read it did not keep only as the latest", async () => {
  const answers: ((view: PageView) => void)[] = [];
  const read = keptRead(() => new Promise<PageView>((resolve) => answers.push(resolve)));
  const kept = (n: number): PageView => ({ connected: true, events: [], read: n });
  // A first read that lands while a second is under way is shown, as the shell keeps it for a brief.
  const first = read();
  const second = read();
  answers[0](kept(5));
  assert.equal((await first)?.read, 5);
  answers[1](kept(6));
  assert.equal((await second)?.read, 6);
  // One kept before the one shown is not shown again.
  const third = read();
  const fourth = read();
  answers[3](kept(8));
  answers[2](kept(7));
  assert.equal((await fourth)?.read, 8);
  assert.equal(await third, null);
  // A read not kept, as one made under a page that was left, counts only as the latest call's.
  const fifth = read();
  const sixth = read();
  answers[4]({ connected: true, events: null, read: 0 });
  assert.equal(await fifth, null);
  answers[5]({ connected: true, events: null, read: 0 });
  assert.deepEqual(await sixth, { connected: true, events: null, read: 0 });
});

// spec: calendar R11
test("a day with no meeting listed says none are left only when a read got through", () => {
  assert.equal(noMeetings({ read: false, error: null }), "reading");
  assert.equal(noMeetings({ read: true, error: "The link did not answer." }), "failed");
  assert.equal(noMeetings({ read: true, error: null }), "none");
});

// spec: calendar R16
test("a call of its own is a row unless a listed meeting has it, and calls before the days shown wait for Show earlier", () => {
  const now = new Date(2026, 11, 22, 12, 0);
  const at = (month: number, day: number, hour: number) => new Date(2026, month, day, hour).getTime();
  const call = (id: string, startMs: number, more: object = {}) => ({
    id,
    title: id,
    startMs,
    endMs: startMs + 60_000 as number | null,
    status: "ready",
    ...more,
  });
  const [meeting] = events([{ id: "e1", startMs: at(11, 21, 9), endMs: at(11, 21, 10) }]);
  const notes = [
    call("telegram", at(11, 21, 22)),
    call("its-meeting", at(11, 21, 9)),
    call("moved", at(11, 20, 9)),
    call("failed", at(11, 19, 9), { status: "failed" }),
    call("draft", at(11, 21, 11), { status: "draft" }),
    call("recording", at(11, 22, 11), { status: "recording", endMs: null }),
    call("old", at(9, 1, 9)),
  ];
  const recorded = { "its-meeting": { id: "e1", startMs: at(11, 21, 9) }, moved: { id: "e1", startMs: 1 } };
  const { fromMs } = pageRange(now.getTime(), 30, 7);
  const rows = ownCalls(notes, recorded, [meeting], { telegram: ["Ana"] }, fromMs);
  assert.deepEqual(rows.map((r) => r.call.id), ["telegram", "moved", "failed"]);
  assert.deepEqual([rows[0].id, rows[0].attendees], ["note/telegram", ["Ana"]]);
  assert.deepEqual(
    meetingDays([meeting, ...rows], now, "en").map((d) => d.meetings.map((m) => m.id)),
    [["e1", "note/telegram"], ["note/moved"], ["note/failed"]],
  );
  // The days go back from the newest call not shown, so a click always brings one, however long the gap before it.
  const earlier = earlierCalls(notes, fromMs, 30);
  assert.equal(earlier, new Date(2026, 8, 1).getTime());
  assert.deepEqual(ownCalls(notes, recorded, [], {}, earlier ?? 0).at(-1)?.call.id, "old");
  assert.equal(earlierCalls(notes, earlier ?? 0, 30), null, "none is left");
});

// spec: calendar R16
test("the calendar view's month, its own whole local days, and the months beside it", () => {
  for (const c of months.cases) {
    const { fromMs, toMs } = monthRange(c.month);
    assert.deepEqual([startLocalOf(fromMs), startLocalOf(toMs)], [c.from, c.to], c.name);
    assert.deepEqual([stepMonth(c.month, -1), stepMonth(c.month, 1)], [c.previous, c.next], c.name);
    const { lead, days } = monthDays(c.month, c.firstDay);
    assert.deepEqual([lead, days.length], [c.lead, c.days], c.name);
    assert.deepEqual([days[0], days.at(-1)], [`${c.month}-01`, `${c.month}-${c.days}`], c.name);
  }
});

// spec: calendar R16
test("the keys of the month's days go to the days around, over the month's edges", () => {
  assert.equal(dayAfterKey("2026-12-29", "ArrowLeft"), "2026-12-28");
  assert.equal(dayAfterKey("2026-12-31", "ArrowRight"), "2027-01-01");
  assert.equal(dayAfterKey("2026-03-03", "ArrowUp"), "2026-02-24");
  assert.equal(dayAfterKey("2026-12-29", "ArrowDown"), "2027-01-05");
  assert.equal(dayAfterKey("2027-01-31", "PageDown"), "2027-02-28", "a shorter month's last day");
  assert.equal(dayAfterKey("2027-01-31", "PageUp"), "2026-12-31");
  assert.equal(dayAfterKey("2026-12-29", "Enter"), null);
});

// spec: calendar R16
test("a week starts on its region's first day", () => {
  for (const c of months.weekStart) {
    assert.equal(weekStart(c.locale), c.firstDay, c.locale);
  }
});
