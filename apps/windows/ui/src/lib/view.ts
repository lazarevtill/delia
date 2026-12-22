// What the window shows, kept in its URL: the page in the hash, the selected note in the query (`?note=<id>`). The
// shell keeps the URL of a closed window and opens the next one at it (docs/platforms/windows.md).
import { progress } from "./setup.ts";
import type { StepView } from "./setup.ts";

// Meetings between Home and Notes (calendar R16).
export type Page = "home" | "meetings" | "notes" | "settings" | "setup";

const PAGES: Page[] = ["home", "meetings", "notes", "settings", "setup"];

/**
 * The sidebar's pages: Setup until setup completes, at launch or as its last step ends (setup R13); Settings keeps the
 * steps (R14). Before the window has the steps, Setup stays.
 */
export function sidebar(steps: StepView[], setupCompleteAtLaunch: boolean): Page[] {
  const complete = setupCompleteAtLaunch || (steps.length > 0 && progress(steps).complete);
  return complete ? PAGES.filter((page) => page !== "setup") : PAGES;
}

/** The page the hash names; Home when it names none. */
export function pageOf(url: URL): Page {
  return PAGES.find((page) => `#${page}` === url.hash) ?? "home";
}

/** The note the URL keeps selected, or null. */
export function noteOf(url: URL): string | null {
  return url.searchParams.get("note");
}

/** `url` with `note` selected, for `history.replaceState`; the page stays as it is. */
export function withNote(url: URL, note: string): string {
  const next = new URL(url);
  next.searchParams.set("note", note);
  return next.href;
}

/** `url` saying whether Notes shows its list alone, in a narrow window (note R7), so the shell's global Record makes a
 * new note instead of recording into a draft the list hides (`list=1`); for `history.replaceState`. */
export function withList(url: URL, list: boolean): string {
  const next = new URL(url);
  if (list) {
    next.searchParams.set("list", "1");
  } else {
    next.searchParams.delete("list");
  }
  return next.href;
}

/** Whether the URL shows Meetings as a calendar, not as its list (calendar R16). */
export function asCalendar(url: URL): boolean {
  return url.searchParams.has("calendar");
}

/** `url` with Meetings as a calendar or as its list (`calendar=1`), for `history.replaceState`. */
export function withCalendar(url: URL, calendar: boolean): string {
  const next = new URL(url);
  if (calendar) {
    next.searchParams.set("calendar", "1");
  } else {
    next.searchParams.delete("calendar");
  }
  return next.href;
}

/** After Back or Forward: `url` with the note still shown, for `history.replaceState`, or null when it names that note
 * already or none is shown. History changes the page, not the shown note, and a window made again opens at the URL. */
export function followingShown(url: URL, shown: string | null): string | null {
  return shown === null || noteOf(url) === shown ? null : withNote(url, shown);
}
