// Speaker name suggestions (docs/specs/summary.md R23): the names the speakers follow-up's answer gives for the note's
// speaker labels, shown beside a speaker as "Ana Ruiz?" and applied only on a click (note R19).
import config from "../../../../../shared/config/summary.json" with { type: "json" };
import { automaticName } from "./edits.ts";
import type { Speaker } from "./note-file.ts";
import { each } from "./strings.ts";

/** R23: the longest name a suggestion may give (`speakerNameMaxChars`). */
export const NAME_MAX_CHARS: number = config.speakerNameMaxChars;
/** R23: the follow-up's id in `summary.json`'s answers. */
export const SPEAKERS_FOLLOW_UP = "speakers";

/** A note's speakers with the names Delia gives them by itself, in every language. */
export function labels(speakers: Speaker[]): SpeakerLabel[] {
  return speakers.map((s) => ({ id: s.id, name: s.name, automatic: each(() => automaticName(s)), isMe: s.isMe }));
}

/** A note's speaker as the page shows it: its name now, and the ones Delia gives it by itself, one per language, as a
 * note keeps the name Delia gave in the language Delia showed then (docs/specs/setup.md R24). */
export interface SpeakerLabel {
  id: string;
  name: string;
  automatic: string[];
  isMe: boolean;
}

/** R23: the speaker still has a name Delia gave it, in any language. */
export function unnamed(speaker: SpeakerLabel): boolean {
  return speaker.automatic.includes(speaker.name);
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
 * against a speaker's automatic names, for a speaker that still has one and is not the user's own. The first suggestion
 * for a speaker and for a name wins, also when that speaker has been named since, so giving one never frees its name
 * for another; a name a speaker of the note has now, Me's and an automatic one included, is taken. A name that is empty, longer than `maxNameChars`, holds a
 * question mark or is the label itself suggests nothing.
 */
export function suggestedNames(answer: string, speakers: SpeakerLabel[], maxNameChars: number): Map<string, string> {
  const byLabel = new Map(
    speakers.filter((s) => !s.isMe).flatMap((s) => s.automatic.map((name) => [name.toLocaleLowerCase(), s] as const)),
  );
  const found = new Map<string, string>();
  const claimed = new Set<string>();
  // Every name a speaker has now, Me's and the automatic ones too, so no click makes two speakers share a name.
  const taken = new Set(speakers.map((s) => s.name.toLocaleLowerCase()));
  for (const raw of answer.split(/\r?\n/u)) {
    const line = raw.trim().replace(MARK, "");
    const colon = line.search(/[:：]/u);
    if (colon < 0) {
      continue;
    }
    const label = bare(line.slice(0, colon)).toLocaleLowerCase();
    const name = bare(bare(line.slice(colon + 1)).replace(/\.$/u, ""));
    const speaker = byLabel.get(label);
    const key = name.toLocaleLowerCase();
    if (speaker === undefined || claimed.has(speaker.id) || name === "" || [...name].length > maxNameChars) {
      continue;
    }
    if (name.includes("?") || key === label) {
      continue;
    }
    claimed.add(speaker.id);
    // The speaker named since took this name with a click: it stays taken, and nobody else gets it.
    if (taken.has(key) && speaker.name.toLocaleLowerCase() !== key) {
      continue;
    }
    taken.add(key);
    if (unnamed(speaker)) {
      found.set(speaker.id, name);
    }
  }
  return found;
}
