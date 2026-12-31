// What the Notes page and Home show of a note and the recorder (docs/specs/recording.md, docs/specs/note.md), and the
// shapes the shell's commands and events send.
import notesConfig from "../../../../../shared/config/notes.json" with { type: "json" };
import type { Line, NoteFile, NoteListItem, ProgressView, StatusView } from "./note-file.ts";
import type { Action, StepView } from "./setup.ts";
import { S } from "./strings.ts";
import recordingConfig from "../../../../../shared/config/recording.json" with { type: "json" };

/** Recording R34: how long a recording is quiet before it stops by itself. */
const QUIET_STOP_MINUTES: number = recordingConfig.live.quietStopMinutes;

/**
 * Note R21: the locale dates and times are written in: the system's regional format (`system`, the WebView's own
 * language) when it is in the UI language `ui`, as `en-GB` is in English, else the UI language's own.
 */
export function dateLocale(ui: string, system: string): string {
  return system.split("-")[0].toLowerCase() === ui.toLowerCase() ? system : ui;
}

/** Note R21: the locale of every date and time the window writes. */
export function windowDateLocale(): string {
  return dateLocale(S.appLanguage(), globalThis.navigator?.language ?? "");
}

// Note R21: one formatter per language and with or without the year, made once: the list draws every row again on
// each notes-changed.
const startFormats = new Map<string, Intl.DateTimeFormat>();

/** Note R21: a local start, `YYYY-MM-DD HH:MM` as the shell writes it, as its year and its time written as UTC, so
 * no time zone moves it; null for a start not of that form, or with no such day or time. */
function localStart(startLocal: string): { year: number; at: Date } | null {
  const parts = /^(\d{4})-(\d{2})-(\d{2}) (\d{2}):(\d{2})$/.exec(startLocal);
  if (parts === null) {
    return null;
  }
  const [year, month, day, hour, minute] = parts.slice(1).map(Number);
  const at = new Date(Date.UTC(year, month - 1, day, hour, minute));
  const real = at.getUTCFullYear() === year && at.getUTCMonth() === month - 1 && at.getUTCDate() === day;
  return real && hour <= 23 && minute <= 59 ? { year, at } : null;
}

/**
 * Note R21: a note's local start, `YYYY-MM-DD HH:MM` as the shell writes it, in the UI language: the month's short
 * name, the day, the hour and the minute, and the year only when it is not `now`'s. Read as written, never moved by
 * a time zone; a start not of that form, or with no such day or time, shows as it is.
 */
export function startText(startLocal: string, now: Date, lang: string = windowDateLocale()): string {
  const start = localStart(startLocal);
  if (start === null) {
    return startLocal;
  }
  const { year, at } = start;
  const withYear = year !== now.getFullYear();
  const key = `${lang} ${withYear}`;
  let format = startFormats.get(key);
  if (format === undefined) {
    format = new Intl.DateTimeFormat(lang, {
      month: "short",
      day: "numeric",
      hour: "numeric",
      minute: "2-digit",
      timeZone: "UTC",
      ...(withYear ? { year: "numeric" } : {}),
    });
    startFormats.set(key, format);
  }
  return format.format(at);
}

// Note R7: one formatter per language and kind of day header, made once, as the start's are.
const dayFormats = new Map<string, Intl.DateTimeFormat>();

/** Note R7: the header of a day, from its midnight written as UTC: Today, Yesterday, its weekday for the five days
 * before them, else its date in the UI language, with the year only when it is not `now`'s; a capital first. */
function dayLabel(day: Date, now: Date, lang: string): string {
  const ago = (Date.UTC(now.getFullYear(), now.getMonth(), now.getDate()) - day.getTime()) / 86_400_000;
  if (ago === 0) {
    return S.notesDayToday();
  }
  if (ago === 1) {
    return S.notesDayYesterday();
  }
  const kind = ago > 1 && ago < 7 ? "weekday" : day.getUTCFullYear() === now.getFullYear() ? "date" : "year";
  const key = `${lang} ${kind}`;
  let format = dayFormats.get(key);
  if (format === undefined) {
    const shape: Intl.DateTimeFormatOptions =
      kind === "weekday" ? { weekday: "long" } : { month: "long", day: "numeric", ...(kind === "year" ? { year: "numeric" } : {}) };
    format = new Intl.DateTimeFormat(lang, { ...shape, timeZone: "UTC" });
    dayFormats.set(key, format);
  }
  const text = format.format(day);
  return text.charAt(0).toLocaleUpperCase(lang) + text.slice(1);
}

