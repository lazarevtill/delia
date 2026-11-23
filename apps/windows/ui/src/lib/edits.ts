// Spec: docs/specs/note.md
// The user's changes on the note page (R18 to R20): each note's changes saved in turn, and the edits still being typed,
// which a close, an export and Re-transcribe end first, as Enter would.
import { markSaves } from "./marks.ts";

/** Each note's changes, saved in turn as highlights are (marks R2): the export and the close wait for them, and `watch`
 * tells the page how each ended, also a page opened after the one that asked. */
export const editQueue = markSaves();

/** The edits still being typed, each with what ends it as Enter would. */
export const openEdits = new Map<string, () => void>();

/** Ends every edit still being typed, as Enter would, so its save is queued before anything waits for the queue. */
export function endOpenEdits(): void {
  for (const end of [...openEdits.values()]) {
    end();
  }
}

/** An edit being typed, open in `openEdits` under `key`: `end` saves what `typed` gives once, as Enter, a blur or a close
 * does; `cancel` drops it, as Esc does; after either, both do nothing. `save` names its own note, so an edit ended after
 * the page went on to another note saves to the note it was typed in. */
export function openEdit(
  key: string,
  typed: () => string,
  save: (text: string) => void,
): { end: () => void; cancel: () => void } {
  let open = true;
  const close = () => {
    open = false;
    if (openEdits.get(key) === end) {
      openEdits.delete(key);
    }
  };
  function end() {
    if (open) {
      close();
      save(typed());
    }
  }
  openEdits.set(key, end);
  return {
    end,
    cancel() {
      if (open) {
        close();
      }
    },
  };
}

/** R18: the title to save from what was typed, without its leading and trailing whitespace; null, keeping the title,
 * when that is blank or the title it had. */
export function titleToSave(typed: string, before: string): string | null {
  const title = typed.trim();
  return title === "" || title === before ? null : title;
}
