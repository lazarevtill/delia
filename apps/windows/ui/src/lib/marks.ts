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
