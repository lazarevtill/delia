// Spec: docs/specs/fillers.md
// Filler words taken out of a transcript line as the note page shows it (R1), as the export takes them out
// (`delia_core::fillers`).
import config from "../../../../../shared/config/fillers.json" with { type: "json" };

export const FILLERS: string[] = config.words;

const ALNUM = /[\p{Alphabetic}\p{Number}]/u;

/** The closing quote or bracket of each opening one. */
const PAIRS: Record<string, string> = {
  "(": ")",
  "[": "]",
  "{": "}",
  '"': '"',
  "'": "'",
  "«": "»",
  "“": "”",
  "‘": "’",
};
const CLOSING = Object.values(PAIRS);

/** The word with its punctuation at either end set apart: [before, core, after]. */
function split(word: string): [string, string, string] {
  // Most words have no punctuation. A surrogate at either end takes the code point path below.
  if (ALNUM.test(word[0]) && ALNUM.test(word[word.length - 1])) return ["", word, ""];
  const chars = [...word];
  let start = 0;
  let end = chars.length;
  while (start < end && !ALNUM.test(chars[start])) start++;
  while (end > start && !ALNUM.test(chars[end - 1])) end--;
  return [chars.slice(0, start).join(""), chars.slice(start, end).join(""), chars.slice(end).join("")];
}

function capitalized(word: string): string {
  const chars = [...word];
  const at = chars.findIndex((c) => /\p{Alphabetic}/u.test(c));
  if (at >= 0) {
    chars[at] = chars[at].toUpperCase();
  }
  return chars.join("");
}

/** R1: `text` without the words of `fillers`, the words left joined by single spaces, a line with no filler as it is; a filler's sentence end goes to
 * the word before it, in place of a comma, colon or semicolon there, and so does its punctuation from its first
 * closing quote or bracket on; one that opened the line gives its capital to the first word left, and its opening
 * punctuation to the next word left; a pair around the filler alone goes with it. */
export function withoutFillers(text: string, fillers: readonly string[] = FILLERS): string {
  const kept: string[] = [];
  let capital = false;
  let any = false;
  // A filler's opening punctuation, as a quote or a bracket, goes to the next word left.
  let opening = "";
  // Match Rust split_whitespace and Swift's scalar properties. JavaScript \s omits U+0085 and adds U+FEFF.
  for (const word of text.match(/\P{White_Space}+/gu) ?? []) {
    const [before, core, after] = split(word);
    // A word in capitals of two letters or more is an abbreviation, as "ER", never a filler.
    if (core === "" || !fillers.includes(core.toLowerCase()) || ([...core].length > 1 && !/\p{Lowercase}/u.test(core))) {
      const whole = opening + word;
      opening = "";
      kept.push(capital && kept.length === 0 ? capitalized(whole) : whole);
      capital = false;
      continue;
    }
    any = true;
    if (kept.length === 0 && /^\p{Uppercase}/u.test(core)) {
      capital = true;
    }
    // The tail up to its first closing quote or bracket is the filler's own; from it on, the text around it.
    const tail = [...after];
    const at = tail.findIndex((c) => CLOSING.includes(c));
    const own = at < 0 ? tail : tail.slice(0, at);
    const close = at < 0 ? [] : tail.slice(at);
    const open = [...opening, ...before];
    // A pair around fillers alone goes with them.
    while (open.length > 0 && close.length > 0 && PAIRS[open[open.length - 1]] === close[0]) {
      open.pop();
      close.shift();
    }
    opening = open.join("");
    if (kept.length === 0) {
      continue;
    }
    let last = kept[kept.length - 1];
    const end = own.filter((c) => ".!?…".includes(c)).join("");
    // A word that already ends its sentence, inside its closing quotes or brackets too, keeps its own end; else the
    // end goes after them, in place of a comma, colon or semicolon before them.
    const chars = [...last];
    let body = chars.length;
    while (body > 0 && CLOSING.includes(chars[body - 1])) body--;
    const inner = chars.slice(0, body).join("");
    if (end !== "" && !/[.!?…]$/u.test(inner)) {
      last = inner.replace(/[,;:]+$/u, "") + chars.slice(body).join("") + end;
    }
    // A comma never comes before a closing bracket; a closing quote keeps the one before it.
    if (")]}".includes(close[0] ?? "x")) {
      last = last.replace(/[,;:]+$/u, "");
    }
    kept[kept.length - 1] = last + close.join("");
  }
  return any ? kept.join(" ") : text;
}
