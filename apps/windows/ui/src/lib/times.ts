// Spec: docs/specs/summary.md
// The transcript times in a summary or an answer (R22): `(m:ss)` and `(h:mm:ss)` as the transcript writes them, and the
// line each one shows.

export type TimePart = { text: string } | { time: string; ms: number };

const TIME = /\((?:(\d{1,2}):)?(\d{1,3}):(\d{2})\)/g;

/** R22: `text` split into its plain text and its times, each a time when its seconds, and with hours its minutes, are
 * under 60. */
export function splitTimes(text: string): TimePart[] {
  const parts: TimePart[] = [];
  let at = 0;
  for (const match of text.matchAll(TIME)) {
    const [whole, h, m, sec] = match;
    const hours = h === undefined ? 0 : Number(h);
    const minutes = Number(m);
    const seconds = Number(sec);
    if (seconds > 59 || (h !== undefined && minutes > 59)) {
      continue;
    }
    const start = match.index ?? 0;
    if (start > at) {
      parts.push({ text: text.slice(at, start) });
    }
    parts.push({ time: whole.slice(1, -1), ms: ((hours * 60 + minutes) * 60 + seconds) * 1000 });
    at = start + whole.length;
  }
  if (at < text.length || parts.length === 0) {
    parts.push({ text: text.slice(at) });
  }
  return parts;
}

/** R22: the line a time shows: the last line that started by the end of that second, else the first. */
export function lineForTime<T extends { id: string; startMs: number }>(lines: readonly T[], ms: number): T | null {
  let found: T | null = lines[0] ?? null;
  for (const line of lines) {
    if (line.startMs < ms + 1000) {
      found = line;
    }
  }
  return found;
}
