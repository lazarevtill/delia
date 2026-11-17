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

export interface PeopleSaves {
  /** The note's newest list not saved yet, which a page opening on it shows; undefined when there is none. */
  pending(id: string): string[] | undefined;
  /** Saves the note's list after every change queued before it, of any note; rejects when this save fails. */
  change(id: string, list: string[]): Promise<void>;
  /** Resolves once every change queued is saved or failed, as when the window closes. */
  flushAll(): Promise<void>;
  /** Waits for the note's changes queued; resolves whether the last of them was saved, true when none was made. */
  saved(id: string): Promise<boolean>;
  /** Tells the page open on a note how each of its saves ended: null when saved, else why not. Returns the unwatch. */
  watch(id: string, listener: (error: string | null) => void): () => void;
}

/** R3: every note's people changes, kept here and not in a page, so a change outlives the page that made it, a page
 * opening meanwhile shows it, and the window's close waits for it. The saves run one after another, in the order made. */
export function peopleSaves(save: (id: string, list: string[]) => Promise<unknown>): PeopleSaves {
  const pending = new Map<string, { list: string[]; turn: number }>();
  const listeners = new Map<string, (error: string | null) => void>();
  // The notes whose last save failed.
  const failed = new Set<string>();
  let queue: Promise<unknown> = Promise.resolve();
  let turns = 0;
  return {
    pending: (id) => pending.get(id)?.list,
    change(id, list) {
      const turn = ++turns;
      pending.set(id, { list, turn });
      const ended = (error: string | null) => {
        if (pending.get(id)?.turn === turn) {
          pending.delete(id);
          if (error === null) {
            failed.delete(id);
          } else {
            failed.add(id);
          }
        }
        listeners.get(id)?.(error);
      };
      const run = queue
        .catch(() => {})
        .then(() => save(id, list))
        .then(
          () => ended(null),
          (e) => {
            ended(String(e));
            throw e;
          },
        );
      queue = run;
      return run.then(() => {});
    },
    flushAll: () => queue.then(
      () => {},
      () => {},
    ),
    async saved(id) {
      await queue.then(
        () => {},
        () => {},
      );
      return !failed.has(id);
    },
    watch(id, listener) {
      listeners.set(id, listener);
      return () => {
        if (listeners.get(id) === listener) {
          listeners.delete(id);
        }
      };
    },
  };
}