/**
 * Note R7, R21: the list's notes under day headers, in the list's order: a header starts wherever a note's day is not
 * the day of the note before it, so a day can head two groups and no note ever moves. A note's day is the one its
 * local start names, never moved by a time zone, and today is `now`'s day on the computer's clock. A start not of
 * R21's form heads its notes as it is. Each group's key is its day and how many times the day has come, as JSON, so a
 * note added to a day keeps the group it joins and no start, however written, takes another group's key.
 */
export function byDay<T extends { startLocal: string }>(
  notes: readonly T[],
  now: Date,
  lang: string = windowDateLocale(),
): { key: string; label: string; notes: T[] }[] {
  const groups: { day: string; key: string; label: string; notes: T[] }[] = [];
  const seen = new Map<string, number>();
  for (const note of notes) {
    const start = localStart(note.startLocal);
    const day = start === null ? `?${note.startLocal}` : note.startLocal.slice(0, 10);
    const last = groups.at(-1);
    if (last?.day === day) {
      last.notes.push(note);
      continue;
    }
    const times = (seen.get(day) ?? 0) + 1;
    seen.set(day, times);
    const midnight = start && new Date(Date.UTC(start.year, start.at.getUTCMonth(), start.at.getUTCDate()));
    const label = midnight === null ? note.startLocal : dayLabel(midnight, now, lang);
    groups.push({ day, key: JSON.stringify([day, times]), label, notes: [note] });
  }
  return groups.map(({ key, label, notes }) => ({ key, label, notes }));
}

/** Note R7: a row's people: the first two names and how many more, as "+N"; empty with none. */
export function rowPeople(people: readonly string[]): string {
  if (people.length < 2) {
    return people[0] ?? "";
  }
  const [first, second] = people;
  return people.length === 2
    ? S.notesRowPeopleTwo(first, second)
    : S.notesRowPeopleMore(first, second, String(people.length - 2));
}

/** 75 → "1:15", 3725 → "1:02:05". */
export function clock(ms: number): string {
  const s = Math.max(0, Math.floor(ms / 1000));
  if (s >= 3600) {
    return `${Math.floor(s / 3600)}:${String(Math.floor(s / 60) % 60).padStart(2, "0")}:${String(s % 60).padStart(2, "0")}`;
  }
  return `${Math.floor(s / 60)}:${String(s % 60).padStart(2, "0")}`;
}

/** The call's length in whole minutes, rounded half-up as the Markdown export counts them; at least one. */
export function minutes(startMs: number, endMs: number | null): number {
  const end = endMs ?? startMs;
  return Math.max(1, Math.trunc((end - startMs + 30_000) / 60_000));
}

/** The newer of two recorder statuses: events and command answers can arrive in either order. */
/** Note R7: a length of `total` whole minutes as a row and the note say it, in hours and minutes from an hour on. */
export function lengthText(total: number): string {
  const [hours, rest] = [Math.floor(total / 60), total % 60];
  if (hours === 0) return S.notesLengthMinutes(String(total));
  return rest === 0 ? S.notesLengthHoursEven(String(hours)) : S.notesLengthHours(String(hours), String(rest));
}

export function newerStatus(current: StatusView, incoming: StatusView): StatusView {
  return current.seq > incoming.seq ? current : incoming;
}

/**
 * Asks of one kind whose answers can arrive in any order: each ask gives its answer only while no newer ask was made,
 * and `undefined` once one was, so an older answer that lands last never replaces a newer one.
 */
export function latest<T>(): (ask: () => Promise<T>) => Promise<T | undefined> {
  let asked = 0;
  return async (ask) => {
    const mine = ++asked;
    const answer = await ask();
    return mine === asked ? answer : undefined;
  };
}

