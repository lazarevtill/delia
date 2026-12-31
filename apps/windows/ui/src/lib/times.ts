// Spec: docs/specs/summary.md
// The transcript times in a summary or an answer (R22): `(m:ss)` and `(h:mm:ss)` as the transcript writes them, and the
// line each one shows.

type Moment = { time: string; ms: number; listed?: true };
export type TimePart = { text: string } | Moment;

const GROUP = /\(([^()]*)\)/g;
// An explicit AM or PM (including Spanish a. m. or p. m.) identifies a wall clock, including both ends of a range.
const WALL_CLOCK = /[0-9]:[0-9]{2}\s*[ap]\.?\s*m\b/i;
const CLOCK = /(?<![0-9:])(?:([0-9]+):)?([0-9]{1,3}):([0-9]{2})(?![0-9:])/g;

/** R22: a time on its own takes its enclosing parentheses. In a list or a range only the clocks become buttons. */
export function splitTimes(text: string): TimePart[] {
  if (!text.includes("(")) return [{ text }];
  const parts: TimePart[] = [];
  let at = 0;
  for (const group of text.matchAll(GROUP)) {
    const inside = group[1];
    if (WALL_CLOCK.test(inside)) continue;
    let from = group.index;
    for (const match of inside.matchAll(CLOCK)) {
      const [time, h, m, sec] = match;
      const hours = Number(h ?? 0);
      const minutes = Number(m);
      const seconds = Number(sec);
      const ms = ((hours * 60 + minutes) * 60 + seconds) * 1000;
      if (seconds > 59 || (h !== undefined && minutes > 59) || !Number.isSafeInteger(ms)) continue;
      if (from === group.index && from > at) parts.push({ text: text.slice(at, from) });
      at = group.index + group[0].length;
      if (time === inside) {
        parts.push({ time, ms });
        from = at;
      } else {
        const start = group.index + 1 + match.index;
        parts.push({ text: text.slice(from, start) }, { time, ms, listed: true });
        from = start + time.length;
      }
    }
    if (from < at) parts.push({ text: text.slice(from, at) });
  }
  if (at < text.length || parts.length === 0) parts.push({ text: text.slice(at) });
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
