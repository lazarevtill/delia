// Spec: docs/specs/summary.md
// R16: the summary and follow-up answers shown from a safe Markdown subset. The text is read into blocks and runs that
// the page renders as elements, never as HTML, so nothing an engine writes can run in the window or open by itself.

/** A run of text inside a block. */
export type Run = { text: string; strong: boolean; em: boolean; code: boolean; literal?: true };

/** One block of the answer. */
export type Block =
  | { kind: "heading"; level: 1 | 2 | 3; runs: Run[] }
  | { kind: "paragraph"; runs: Run[] }
  | { kind: "list"; ordered: boolean; items: Item[] };

/** A list item; `task` is null for a plain item, else whether its box is ticked. */
export type Item = { runs: Run[]; task: boolean | null };

// `s`: a line or paragraph separator inside a line's text is text, as the shell reads it when it ticks a task (R18).
const HEADING = /^(#{1,6})\s+(.*)$/s;
const BULLET = /^\s*[-*+]\s+(.*)$/s;
const NUMBERED = /^\s*\d+[.)]\s+(.*)$/s;
const TASK = /^\[( |x|X)\]\s+(.*)$/s;

/** R16: the level a heading of `level` in `shown` takes under the page's heading of level `under`: the answer's own
 * levels in order, its highest one level down, so none is skipped, and at most 6. */
export function headingLevel(shown: readonly Block[], level: number, under: number): number {
  let levels = answerLevels.get(shown);
  if (levels === undefined) {
    levels = [...new Set(shown.flatMap((b) => (b.kind === "heading" ? [b.level] : [])))].sort((a, b) => a - b);
    answerLevels.set(shown, levels);
  }
  return Math.min(6, under + 1 + Math.max(0, levels.indexOf(level as 1 | 2 | 3)));
}

// The answer's own heading levels, worked out once per answer: an answer has a heading per line at most, and each asks.
const answerLevels = new WeakMap<readonly Block[], number[]>();

/** R16: the blocks of `text`: headings (deeper ones shown as the third level), lists, task lists and paragraphs. */
export function blocks(text: string): Block[] {
  const out: Block[] = [];
  let paragraph: string[] = [];
  const flush = () => {
    if (paragraph.length > 0) {
      out.push({ kind: "paragraph", runs: runs(paragraph.join(" ")) });
      paragraph = [];
    }
  };
  for (const raw of text.replace(/\r\n?/g, "\n").split("\n")) {
    const line = raw.trimEnd();
    if (line.trim() === "") {
      flush();
      continue;
    }
    const heading = HEADING.exec(line.trimStart());
    if (heading) {
      flush();
      const level = Math.min(heading[1].length, 3) as 1 | 2 | 3;
      out.push({ kind: "heading", level, runs: runs(heading[2].replace(/\s+#+\s*$/, "")) });
      continue;
    }
    const bullet = BULLET.exec(line);
    const numbered = bullet ? null : NUMBERED.exec(line);
    if (bullet || numbered) {
      flush();
      const ordered = numbered !== null;
      const body = (bullet ?? numbered)![1];
      const task = TASK.exec(body);
      const item: Item = task ? { runs: runs(task[2]), task: task[1] !== " " } : { runs: runs(body), task: null };
      const last = out[out.length - 1];
      if (last?.kind === "list" && last.ordered === ordered) {
        last.items.push(item);
      } else {
        out.push({ kind: "list", ordered, items: [item] });
      }
      continue;
    }
    paragraph.push(line.trim());
  }
  flush();
  return out;
}

/** Locate code spans and literal links before reading formatting. Index the closing parentheses once, so
 * nested addresses and many incomplete links still take a single scan. */
function literals(text: string) {
  const held: { start: number; end: number; code: boolean }[] = [];
  const closes = new Map<number, number>();
  if (text.includes("](")) {
    const stack: number[] = [];
    for (const paren of text.matchAll(/[()]/g)) {
      if (paren[0] === "(") stack.push(paren.index);
      else if (stack.length) closes.set(stack.pop()!, paren.index);
    }
  }
  const span = /`([^`]+)`|\[[^[\]]*\]\(/g;
  for (let match; (match = span.exec(text)); ) {
    const code = match[1] !== undefined;
    if (!code) {
      const end = closes.get(span.lastIndex - 1);
      if (end === undefined) {
        // An unclosed link is ordinary text. Its label may still contain a code span.
        span.lastIndex = match.index + 1;
        continue;
      }
      span.lastIndex = end + 1;
    }
    held.push({ start: match.index, end: span.lastIndex, code });
  }
  return held;
}

/** R16: read emphasis around code and links, never inside them. The mask preserves UTF-16 offsets. */
export function runs(text: string): Run[] {
  const held = literals(text);
  let at = 0;
  const pieces: string[] = [];
  for (const { start, end } of held) {
    pieces.push(text.slice(at, start), "\uFFFC".repeat(end - start));
    at = end;
  }
  pieces.push(text.slice(at));
  const out: Run[] = [];
  let next = 0;
  function push(start: number, end: number, strong = false, em = false) {
    const plain = (to: number) => {
      if (to > start) out.push({ text: text.slice(start, to), strong, em, code: false });
    };
    while (next < held.length && held[next].start < end) {
      const span = held[next++];
      plain(span.start);
      if (span.code) out.push({ text: text.slice(span.start + 1, span.end - 1), strong, em, code: true });
      else out.push({ text: text.slice(span.start, span.end), strong, em, code: false, literal: true });
      start = span.end;
    }
    plain(end);
  }
  const pattern = /\*\*([^*]+)\*\*|\*([^*\s][^*]*)\*|(?<![\w])_([^_\s][^_]*)_(?![\w])/g;
  at = 0;
  for (const match of pieces.join("").matchAll(pattern)) {
    push(at, match.index);
    const strong = match[1] !== undefined;
    const width = strong ? 2 : 1;
    at = match.index + match[0].length;
    push(match.index + width, at - width, strong, !strong);
  }
  push(at, text.length);
  return out;
}

/** R18: the ticks of an answer's tasks, in the order of its text: the order in which the shell counts them when one is
 * ticked. */
export function tasks(text: string): boolean[] {
  return blocks(text).flatMap((block) =>
    block.kind === "list" ? block.items.flatMap((item) => (item.task === null ? [] : [item.task])) : [],
  );
}
