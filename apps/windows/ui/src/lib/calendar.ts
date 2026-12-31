// The calendar as the shell gives it (docs/specs/calendar.md R9): `calendar_get`, and `calendar-changed` to ask again.
import { byDay } from "./notes.ts";

export type EventView = {
  id: string;
  title: string;
  startMs: number;
  endMs: number;
  conference: boolean;
  attendees: string[];
  agenda: string;
};

export type CalendarView = {
  clientId: string | null;
  // R13: the saved private link's host, never the link.
  linkHost: string | null;
  connected: boolean;
  signingIn: boolean;
  disconnecting: boolean;
  events: EventView[];
  // R11: whether a read has ended since the calendar connected or Delia started.
  read: boolean;
  error: string | null;
};

/** R11: the end of the local day of `ms`, the next local midnight. */
export function nextMidnight(ms: number): number {
  const day = new Date(ms);
  return new Date(day.getFullYear(), day.getMonth(), day.getDate() + 1).getTime();
}

/**
 * R11: the events of the day that ends at `dayEndMs` that have not ended at `nowMs`, and those starting within
 * `aheadMs`, the heads-up's (R12), so a heads-up's meetings are listed also after midnight; by start.
 */
export function todaysMeetings(events: EventView[], nowMs: number, dayEndMs: number, aheadMs = 0): EventView[] {
  return events
    .filter((e) => e.endMs > nowMs && (e.startMs < dayEndMs || e.startMs <= nowMs + aheadMs))
    .sort((a, b) => a.startMs - b.startMs);
}

/** R11: what Home says while it lists no meeting: that the last read failed, that the first is still under way, or
 * that none are left, which only a read that got through can tell. */
export function noMeetings(view: Pick<CalendarView, "read" | "error">): "failed" | "reading" | "none" {
  return view.error !== null ? "failed" : view.read ? "none" : "reading";
}

/** R11: when the list of `shown` changes next by itself: a meeting starting or ending, else the day's end. */
export function nextChange(shown: EventView[], nowMs: number, dayEndMs: number): number {
  const moments = shown.flatMap((e) => [e.startMs, e.endMs]).filter((ms) => ms > nowMs);
  return Math.min(dayEndMs, ...moments);
}

/** R11: the titles of the meetings of `shown` that overlap `meeting`, sharing some of its time, in their order. */
export function overlapsOf(meeting: EventView, shown: EventView[]): string[] {
  return shown
    .filter((e) => e.id !== meeting.id && e.startMs < meeting.endMs && meeting.startMs < e.endMs)
    .map((e) => e.title);
}

/** R16: what the Meetings page shows of its days: whether a calendar is connected, and its meetings by start, or null
 * when the read failed. */
export type PageView = {
  connected: boolean;
  events: EventView[] | null;
  /** The read's number while the shell keeps its meetings for a brief, else 0 (R16). */
  read: number;
};

/** R16: wraps the page's read so the page shows each read the shell kept for a brief, in the order it kept them, unless
 * a later one shows already, so the page always shows the meetings a brief takes; a read it did not keep, or one that
 * failed, counts only as the latest call's, as `latestRead` has it. */
export function keptRead(load: () => Promise<PageView>): () => Promise<PageView | null> {
  let latest = 0;
  let shown = 0;
  return async () => {
    const mine = ++latest;
    try {
      const answer = await load();
      if (answer.read > 0) {
        if (answer.read <= shown) {
          return null;
        }
        shown = answer.read;
        return answer;
      }
      return mine === latest ? answer : null;
    } catch (e) {
      if (mine === latest) {
        throw e;
      }
      return null;
    }
  };
}

/** R16: the calendar event a note recorded, as its meeting file keeps it (people R1): the occurrence's id and start. */
export type NoteEvent = { id: string; startMs: number };

/** R16: the Meetings page's days at `nowMs`: from the start of the local day `pastDays` before it to the end of the
 * one `aheadDays` after it, whole local days. */
export function pageRange(nowMs: number, pastDays: number, aheadDays: number): { fromMs: number; toMs: number } {
  const day = new Date(nowMs);
  const at = (days: number) => new Date(day.getFullYear(), day.getMonth(), day.getDate() + days).getTime();
  return { fromMs: at(-pastDays), toMs: at(aheadDays + 1) };
}

const two = (n: number) => String(n).padStart(2, "0");

/** The local `YYYY-MM-DD HH:MM` of `ms`, as a note's start is written (note R21). */
export function startLocalOf(ms: number): string {
  const d = new Date(ms);
  return `${d.getFullYear()}-${two(d.getMonth() + 1)}-${two(d.getDate())} ${two(d.getHours())}:${two(d.getMinutes())}`;
}

/** R16: the page's meetings under the Notes list's day headers (note R7), each under the local day it starts on, the
 * latest day first, each day's meetings earliest first. */
export function meetingDays<T extends EventView>(
  events: readonly T[],
  now: Date,
  lang?: string,
): { key: string; label: string; day: string; meetings: T[] }[] {
  const rows = events
    .map((event) => ({ startLocal: startLocalOf(event.startMs), event }))
    .sort(
      (a, b) =>
        b.startLocal.slice(0, 10).localeCompare(a.startLocal.slice(0, 10)) ||
        a.event.startMs - b.event.startMs ||
        a.event.id.localeCompare(b.event.id),
    );
  return byDay(rows, now, lang).map((group) => ({
    key: group.key,
    label: group.label,
    day: group.notes[0].startLocal.slice(0, 10),
    meetings: group.notes.map((row) => row.event),
  }));
}

/** R16: the day the page opens at: the first not after `today` (`YYYY-MM-DD`), so today when it has meetings, else
 * the nearest day before it, else the nearest coming day; null with none. */
