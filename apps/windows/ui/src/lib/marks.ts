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

/** R2: each note's highlight saves, run in turn: `run` gives whether that save succeeded, and `ended` waits for every
 * save asked so far for the note, so the export reads what the page shows. */
export function markSaves(): {
  run: (id: string, save: () => Promise<unknown>) => Promise<boolean>;
  ended: (id: string) => Promise<void>;
} {
  const chains = new Map<string, Promise<boolean>>();
  return {
    run(id, save) {
      const result = (chains.get(id) ?? Promise.resolve(true)).then(() =>
        save().then(
          () => true,
          () => false,
        ),
      );
      chains.set(id, result);
      return result;
    },
    async ended(id) {
      await (chains.get(id) ?? Promise.resolve(true));
    },
  };
}

/** R2: the comments typed and not saved, by note and line, kept while the page shows another note or page. */
export const commentDrafts = new Map<string, string>();

export function draftKey(note: string, line: string): string {
  return `${note}/${line}`;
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
