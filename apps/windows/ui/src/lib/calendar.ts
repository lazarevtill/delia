// The calendar as the shell gives it (docs/specs/calendar.md R9): `calendar_get`, and `calendar-changed` to ask again.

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
