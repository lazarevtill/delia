// Spec: docs/specs/collections.md
// The user's collections as `collections_get` gives them (R1 to R5): a note's collection, the list a collection
// filter leaves, and the template a note's collection gives its summary.

export type Rule = { kind: "title" | "person"; text: string };
export type Collection = { id: string; name: string; template: string | null; rules: Rule[] };
export type CollectionsView = { collections: Collection[]; notes: Record<string, string | null>; newer: boolean };

export const NO_COLLECTIONS: CollectionsView = { collections: [], notes: {}, newer: false };

/** R5: a list selection is one change. Capture the ids before a save can change the filtered list. */
export function moveSelection(notes: readonly { id: string }[], collection: string | null) {
  return { kind: "moveMany", notes: notes.map((note) => note.id), collection };
}

/** R5: the collection note `id` is in, when it is in one that is there. */
export function collectionOf(view: CollectionsView, id: string): Collection | null {
  const at = view.notes[id];
  return view.collections.find((c) => c.id === at) ?? null;
}

/** R5: the notes the list shows with the collection `filter` chosen, "" for every note. */
export function inCollection<T extends { id: string }>(notes: readonly T[], view: CollectionsView, filter: string): T[] {
  return filter === "" ? [...notes] : notes.filter((n) => collectionOf(view, n.id)?.id === filter);
}

/** R5: how many of `notes`, the notes the window lists, each collection holds, for the sidebar; each note read once. */
export function counts(notes: readonly { id: string }[], view: CollectionsView): Record<string, number> {
  const counted = new Map(view.collections.map((c) => [c.id, 0]));
  for (const note of notes) {
    const at = view.notes[note.id];
    if (at != null && counted.has(at)) {
      counted.set(at, counted.get(at)! + 1);
    }
  }
  return Object.fromEntries(counted);
}

/** R4: the template the summary of note `id` starts at before one is saved: its collection's, if it names one. */
export function collectionTemplate(view: CollectionsView | null, id: string): string | null {
  return view === null ? null : (collectionOf(view, id)?.template ?? null);
}

/** R1: what a field shows after the collections are read again: what was typed and not saved stays, and a field
 * unchanged since the last read takes what is saved now. */
export function keptDraft<T>(draft: T | undefined, savedBefore: T | undefined, savedNow: T): T {
  return draft !== undefined && JSON.stringify(draft) !== JSON.stringify(savedBefore) ? draft : savedNow;
}

/** R5: a filter that names a collection no longer there shows every note again. */
export function keptFilter(view: CollectionsView, filter: string): string {
  return view.collections.some((c) => c.id === filter) ? filter : "";
}