/** Note R23: a note's warnings, one line each in source order, microphone first, then the computer's sound; a warning
 * both sources have is one line with both. */
export function noteWarnings(note: NoteFile): { code: string; kinds: string[] }[] {
  const order = ["microphone", "system"];
  const lines: { code: string; kinds: string[] }[] = [];
  for (const source of [...note.sources].sort((a, b) => order.indexOf(a.kind) - order.indexOf(b.kind))) {
    for (const code of source.warnings) {
      const line = lines.find((l) => l.code === code);
      if (line === undefined) {
        lines.push({ code, kinds: [source.kind] });
      } else if (!line.kinds.includes(source.kind)) {
        line.kinds.push(source.kind);
      }
    }
  }
  return lines;
}

/** Note R29: a place where the recording lost sound: its source, where on the timeline, and how much is missing. */
export interface Loss {
  source: string;
  startMs: number;
  lengthMs: number;
}

/** Note R29: the most places a source's line names. */
const LOSS_PLACES: number = recordingConfig.lossPlaces;

/** Note R29: one line per source that lost sound, with its longest places in the recording's order and how many shorter
 * ones it leaves out. */
export function lossLines(losses: readonly Loss[]): { source: string; places: Loss[]; more: number }[] {
  return ["microphone", "system"].flatMap((source) => {
    const all = losses.filter((loss) => loss.source === source);
    const longest = [...all].sort((a, b) => b.lengthMs - a.lengthMs).slice(0, LOSS_PLACES);
    const places = all.filter((loss) => longest.includes(loss));
    return places.length === 0 ? [] : [{ source, places, more: all.length - places.length }];
  });
}

/** Note R29: how much sound is missing, "2.3 sec", in minutes from one minute on. */
export function lossLength(ms: number, lang: string = windowDateLocale()): string {
  const [unit, value] = ms < 60_000 ? ["second", ms / 1000] : ["minute", ms / 60_000];
  return new Intl.NumberFormat(lang, { style: "unit", unit, unitDisplay: "short", maximumFractionDigits: 1 }).format(value);
}

/** Note R23, R29: the warnings a note shows: with its places known, `losses`, they say what "may be missing" guessed. */
export function shownWarnings(note: NoteFile, losses: readonly Loss[] | null): { code: string; kinds: string[] }[] {
  return noteWarnings(note).filter(({ code }) => losses === null || (code !== "interrupted" && code !== "overrun"));
}

/** A speaker's name; an unknown speaker is shown by its id. */
export function speakerName(note: NoteFile, id: string): string {
  return note.speakers.find((speaker) => speaker.id === id)?.name ?? id;
}

/** Note R14: the draft Record records into, when the note open is one; otherwise Record makes a new note. */
export function recordInto(note: NoteFile | null): string | null {
  return note?.status === "draft" ? note.id : null;
}

/** Note R7, search R3: what Notes shows instead of its list: `"first"` with no note at all (`notes`) once the list is
 * read (`loaded`), `"unmatched"` while the search, the filters or the collection (`searched`) leave none of them
 * (`listed`), else null, the list. */
export function emptyNotes(
  notes: number,
  listed: number,
  searched: boolean,
  loaded: boolean,
): "first" | "unmatched" | null {
  if (notes === 0) {
    return loaded ? "first" : null;
  }
  return searched && listed === 0 ? "unmatched" : null;
}

/** Note R9, shortcuts R7: whether Export, its button or Ctrl+E, can export the note shown. */
export function canExport(note: NoteFile | null): boolean {
  return note?.status === "ready";
}

/** Note R17: Move to Recycle Bin is offered for a note that neither records nor is being transcribed, on its page and
 * in its row's menu (R7). */
export function canTrash(note: { status: NoteFile["status"] } | null): boolean {
  return note !== null && note.status !== "recording" && note.status !== "processing";
}

/** Note R17: the note the page shows once `ids` are deleted, when the note shown (`shown`) is one of them: the next one
 * in `notes`, the list as it is shown at the click, not deleted with it, else the one before, else none; none too
 * when the note shown stays. */
