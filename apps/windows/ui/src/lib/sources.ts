// Spec: docs/specs/ask.md
// R8: the sources of an answer across calls: each `[n]` the engine ends a sentence with, n one of the calls the question
// carried, is a link to that call, and to the first time of that sentence when it gives one (summary R22).

import { blocks, type Run } from "./markdown.ts";
import { splitTimes } from "./times.ts";

type Source = { call: number; time: string | null; ms: number | null };
export type SourcePart = { text: string } | Source;
export type CitedRun = Run & { source?: Source };

const MARK = /\[\s*(\d+(?:\s*,\s*\d+)*)\s*\]/g;
// A sentence ends at a full stop, a question or an exclamation mark followed by white space.
const END = /[.!?]\s/g;

/** R8: `text` split into its plain text and its marks, each number of a mark from 1 to `calls` a source. */
export function splitSources(text: string, calls: number): SourcePart[] {
  return splitRun(text, calls, []);
}

/** One block of the answer. Formatting can split a sentence, so carry the preceding text up to its next mark. */
export function citedRuns(runs: Run[], calls?: number): CitedRun[] {
  if (calls === undefined) return runs;
  const before: string[] = [];
  return runs.flatMap((run) => {
    if (run.code || run.literal) {
      before.push("\uFFFC");
      return [run];
    }
    return splitRun(run.text, calls, before).map((part) =>
      "call" in part ? { ...run, text: String(part.call), source: part } : { ...run, text: part.text },
    );
  });
}

function splitRun(text: string, calls: number, before: string[]): SourcePart[] {
  const parts: SourcePart[] = [];
  let at = 0;
  for (const match of text.matchAll(MARK)) {
    const numbers = match[1].split(",").map((n) => Number(n.trim()));
    if (!numbers.every((n) => n >= 1 && n <= calls)) {
      continue;
    }
    const start = match.index;
    if (start > at) {
      parts.push({ text: text.slice(at, start) });
    }
    // Only a mark of one call takes a time: a sentence of several calls does not say whose moment it is.
    before.push(text.slice(at, start));
    const time = numbers.length === 1 ? firstTime(before.join("")) : null;
    before.length = 0;
    for (const call of numbers) {
      parts.push({ call, time: time?.time ?? null, ms: time?.ms ?? null });
    }
    at = start + match[0].length;
  }
  if (at < text.length || parts.length === 0) {
    before.push(text.slice(at));
    parts.push({ text: text.slice(at) });
  }
  return parts;
}

/** R8: the first time of the sentence `before` ends with: back to the last sentence end that has text after it. */
function firstTime(before: string): { time: string; ms: number } | null {
  const sentence = before.replace(/[\s.!?]+$/, "");
  let start = 0;
  for (const end of sentence.matchAll(END)) {
    start = end.index + end[0].length;
  }
  return splitTimes(sentence.slice(start)).find((part) => "time" in part) ?? null;
}

/** R8: whether the answer shows a source: a mark in its text, a code span's text being no mark. */
export function cites(text: string, calls: number): boolean {
  const shown = (runs: Run[]) =>
    runs.some((run) => !run.code && !run.literal && splitSources(run.text, calls).some((part) => "call" in part));
  return blocks(text).some((block) =>
    block.kind === "list" ? block.items.some((item) => shown(item.runs)) : shown(block.runs),
  );
}
