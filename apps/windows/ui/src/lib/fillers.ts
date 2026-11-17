// Spec: docs/specs/fillers.md
// Filler words taken out of a transcript line as the note page shows it (R1), as the export takes them out
// (`delia_core::fillers`).
import config from "../../../../../shared/config/fillers.json" with { type: "json" };

export const FILLERS: string[] = config.words;

const ALNUM = /[\p{L}\p{N}]/u;

/** The word with its punctuation at either end set apart: [before, core, after]. */
function split(word: string): [string, string, string] {
  const chars = [...word];
  let start = 0;
  let end = chars.length;
  while (start < end && !ALNUM.test(chars[start])) start++;
  while (end > start && !ALNUM.test(chars[end - 1])) end--;
  return [chars.slice(0, start).join(""), chars.slice(start, end).join(""), chars.slice(end).join("")];
}

function capitalized(word: string): string {
  const chars = [...word];
  const at = chars.findIndex((c) => /\p{L}/u.test(c));
  if (at >= 0) {
    chars[at] = chars[at].toUpperCase();
  }
  return chars.join("");
}

/** R1: `text` without the words of `fillers`, the words left joined by single spaces, a line with no filler as it is; a filler's sentence end goes to
 * the word before it, in place of a comma, colon or semicolon there, and one that opened the line gives its capital to
 * the first word left. */
export function withoutFillers(text: string, fillers: readonly string[] = FILLERS): string {
  const kept: string[] = [];
  let capital = false;
  let any = false;
  // A filler's opening punctuation, as a quote or a bracket, goes to the next word left.
  let opening = "";
  for (const word of text.split(/\s+/u).filter((w) => w !== "")) {
    const [before, core, after] = split(word);
    // A word in capitals of two letters or more is an abbreviation, as "ER", never a filler.
    const abbreviation = [...core].length > 1 && core === core.toUpperCase() && core !== core.toLowerCase();
    if (core === "" || abbreviation || !fillers.includes(core.toLowerCase())) {
      const whole = opening + word;
      opening = "";
      kept.push(capital && kept.length === 0 ? capitalized(whole) : whole);
      capital = false;
      continue;
    }
    opening += before;
    any = true;
    if (kept.length === 0 && /^\p{Lu}/u.test(core)) {
      capital = true;
    }
    const end = [...after].filter((c) => ".!?…".includes(c)).join("");
    // A word that already ends its sentence keeps its own end.
    if (kept.length > 0 && end !== "" && !/[.!?…]$/u.test(kept[kept.length - 1])) {
      kept[kept.length - 1] = kept[kept.length - 1].replace(/[,;:]+$/u, "") + end;
    }
  }
  return any ? kept.join(" ") : text;
}
