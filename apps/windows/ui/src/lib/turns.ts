// The transcript as it reads (docs/specs/note.md R28): each speaker's lines in a row as one turn, in paragraphs.
import config from "../../../../../shared/config/notes.json" with { type: "json" };

/** R28: how long a paragraph gets before a sentence's end ends it. */
export const PARAGRAPH_CHARS: number = config.paragraphChars;

/** A line of a turn, and whether a paragraph starts with it. */
export type TurnLine<T> = { line: T; starts: boolean };

/** A sentence's end, also inside a quote or a bracket. */
const ENDED = /[.!?…]["'”’»)\]]*$/u;

/** R28: `lines` as turns, each speaker's lines in a row. A paragraph ends with the line that ends a sentence once it has
 * `paragraphChars` characters, so a sentence the transcription cut into two lines reads on. */
export function turnsOf<T extends { speaker: string; text: string }>(
  lines: readonly T[],
  paragraphChars: number,
): { speaker: string; lines: TurnLine<T>[] }[] {
  const turns: { speaker: string; lines: TurnLine<T>[] }[] = [];
  let length = 0;
  for (const line of lines) {
    const turn = turns.at(-1);
    const before = turn?.lines.at(-1)?.line.text.trimEnd() ?? "";
    if (turn === undefined || turn.speaker !== line.speaker) {
      turns.push({ speaker: line.speaker, lines: [{ line, starts: true }] });
      length = 0;
    } else {
      const starts = length >= paragraphChars && ENDED.test(before);
      turn.lines.push({ line, starts });
      length = starts ? 0 : length;
    }
    length += line.text.length;
  }
  return turns;
}