export function afterTrash(notes: readonly { id: string }[], ids: readonly string[], shown: string | null): string | null {
  if (shown === null || !ids.includes(shown)) return null;
  const at = notes.findIndex((n) => n.id === shown);
  if (at < 0) return null;
  const removed = new Set(ids);
  for (let i = at + 1; i < notes.length; i++) {
    if (!removed.has(notes[i].id)) return notes[i].id;
  }
  for (let i = at - 1; i >= 0; i--) {
    if (!removed.has(notes[i].id)) return notes[i].id;
  }
  return null;
}

/** Note R7: the rows Shift chooses, from the first of `from` that is listed to `to`, in the list's order, both
 * included; `to` alone when none of `from` is listed, and none when `to` is not. */
export function rowsBetween(notes: readonly { id: string }[], from: readonly (string | null | undefined)[], to: string): string[] {
  const end = notes.findIndex((n) => n.id === to);
  const start = from.map((id) => notes.findIndex((n) => n.id === id)).find((at) => at >= 0) ?? -1;
  if (end < 0 || start < 0) {
    return end < 0 ? [] : [to];
  }
  return notes.slice(Math.min(start, end), Math.max(start, end) + 1).map((n) => n.id);
}

/** Note R7, R17: whether a key press on a row deletes: Delete alone, once however long it is held, as each repeat
 * would delete the row the focus moved to. */
export function deletesRow(keys: Pick<KeyboardEvent, "key" | "ctrlKey" | "shiftKey" | "altKey" | "metaKey" | "repeat">): boolean {
  const { key, ctrlKey, shiftKey, altKey, metaKey, repeat } = keys;
  return key === "Delete" && !ctrlKey && !shiftKey && !altKey && !metaKey && !repeat;
}

/** Note R7: the notes chosen after Ctrl on `id`, added or taken out; with none chosen yet and no choice under way
 * (`choosing`), the choice starts from the note shown (`shown`) when it is listed. */
export function toggleRow(
  notes: readonly { id: string }[],
  chosen: readonly string[],
  id: string,
  shown: string | null,
  choosing = false,
): string[] {
  const from = chosen.length === 0 && !choosing && notes.some((n) => n.id === shown) ? [shown as string] : chosen;
  return from.includes(id) ? from.filter((c) => c !== id) : [...from, id];
}

/** Setup R13: a draft opens with the cursor in My notes, so the user can type at once. */
export function startsInMyNotes(note: NoteFile): boolean {
  return note.status === "draft";
}

/** Note R23: the note page's tabs, in their order. */
export const NOTE_TABS = ["summary", "notes", "transcript"] as const;
export type NoteTab = (typeof NOTE_TABS)[number];

/** Note R23: the tabs a note in `status` shows: Summary only once it is ready, and a draft, with no transcript yet, My
 * notes alone. */
export function noteTabs(status: NoteFile["status"]): readonly NoteTab[] {
  if (status === "draft") {
    return ["notes"];
  }
  return status === "ready" ? NOTE_TABS : ["notes", "transcript"];
}

/** Note R23: the tab a note opens on: the one the user chose for it while the note shows it, else Transcript while it
 * records, for its live lines (recording R34), Summary once it is ready, else My notes, where a draft has the cursor
 * (setup R13). */
export function openTab(status: NoteFile["status"], chosen: NoteTab | undefined): NoteTab {
  if (chosen !== undefined && noteTabs(status).includes(chosen)) {
    return chosen;
  }
  return status === "recording" ? "transcript" : status === "ready" ? "summary" : "notes";
}

/** Note R23: the tab Left, Right, Home or End moves to from `current`, wrapping at the ends; null for any other key.
 * Note R7: a menu's item, with Up and Down as `[back, forth]`; from none of them, back goes to the last, forth to the
 * first. */
