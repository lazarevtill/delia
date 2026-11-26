// Find in the transcript (docs/specs/note.md R26): where the find bar's text is in the lines' shown words, which match
// is current, and the pieces a line's words are shown in, its matches marked.

/** A match: in the line `line`, which starts at `startMs`, its shown words from `start` to `end`, in UTF-16 offsets. */
export interface Match {
  line: string;
  startMs: number;
  start: number;
  end: number;
}

/** A line's match as it is shown, the current one marked apart. */
export interface Range {
  start: number;
  end: number;
  current: boolean;
}

/** Each character as `fold` reads it, kept once worked out: a transcript has few distinct characters. */
const folds = new Map<string, string>();

/**
 * R26: text as find compares it, each character lowered and stripped of its combining marks after its canonical
 * decomposition, so É finds e, ñ finds n and ё finds е, as search R1 reads it, but й stays й, as R1 keeps it apart
 * from и; `from` holds, for each code unit of `folded`, the offset in `text` of the character it came from, and then
 * `text`'s length.
 */
function fold(text: string): { folded: string; from: number[] } {
  let folded = "";
  const from: number[] = [];
  let at = 0;
  const chars = Array.from(text);
  for (let i = 0; i < chars.length; i++) {
    const char = chars[i];
    // A decomposed й (и and a combining breve) is й too, so the breve is not stripped from it.
    if ((char === "и" || char === "И") && chars[i + 1] === "̆") {
      folded += "й";
      from.push(at);
      at += chars[i].length + chars[i + 1].length;
      i++;
      continue;
    }
    let part = folds.get(char);
    if (part === undefined) {
      const lower = char.toLowerCase();
      part = lower === "й" ? lower : lower.normalize("NFD").replace(/\p{M}/gu, "");
      folds.set(char, part);
    }
    folded += part;
    for (let k = 0; k < part.length; k++) {
      from.push(at);
    }
    at += char.length;
  }
  from.push(at);
  return { folded, from };
}

/** R26: where `query`, without its leading and trailing white space, is in `text`, as `fold` compares them: left to
 * right, none overlapping; none for a query with nothing to find. */
export function findIn(text: string, query: string): { start: number; end: number }[] {
  const wanted = fold(query.trim()).folded;
  if (wanted === "") {
    return [];
  }
  const { folded, from } = fold(text);
  const found: { start: number; end: number }[] = [];
  for (let at = folded.indexOf(wanted); at !== -1; at = folded.indexOf(wanted, at + wanted.length)) {
    const start = from[at];
    // Up to the next character that folds to something, so the accents after a letter stay with it; a match that ends
    // inside a character, as inside a decomposed syllable, takes the whole character.
    const last = from[at + wanted.length - 1];
    const end = Math.max(from[at + wanted.length], last + String.fromCodePoint(text.codePointAt(last) ?? 0).length);
    if (start >= (found.at(-1)?.end ?? 0)) {
      found.push({ start, end });
    }
  }
  return found;
}

/** R26: the matches of `query` in the lines, in their order, each line's `text` the words the transcript shows. */
export function matches(lines: readonly { id: string; startMs: number; text: string }[], query: string): Match[] {
  if (query.trim() === "") {
    return [];
  }
  return lines.flatMap((line) => findIn(line.text, query).map((r) => ({ line: line.id, startMs: line.startMs, ...r })));
}

/**
 * R26: the index of the current match in `found`: the one it was, by its line and place, as lines arrive or change;
 * when that is gone, as when the final transcript replaces the live lines, the first from its line's start and place
 * on, else the last; the first for a new query, and -1 with no match.
 */
export function currentIndex(found: readonly Match[], current: Match | null): number {
  if (found.length === 0) {
    return -1;
  }
  if (current === null) {
    return 0;
  }
  const same = found.findIndex((m) => m.line === current.line && m.start === current.start);
  if (same !== -1) {
    return same;
  }
  const after = found.findIndex(
    (m) => m.startMs > current.startMs || (m.startMs === current.startMs && m.start >= current.start),
  );
  return after === -1 ? found.length - 1 : after;
}

/** R26: the match to keep as current once the matches are found again: the one `currentIndex` picks, so the first match
 * to arrive while there was none stays current as more arrive; `current` as it is when there is no match. */
export function follow(found: readonly Match[], current: Match | null): Match | null {
  return found[currentIndex(found, current)] ?? current;
}

/** R26: the match Next (1) or Previous (-1) goes to from `at` of `count`, wrapping at the ends. */
export function step(at: number, count: number, by: 1 | -1): number {
  return (at + by + count) % count;
}

/** R26: each line's matches, by line id, the one at `current` marked as current. */
export function ranges(found: readonly Match[], current: number): Map<string, Range[]> {
  const byLine = new Map<string, Range[]>();
  found.forEach((m, i) => {
    const range = { start: m.start, end: m.end, current: i === current };
    const line = byLine.get(m.line);
    if (line === undefined) {
      byLine.set(m.line, [range]);
    } else {
      line.push(range);
    }
  });
  return byLine;
}

/** R26: a line's words cut at its matches: the text between them as it is, each match marked, the current one apart. */
export function pieces(text: string, found: readonly Range[]): { text: string; mark: null | "match" | "current" }[] {
  const out: { text: string; mark: null | "match" | "current" }[] = [];
  let at = 0;
  for (const r of found) {
    if (r.start > at) {
      out.push({ text: text.slice(at, r.start), mark: null });
    }
    out.push({ text: text.slice(r.start, r.end), mark: r.current ? "current" : "match" });
    at = r.end;
  }
  if (at < text.length || out.length === 0) {
    out.push({ text: text.slice(at), mark: null });
  }
  return out;
}