export function openDay(days: readonly { day: string }[], today: string): string | null {
  return days.find((d) => d.day <= today)?.day ?? days.at(-1)?.day ?? null;
}

/** R16: whether Home lists `meeting` as the page shows it, the same occurrence by its id and its start, so the row's
 * Record records the meeting the row shows. */
export function homeLists(listed: readonly EventView[], meeting: EventView): boolean {
  return listed.some((event) => event.id === meeting.id && event.startMs === meeting.startMs);
}

/** R16: a repeating or moved event keeps its id. Its start distinguishes the occurrence. */
function occurrence(event: NoteEvent): string {
  return `${event.startMs} ${event.id}`;
}

/** Index the non-draft notes once in list order for both the month and the full rows. */
export function recordingsByMeeting<T extends { id: string; status: string }>(
  events: Readonly<Record<string, NoteEvent>>,
  notes: readonly T[],
): (meeting: NoteEvent) => readonly T[] {
  const byOccurrence = new Map<string, T[]>();
  for (const note of notes) {
    if (note.status === "draft") continue;
    const event = events[note.id];
    if (!event) continue;
    const key = occurrence(event);
    const group = byOccurrence.get(key);
    if (group) group.push(note);
    else byOccurrence.set(key, [note]);
  }
  return (meeting) => byOccurrence.get(occurrence(meeting)) ?? [];
}

/** A listed note, as the page's own calls need it. */
type Call = { id: string; title: string; startMs: number; endMs: number | null; status: string };

/** Whether `note` is a call that took place: neither a draft nor one still recording. */
function took(note: Call): note is Call & { endMs: number } {
  return note.status !== "draft" && note.status !== "recording" && note.endMs !== null;
}

/** R16: a row of the page: a meeting of the calendar, or a call no listed meeting has, its note in `call`. */
export type Row<T = unknown> = EventView & { call?: T };

/** R16: the calls that started at `fromMs` or later and that no meeting of `meetings` has, each as a row with its own
 * people, so a call shows with no calendar connected, and one recorded outside it, or from a meeting moved since. */
export function ownCalls<T extends Call>(
  notes: readonly T[],
  events: Readonly<Record<string, NoteEvent>>,
  meetings: readonly EventView[],
  people: Readonly<Record<string, string[]>>,
  fromMs: number,
): (Row<T> & { call: T })[] {
  const listed = new Set(meetings.map(occurrence));
  return notes.flatMap((note) => {
    const event = events[note.id];
    if (!took(note) || note.startMs < fromMs || (event && listed.has(occurrence(event)))) {
      return [];
    }
    const { startMs, endMs, title } = note;
    return [{ id: `note/${note.id}`, title, startMs, endMs, conference: false, attendees: people[note.id] ?? [], agenda: "", call: note }];
  });
}

/** R16: where the page's calls start once Show earlier calls is clicked: `days` whole local days before the newest call
 * older than `fromMs`; null with none older. */
export function earlierCalls(notes: readonly Call[], fromMs: number, days: number): number | null {
  const older = notes.filter((note) => took(note) && note.startMs < fromMs).map((note) => note.startMs);
  return older.length === 0 ? null : pageRange(older.reduce((a, b) => Math.max(a, b)), days, 0).fromMs;
}

/** R16: the calendar view's month, `YYYY-MM`, from the start of its first local day to the end of its last. */
export function monthRange(month: string): { fromMs: number; toMs: number } {
  const [year, at] = month.split("-").map(Number);
  return { fromMs: new Date(year, at - 1, 1).getTime(), toMs: new Date(year, at, 1).getTime() };
}

/** R16: the month `by` months after `month`, before it when negative. */
export function stepMonth(month: string, by: number): string {
  const [year, at] = month.split("-").map(Number);
  return startLocalOf(new Date(year, at - 1 + by, 1).getTime()).slice(0, 7);
}

/** R16: the day a key goes to from `day` in the month: Left and Right the day before and after, Up and Down the same day
 * of the week before and after, Page Up and Page Down of the month before and after, or its last day; null for any other
 * key. */
export function dayAfterKey(day: string, key: string): string | null {
  const [year, at, date] = day.split("-").map(Number);
  const by = new Map([["ArrowLeft", -1], ["ArrowRight", 1], ["ArrowUp", -7], ["ArrowDown", 7]]).get(key);
  if (by !== undefined) {
    return startLocalOf(new Date(year, at - 1, date + by).getTime()).slice(0, 10);
  }
  const months = new Map([["PageUp", -1], ["PageDown", 1]]).get(key);
  if (months === undefined) {
    return null;
  }
  return monthDays(stepMonth(day.slice(0, 7), months), 1).days.slice(0, date).at(-1) ?? null;
}

/** R16: the day a week starts on in the region of `lang`, 1 for Monday to 7 for Sunday. */
export function weekStart(lang: string): number {
  // TypeScript's own types do not have it yet; older engines give it as a property, or not at all.
  type WeekInfo = { firstDay: number };
  const locale = new Intl.Locale(lang) as Intl.Locale & { getWeekInfo?: () => WeekInfo; weekInfo?: WeekInfo };
  return (locale.getWeekInfo?.() ?? locale.weekInfo)?.firstDay ?? 1;
}

/** R16: the days of `month` as `YYYY-MM-DD`, and how many days of its first week, which starts on `firstDay`
 * (`weekStart`), come before its first day. */
export function monthDays(month: string, firstDay: number): { lead: number; days: string[] } {
  const [year, at] = month.split("-").map(Number);
  const length = new Date(year, at, 0).getDate();
  return {
    lead: (new Date(year, at - 1, 1).getDay() - firstDay + 7) % 7,
    days: Array.from({ length }, (_, i) => `${month}-${two(i + 1)}`),
  };
}
