// The My notes autosave of the note page (docs/specs/note.md R12): each note's text not saved yet, saved a while after
// the first change, one save at a time.
import { SvelteMap } from "svelte/reactivity";
import config from "../../../../../shared/config/notes.json" with { type: "json" };

/** How long after the first change not saved yet My notes are saved. */
export const SAVE_AFTER_MS: number = config.myNotesSaveMs;

export interface Drafts {
  /** What an editor opening on a note shows: its text not saved yet, else `saved`. */
  text(id: string, saved: string): string;
  /** A change typed into a note's editor; it is saved `delayMs` after the first change not saved yet. */
  edit(id: string, text: string): void;
  /** Saves a note's text not saved yet now, as when its editor loses focus, opens or closes. */
  flush(id: string): Promise<void>;
  /** Saves every note's text not saved yet now, as when the window closes; resolves once each save was tried. */
  flushAll(): Promise<void>;
  /** Saves a note's text not saved yet now, after any save queued before it, as before an export; resolves whether
   * nothing is left unsaved. */
  saved(id: string): Promise<boolean>;
  /** Tells the open editor of a note how each save went: null when saved, else why not. Returns the unwatch. */
  watch(id: string, listener: (error: string | null) => void): () => void;
}

/** The drafts of every note, kept here and not in an editor, so a text whose save failed outlives its editor; a page
 * that reads `text` follows each change typed (note R27's Copy). */
export function drafts(save: (id: string, text: string) => Promise<void>, delayMs: number): Drafts {
  const unsaved = new SvelteMap<string, string>();
  // The text each note's last save wrote, so `text` gives it until the page's read of the note catches up. Only this
  // editor writes My notes, so it is the note's text from then on.
  const written = new SvelteMap<string, string>();
  const timers = new Map<string, ReturnType<typeof setTimeout>>();
  const listeners = new Map<string, (error: string | null) => void>();
  let queue = Promise.resolve();

  function flush(id: string): Promise<void> {
    clearTimeout(timers.get(id));
    timers.delete(id);
    // Each save waits for the one before, so an older text never lands after a newer one.
    queue = queue.then(async () => {
      const text = unsaved.get(id);
      if (text === undefined) {
        return;
      }
      let error: string | null = null;
      try {
        await save(id, text);
        written.set(id, text);
        if (unsaved.get(id) === text) {
          unsaved.delete(id);
        }
      } catch (e) {
        error = String(e); // kept for the next change, focus loss or switch; no timer tries again
      }
      listeners.get(id)?.(error);
    });
    return queue;
  }

  return {
    text: (id, saved) => unsaved.get(id) ?? written.get(id) ?? saved,
    edit(id, text) {
      unsaved.set(id, text);
      if (!timers.has(id)) {
        timers.set(
          id,
          setTimeout(() => void flush(id), delayMs),
        );
      }
    },
    flush,
    flushAll() {
      for (const id of unsaved.keys()) {
        void flush(id);
      }
      return queue; // the last save queued: the saves run one after another
    },
    async saved(id) {
      await flush(id);
      return !unsaved.has(id);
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
