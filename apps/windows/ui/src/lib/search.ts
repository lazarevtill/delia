// Spec: docs/specs/search.md
// The Notes page's search box and filters (R2): whether one is set, whether the query may run, and the notes the list
// shows for a search's hits; the sidebar's results and whether its text reads as a question (R3).
import notesConfig from "../../../../../shared/config/notes.json" with { type: "json" };

/** What the user set: the query, the person ("" for anyone) and the first and last day ("" for none). */
export interface SearchFields {
  query: string;
  person: string;
  from: string;
  to: string;
}

/** One note that matched, with the first line a word was found in (R1) and its place in the sidebar (R3): 0 when its
 * title holds a word, 1 when one of its people or its collection's name does, else 2. */
export interface Hit {
  id: string;
  rank: number;
  snippet: { in: string; text: string } | null;
}

export const EMPTY: SearchFields = { query: "", person: "", from: "", to: "" };
export const SEARCH = notesConfig.search;

/** R2: whether the list is narrowed: a word in the box, a person or a day. */
export function active(fields: SearchFields): boolean {
  return fields.query.trim() !== "" || fields.person !== "" || fields.from !== "" || fields.to !== "";
}

/** R3: how many filters are set, for Filters' name: the person, the collection and each day; the box is no filter. */
export function filtersSet(fields: SearchFields, collection: string): number {
  return [fields.person, collection, fields.from, fields.to].filter((value) => value !== "").length;
}

/** R2: a query longer than `search.queryMaxChars` characters is not run. */
export function tooLong(query: string): boolean {
  return [...query].length > SEARCH.queryMaxChars;
}

/** R2: the notes of the list that matched, in the order of the hits, newest first, each with its snippet; a hit the
 * list no longer has is left out; at most `limit`. Each note of the list is read once, however many hits there are. */
export function shown<T extends { id: string }>(
  notes: readonly T[],
  hits: readonly Hit[],
  limit = Infinity,
): (T & { snippet: string | null })[] {
  const byId = new Map(notes.map((note) => [note.id, note]));
  const listed: (T & { snippet: string | null })[] = [];
  for (const hit of hits) {
    if (listed.length === limit) {
      break;
    }
    const note = byId.get(hit.id);
    if (note !== undefined) {
      listed.push({ ...note, snippet: hit.snippet?.text ?? null });
    }
  }
  return listed;
}

/** R2: a name as the search compares it, as the shell's `fold`: trimmed, in lower case, with ё read as е. */
export function foldName(name: string): string {
  return name.trim().toLowerCase().replaceAll("ё", "е");
}

/** R2: the person picked once the person list is read again: the list's spelling of the same person, or none when
 * the person is no longer in any call. */
export function reconcilePerson(person: string, people: readonly string[]): string {
  if (person === "") {
    return "";
  }
  return people.find((p) => foldName(p) === foldName(person)) ?? "";
}

/** R3: the sidebar's results: the hits the list still has, title matches first, then people and the collection, then
 * the rest, each group newest first as the hits come, at most `search.flyoutResults`; a title's snippet is left out. */
export function ranked<T extends { id: string }>(notes: readonly T[], hits: readonly Hit[]): (T & { snippet: string | null })[] {
  const byRank = [...hits].sort((a, b) => a.rank - b.rank); // stable: each rank keeps the newest first
  return shown(
    notes,
    byRank.map((hit) => (hit.snippet?.in === "title" ? { ...hit, snippet: null } : hit)),
    SEARCH.flyoutResults,
  );
}

/** R3: where the flyout offers Ask about this: first when the words are marked as a question, ending with ? or ？ or
 * starting with ¿; last, after the notes, when only their first word makes them one, being one of
 * `search.questionWords` folded as a name is with more words after it, so Enter still opens the top note; else
 * nowhere. A text of nothing but these marks is no question. */
export function askPlace(text: string): "first" | "last" | null {
  const words = text.trim().split(/\s+/);
  if (words.join("").replace(/[?？¿]/g, "") === "") {
    return null;
  }
  if (/[?？]$/.test(words.at(-1)!) || words[0].startsWith("¿")) {
    return "first";
  }
  return words.length > 1 && SEARCH.questionWords.includes(foldName(words[0])) ? "last" : null;
}

export type FlyoutOption<T> = { kind: "ask" } | { kind: "note"; note: T & { snippet: string | null } };

/** R3: the flyout's options for the words `text`: the notes, `ranked`, only of an answer for these very words, so an
 * older one never shows nor opens, and Ask about this where `askPlace` puts it. */
export function flyoutOptions<T extends { id: string }>(
  text: string,
  notes: readonly T[],
  found: { query: string; hits: readonly Hit[] } | null,
): FlyoutOption<T>[] {
  const listed = found?.query === text ? ranked(notes, found.hits).map((note) => ({ kind: "note" as const, note })) : [];
  const place = askPlace(text);
  return place === "first" ? [{ kind: "ask" }, ...listed] : place === "last" ? [...listed, { kind: "ask" }] : listed;
}