export function tabAfterKey<T>(
  key: string,
  tabs: readonly T[],
  current: T,
  [back, forth]: readonly [string, string] = ["ArrowLeft", "ArrowRight"],
): T | null {
  const at = tabs.indexOf(current);
  const to = new Map([[back, (at === -1 ? tabs.length : at) - 1], [forth, at + 1], ["Home", 0], ["End", tabs.length - 1]]).get(key);
  return to === undefined ? null : tabs[(to + tabs.length) % tabs.length];
}

/**
 * Recording R34: whether a scroller shows its bottom. The pixel of slack is the fractional scroll position a scaled
 * display leaves; a page that fits shows its bottom.
 */
export function atBottom(scrollTop: number, clientHeight: number, scrollHeight: number): boolean {
  return scrollHeight - clientHeight - scrollTop <= 1;
}

/** Recording R34: Jump to live shows on the note being recorded, with live lines, while the page is not at its bottom. */
export function jumpToLive(note: NoteFile | null, following: boolean): boolean {
  return note?.status === "recording" && note.lines.length > 0 && !following;
}

/**
 * Recording R34, R35: the live lines are a polite live region while the note records, so a screen reader reads each
 * line added; the final transcript that replaces them, a whole note at once, is not announced.
 */
export function liveLines(note: NoteFile): "polite" | undefined {
  return note.status === "recording" ? "polite" : undefined;
}

/** The attributes of a progress bar named `label`, at `now` of `max`, read out as `text`; with no `max`, indeterminate. */
export function progressbar(
  label: string,
  now: number,
  max: number,
  text: string,
): {
  role: "progressbar";
  "aria-label": string;
  "aria-valuemin": number;
  "aria-valuemax": number | undefined;
  "aria-valuenow": number | undefined;
  "aria-valuetext": string;
} {
  const known = max > 0;
  return {
    role: "progressbar",
    "aria-label": label,
    "aria-valuemin": 0,
    "aria-valuemax": known ? max : undefined,
    "aria-valuenow": known ? Math.min(Math.max(now, 0), max) : undefined,
    "aria-valuetext": text,
  };
}

/** The status label of a note. */
export function statusLabel(status: string): string {
  switch (status) {
    case "draft":
      return S.notesStatusDraft();
    case "recording":
      return S.notesStatusRecording();
    case "processing":
      return S.notesStatusProcessing();
    case "ready":
      return S.notesStatusReady();
    case "failed":
      return S.notesStatusFailed();
    default:
      return status;
  }
}

/**
 * What a note waiting for its engine shows (recording R30), from that engine's setup step: while the download is to
 * come, it waits; once the download failed or was skipped, its transcription is pending, with Retry download, which
 * is the step's own Retry or Run again.
 */
export function waitingView(step: StepView | undefined): { label: string; action: Action | null } {
  switch (step?.state) {
    case "failed":
      return { label: S.notesWaitingPending(), action: "retry" };
    case "skipped":
      return { label: S.notesWaitingPending(), action: "runAgain" };
    default:
      return { label: S.notesWaitingModel(), action: null };
  }
}

/** R30: what a note waiting for its engine shows, from that engine's setup step; null when it does not wait. */
export function waiting(
  note: NoteListItem | undefined,
  steps: readonly StepView[],
): { step: string; label: string; action: Action | null } | null {
  if (note?.status !== "processing" || note.waitingFor === null) {
    return null;
  }
  const step = note.waitingFor;
  return { step, ...waitingView(steps.find((s) => s.id === step)) };
}

/** Note R24: the runner's report when it is of `note`, being transcribed; null for another note's, one kept from a
 * run that ended, or a note that waits for its engine (recording R30). */
export function runningProgress(
  note: { id: string; status: string; waitingFor?: string | null } | null | undefined,
  progress: ProgressView | null,
): ProgressView | null {
  return note != null && note.status === "processing" && note.waitingFor == null && progress?.id === note.id
    ? progress
    : null;
}

/** Note R24: the header's bar of a note being transcribed, with its stage's words: a source's transcribed time of its
 * length, or, for a stage with nothing to count, a still, full bar. */
