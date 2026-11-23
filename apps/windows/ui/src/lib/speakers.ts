// Speaker name suggestions (docs/specs/summary.md R23): the names the speakers follow-up's answer gives for the note's
// speaker labels, shown beside a speaker as "Ana Ruiz?" and applied only on a click (note R19).
import config from "../../../../../shared/config/summary.json" with { type: "json" };
import { automaticName } from "./edits.ts";
import type { Speaker } from "./note-file.ts";

/** R23: the longest name a suggestion may give (`speakerNameMaxChars`). */
export const NAME_MAX_CHARS: number = config.speakerNameMaxChars;
/** R23: the follow-up's id in `summary.json`'s answers. */
export const SPEAKERS_FOLLOW_UP = "speakers";

/** A note's speakers with the names Delia gives them by itself. */
export function labels(speakers: Speaker[]): SpeakerLabel[] {
  return speakers.map((s) => ({ id: s.id, name: s.name, automatic: automaticName(s), isMe: s.isMe }));
}

/** A note's speaker as the page shows it: its name now, and the one Delia gives it by itself. */
export interface SpeakerLabel {
  id: string;
  name: string;
  automatic: string;
  isMe: boolean;
}

// List marks before a line: "- ", "* ", "• " or "1. ".
const MARK = /^(?:[-*•]|\d+[.)])\s+/u;
// Bold, and the quotes a model may put around a part.
const WRAP = /^(?:\*\*|__|["'“”«»„‘’])+|(?:\*\*|__|["'“”«»„‘’])+$/gu;

function bare(part: string): string {
  return part.trim().replace(WRAP, "").trim();
}

/**
 * R23: by speaker id, the name each line `<label>: <name>` of `answer` suggests, the label matched, whatever its case,
 * against the automatic name of a speaker that still has it and is not the user's own; the first suggestion for a
 * speaker and for a name wins. A name that is empty, longer than `maxNameChars`, holds a question mark or is the label
 * itself suggests nothing.
 */
export function suggestedNames(answer: string, speakers: SpeakerLabel[], maxNameChars: number): Map<string, string> {
  const open = new Map(
    speakers
      .filter((s) => !s.isMe && s.name === s.automatic)
      .map((s) => [s.automatic.toLocaleLowerCase(), s.id] as const),
  );
  const found = new Map<string, string>();
  const named = new Set<string>();
  for (const raw of answer.split(/\r?\n/u)) {
    const line = raw.trim().replace(MARK, "");
    const colon = line.search(/[:：]/u);
    if (colon < 0) {
      continue;
    }
    const label = bare(line.slice(0, colon)).toLocaleLowerCase();
    const name = bare(bare(line.slice(colon + 1)).replace(/\.$/u, ""));
    const id = open.get(label);
    const key = name.toLocaleLowerCase();
    if (
      id === undefined ||
      found.has(id) ||
      named.has(key) ||
      name === "" ||
      [...name].length > maxNameChars ||
      name.includes("?") ||
      key === label
    ) {
      continue;
    }
    found.set(id, name);
    named.add(key);
  }
  return found;
}
