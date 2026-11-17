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
  connected: boolean;
  signingIn: boolean;
  disconnecting: boolean;
  events: EventView[];
  error: string | null;
};
