// Spec: docs/specs/people.md
// R3: the people of a call as the note page edits them, before the shell takes the list by R1's rules and saves it.
import config from "../../../../../shared/config/people.json" with { type: "json" };

/** The limits of a meeting file (`shared/config/people.json`). */
export const LIMITS: { maxAttendees: number; maxNameChars: number; maxAgendaChars: number } = config;

export interface Added {
  people: string[];
  /** Why the name was refused: longer than `maxNameChars`, or past `maxAttendees`. */
  error: "tooLong" | "tooMany" | null;
}

/** R3: `people` with `name` added, without its leading and trailing whitespace; a blank name or one already there,
 * ignoring case, adds nothing. */
export function addPerson(people: string[], name: string): Added {
  const trimmed = name.trim();
  if (trimmed === "" || people.some((p) => p.toLowerCase() === trimmed.toLowerCase())) {
    return { people, error: null };
  }
  if ([...trimmed].length > LIMITS.maxNameChars) {
    return { people, error: "tooLong" };
  }
  if (people.length >= LIMITS.maxAttendees) {
    return { people, error: "tooMany" };
  }
  return { people: [...people, trimmed], error: null };
}

/** R3: `people` without the one at `index`. */
export function removePerson(people: string[], index: number): string[] {
  return people.filter((_, i) => i !== index);
}
