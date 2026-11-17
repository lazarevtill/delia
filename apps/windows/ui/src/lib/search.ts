// Spec: docs/specs/search.md
// The Notes page's search box and filters (R2): whether one is set, whether the query may run, and the notes the list
// shows for a search's hits.
import notesConfig from "../../../../../shared/config/notes.json" with { type: "json" };

/** What the user set: the query, the person ("" for anyone) and the first and last day ("" for none). */
export interface SearchFields {
  query: string;
  person: string;
  from: string;
  to: string;
}

/** One note that matched, with the first line a word was found in (R1). */
export interface Hit {
  id: string;
  snippet: { in: string; text: string } | null;
}

export const EMPTY: SearchFields = { query: "", person: "", from: "", to: "" };
export const SEARCH = notesConfig.search;

/** R2: whether the list is narrowed: a word in the box, a person or a day. */
export function active(fields: SearchFields): boolean {
  return fields.query.trim() !== "" || fields.person !== "" || fields.from !== "" || fields.to !== "";
}

/** R2: a query longer than `search.queryMaxChars` characters is not run. */
export function tooLong(query: string): boolean {
  return [...query].length > SEARCH.queryMaxChars;
}

/** R2: the notes of the list that matched, in the order of the hits, newest first, each with its snippet; a hit the
 * list no longer has is left out. */
export function shown<T extends { id: string }>(notes: readonly T[], hits: readonly Hit[]): (T & { snippet: string | null })[] {
  return hits.flatMap((hit) => {
    const note = notes.find((n) => n.id === hit.id);
    return note === undefined ? [] : [{ ...note, snippet: hit.snippet?.text ?? null }];
  });
}
