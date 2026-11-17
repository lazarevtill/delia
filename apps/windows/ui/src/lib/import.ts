// Spec: docs/specs/import.md
// Where the imports are (R5), as `import_get` and the `import-changed` event give it.

export type ImportView = { importing: string | null; waiting: number; error: string | null };

export const NO_IMPORT: ImportView = { importing: null, waiting: 0, error: null };

/** R5: the line under Import while files are imported: the file under way, then how many wait after it; none when
 * nothing is imported. */
export function importStatus(
  view: ImportView,
  labels: { importing: (name: string) => string; waiting: (count: string) => string },
): string | null {
  if (view.importing === null) {
    return null;
  }
  const line = labels.importing(view.importing);
  return view.waiting > 0 ? `${line} ${labels.waiting(String(view.waiting))}` : line;
}

/** R5: the view the page keeps: what it heard last, never an older read that answers after it. */
export function newerView(current: ImportView, heardSince: boolean, read: ImportView): ImportView {
  return heardSince ? current : read;
}