export function transcribeBar(progress: ProgressView): { text: string; value: number; max: number; still: boolean } {
  const { stage, doneMs, totalMs } = progress;
  const counts = (stage === "microphone" || stage === "system") && totalMs > 0;
  return {
    text: progressLabel(stage, doneMs, totalMs),
    value: counts ? Math.min(Math.max(doneMs, 0), totalMs) : 1,
    max: counts ? totalMs : 1,
    still: !counts,
  };
}

/** Note R24: a stage's words with no time, so a line that shows them changes only when the stage does. */
function stageLabel(stage: string): string {
  switch (stage) {
    case "microphone":
      return S.notesStageMicrophoneShort();
    case "system":
      return S.notesStageSystemShort();
    case "speakers":
      return S.notesStageSpeakers();
    case "paused":
      return S.notesStagePaused();
    default:
      return S.notesStageSaving();
  }
}

/** Note R22, R24: what a note is at: what it waits for (R30), else the stage it is transcribed at, else its status. */
function nowLabel(note: NoteListItem, steps: readonly StepView[], progress: ProgressView | null): string {
  const running = runningProgress(note, progress);
  return waiting(note, steps)?.label ?? (running !== null ? stageLabel(running.stage) : statusLabel(note.status));
}

/** Note R21, R22, R24: a row's line under its title in the list and Home's Recent notes: its start, its length and
 * what it is at, nothing for a ready note, as most are; a draft has no length. */
export function rowMeta(
  note: NoteListItem,
  steps: readonly StepView[],
  now: Date,
  progress: ProgressView | null = null,
): string {
  const start = startText(note.startLocal, now);
  if (note.status === "draft") {
    return S.notesMetaDraft(start, statusLabel(note.status));
  }
  const length = lengthText(minutes(note.startMs, note.endMs));
  return note.status === "ready"
    ? S.notesMeta(start, length)
    : S.notesMetaStatus(start, length, nowLabel(note, steps, progress));
}

/** Recording R46: the sidebar's button while a recording runs, its note and "Recording 12:04" or "Paused 12:04", on
 * every page but Notes showing that note (`shown`), which has its own controls; null otherwise. */
export function recordingElsewhere(
  status: StatusView,
  page: string,
  shown: string | null,
): { id: string; text: string } | null {
  const id = status.recording;
  if (id === null || (page === "notes" && shown === id)) {
    return null;
  }
  const time = clock(status.elapsedMs);
  return { id, text: status.paused ? S.trayPaused(time) : S.trayRecording(time) };
}

/** Note R24: the sidebar's line while notes are transcribed: the note transcribed now, else the first one listed, what
 * it is at and how many more wait; null while none is. It holds no time, so it changes only with a stage or a count. */
export function activity(
  notes: readonly NoteListItem[],
  progress: ProgressView | null,
  steps: readonly StepView[],
): { note: NoteListItem; text: string } | null {
  const busy = notes.filter((n) => n.status === "processing");
  const note = busy.find((n) => runningProgress(n, progress) !== null) ?? busy[0];
  if (note === undefined) {
    return null;
  }
  const text = nowLabel(note, steps, progress);
  return { note, text: busy.length > 1 ? S.notesActivityQueued(text, String(busy.length - 1)) : text };
}

/** Note R22: Home's Recent notes, the list's first `home.recentNotes`, as the list orders them (R7). */
export function recent<T>(notes: readonly T[]): T[] {
  return notes.slice(0, notesConfig.home.recentNotes);
}

/**
 * Recording R34: the note being recorded with the live lines told since, those it does not have yet, each after the
 * lines that start no later, as the shell puts them; any other note as it is.
 */
export function withLive(note: NoteFile, told: readonly Line[]): NoteFile {
  if (note.status !== "recording") {
    return note;
  }
  const known = new Set(note.lines.map((line) => line.id));
  const fresh = told.filter((line) => !known.has(line.id));
  if (fresh.length === 0) {
    return note;
  }
  const lines = [...note.lines];
  for (const line of fresh) {
    let at = lines.length;
    while (at > 0 && lines[at - 1].startMs > line.startMs) {
      at--;
    }
    lines.splice(at, 0, line);
  }
  return { ...note, lines };
}

