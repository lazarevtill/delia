// Spec: docs/specs/marks.md
// A note's highlights as `notes_marks` gives them (R1 to R3): the mark of a line, by its id and start, and the
// highlights in the transcript's order.

export type Mark = { line: string; startMs: number; comment: string | null };
export type MarksView = { marks: Mark[]; newer: boolean };

export const NO_MARKS: MarksView = { marks: [], newer: false };

/** R2: the mark of `line`, by its id and its start, so a line re-transcribed under the same id is not taken for it. */
export function markOf(marks: readonly Mark[], line: { id: string; startMs: number }): Mark | null {
  return marks.find((m) => m.line === line.id && m.startMs === line.startMs) ?? null;
}

/** R2: each note's highlight saves, run in turn: `run` gives whether that save succeeded, `ended` waits for every
 * save asked so far for the note, so the export reads what the page shows, `flushAll` for every note's, and `watch`
 * tells a page how each save ended, null when saved, else why not, also one opened after the page that asked for it. */
export function markSaves(): {
  run: (id: string, save: () => Promise<unknown>) => Promise<boolean>;
  ended: (id: string) => Promise<void>;
  flushAll: () => Promise<void>;
  watch: (listener: (id: string, error: string | null) => void) => () => void;
} {
  const chains = new Map<string, Promise<boolean>>();
  const listeners = new Set<(id: string, error: string | null) => void>();
  const tell = (id: string, error: string | null) => listeners.forEach((listener) => listener(id, error));
  return {
    run(id, save) {
      const result = (chains.get(id) ?? Promise.resolve(true)).then(() =>
        save().then(
          () => (tell(id, null), true),
          (e: unknown) => (tell(id, String(e)), false),
        ),
      );
      chains.set(id, result);
      return result;
    },
    async ended(id) {
      await (chains.get(id) ?? Promise.resolve(true));
    },
    async flushAll() {
      await Promise.all(chains.values());
    },
    watch(listener) {
      listeners.add(listener);
      return () => listeners.delete(listener);
    },
  };
}

/** R2: the window's one queue, so saves keep their order and the export and the close wait for them while another
 * page is shown. */
export const markQueue = markSaves();

/** R2: the comments typed and not saved, by note and line, kept while the page shows another note or page. */
export const commentDrafts = new Map<string, string>();

/** R2: the comments of the highlights taken off while the window lives, apart from the drafts, whose saves clear them:
 * a line highlighted again gets its comment back. */
export const takenOff = new Map<string, string>();

/** R2: a comment draft's key: its note and its line, by id and start, as a mark's line is. */
export function draftKey(note: string, line: { id: string; startMs: number }): string {
  return `${note}/${line.id}/${line.startMs}`;
}

/** R2: after `sent` is saved as the line's comment, its draft goes, unless a newer one was typed meanwhile, on this
 * page or one opened since; whether none is left comes back. */
export function dropSaved(note: string, line: { id: string; startMs: number }, sent: string | null): boolean {
  const key = draftKey(note, line);
  const now = commentDrafts.get(key);
  if (now !== undefined && now !== sent) {
    return false;
  }
  commentDrafts.delete(key);
  return true;
}

/** R3: the lines highlighted, in the transcript's order, each with its mark; a mark of a line gone is left out. */
export function highlights<T extends { id: string; startMs: number }>(
  lines: readonly T[],
  marks: readonly Mark[],
): { line: T; mark: Mark }[] {
  return lines.flatMap((line) => {
    const mark = markOf(marks, line);
    return mark === null ? [] : [{ line, mark }];
  });
}
