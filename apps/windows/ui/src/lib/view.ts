// What the window shows, kept in its URL: the page in the hash, the selected note in the query (`?note=<id>`). The
// shell keeps the URL of a closed window and opens the next one at it (docs/platforms/windows.md).
import { progress } from "./setup.ts";
import type { StepView } from "./setup.ts";

export type Page = "home" | "notes" | "settings" | "setup";

const PAGES: Page[] = ["home", "notes", "settings", "setup"];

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

/** After Back or Forward: `url` with the note still shown, for `history.replaceState`, or null when it names that note
 * already or none is shown. History changes the page, not the shown note, and a window made again opens at the URL. */
export function followingShown(url: URL, shown: string | null): string | null {
  return shown === null || noteOf(url) === shown ? null : withNote(url, shown);
}