/** Recording R36: the Pause of a recording, the Resume of a paused one, or null when nothing records. */
export function pauseAction(
  status: StatusView,
): { command: "notes_pause" | "notes_resume"; label: string; held: boolean } | null {
  if (status.recording === null) {
    return null;
  }
  // Recording R36: a Resume opening the devices shows Pause, held until they open; a Stop taken holds both.
  const held = status.saving === true || status.resuming === true;
  return status.paused && !status.resuming
    ? { command: "notes_resume", label: S.recordResume(), held }
    : { command: "notes_pause", label: S.recordPause(), held };
}

/**
 * Recording R36: whether Record or Stop waits: for the control's own action (`own`) and a Stop already taken; Record,
 * never Stop, also for another action of its page, as a clip being written (`page`).
 */
export function recordHeld(status: StatusView, own: boolean, page: boolean): boolean {
  return own || status.saving === true || (page && status.recording === null);
}

/** The line that names a source of the recorder. */
export function sourceLabel(kind: string): string {
  return kind === "microphone" ? S.recordSourceMicrophone() : S.recordSourceSystem();
}

/** The label of a warning, with its source in place of {0}. */
export function warningLabel(kind: string, code: string): string {
  const source = sourceLabel(kind);
  switch (code) {
    case "interrupted":
      return S.notesWarningInterrupted(source);
    case "disconnected":
      return S.notesWarningDisconnected(source);
    case "unavailable":
      return S.notesWarningUnavailable(source);
    case "overrun":
      return S.notesWarningOverrun(source);
    case "write-failed":
      return S.notesWarningWriteFailed(source);
    default:
      return `${source}: ${code}`;
  }
}

/** Note R23: the line of a note's warning, named by its source, or one sentence of its own for both sources. */
export function warningsLabel(code: string, kinds: readonly string[]): string {
  if (kinds.length === 1) {
    return warningLabel(kinds[0], code);
  }
  switch (code) {
    case "interrupted":
      return S.notesWarningBothInterrupted();
    case "disconnected":
      return S.notesWarningBothDisconnected();
    case "unavailable":
      return S.notesWarningBothUnavailable();
    case "overrun":
      return S.notesWarningBothOverrun();
    case "write-failed":
      return S.notesWarningBothWriteFailed();
    default:
      return kinds.map((kind) => warningLabel(kind, code)).join("; ");
  }
}

/** The label of a note's error. */
export function errorLabel(code: string, detail: string): string {
  switch (code) {
    case "audio-missing":
      return S.notesErrorAudioMissing();
    case "audio-unreadable":
      return S.notesErrorAudioUnreadable(detail);
    case "model-missing":
      return S.notesErrorModelMissing();
    case "decode-failed":
      return S.notesErrorDecodeFailed(detail);
    case "diarize-failed":
      return S.notesErrorDiarizeFailed(detail);
    case "save-failed":
      return S.notesErrorSaveFailed(detail);
    default:
      return S.errorUnexpected(code);
  }
}

/** The progress line of a note being transcribed. */
export function progressLabel(stage: string, doneMs: number, totalMs: number): string {
  const done = clock(doneMs);
  const total = clock(totalMs);
  switch (stage) {
    case "microphone":
      return S.notesStageMicrophone(done, total);
    case "system":
      return S.notesStageSystem(done, total);
    case "speakers":
      return S.notesStageSpeakers();
    case "paused":
      return S.notesStagePaused();
    default:
      return S.notesStageSaving();
  }
}

/** Note R25: the line of a note whose recording stopped by itself, "Stopped by itself: the call ended at 11:42", its end
 * in local hours and minutes, as the pill says it; null for a note that did not, has no end, or a reason this version
 * does not know. */
export function stoppedLine(reason: string | null, endMs: number | null): string | null {
  if (reason === "quiet") {
    return S.notesStoppedQuiet(String(QUIET_STOP_MINUTES));
  }
  if (reason !== "call-ended" || endMs === null) {
    return null;
  }
  const end = new Date(endMs);
  const two = (n: number) => String(n).padStart(2, "0");
  return S.notesStoppedCallEnded(`${two(end.getHours())}:${two(end.getMinutes())}`);
}
