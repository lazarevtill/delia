// Delete with an Undo notice (docs/specs/note.md R17): the notes leave the list at once and go to the Recycle Bin only
// when the notice ends; Undo, or a close of the window before then, moves nothing.
import config from "../../../../../shared/config/notes.json" with { type: "json" };

/** R17: how long the notice shows, from `shared/config/notes.json`. */
export const UNDO_MS = config.deleteUndoMs;

/** What the window shows of its deletes. */
export type DeletesView = {
  /** The notes out of the list: the notice's, and those moved since. */
  hidden: ReadonlySet<string>;
  /** The notes of the notice shown, in the order deleted; null while no notice shows. */
  notice: readonly string[] | null;
  /** The last move that failed, its note back in the list, until Close or the next delete. */
  failed: { id: string; text: string } | null;
};

/**
 * R17: the window's deletes. `remove` shows a notice for the notes not deleted yet, ending the one before at once; its
 * end, after `ms`, moves each note in turn with `trash`, and a move that fails puts its note back. `undo` ends it with
 * nothing moved and runs the `back` its delete gave. `hold` keeps it while the pointer or the focus is on it, its whole
 * time starting again on release. `drop`, when the window's close begins, ends it with nothing moved and refuses every
 * later delete. The one timer (`start`, which gives its cancel) runs only while a notice shows. `changed` hears each
 * new view.
 */
export function deletes(options: {
  ms: number;
  trash: (id: string) => Promise<unknown>;
  start: (run: () => void, ms: number) => () => void;
  changed: (view: DeletesView) => void;
}) {
  const hidden = new Set<string>();
  let notice: { ids: string[]; back: () => void } | null = null;
  let failed: DeletesView["failed"] = null;
  let cancel: (() => void) | null = null;
  let held = false;
  let dropped = false;

  const tell = () => options.changed({ hidden: new Set(hidden), notice: notice?.ids ?? null, failed });
  const stop = () => {
    cancel?.();
    cancel = null;
  };
  const time = () => {
    stop();
    if (notice !== null && !held) {
      cancel = options.start(end, options.ms);
    }
  };
  /** Takes the notice off and gives its notes and way back; none when no notice shows. */
  const take = () => {
    stop();
    const taken = notice;
    notice = null;
    return taken;
  };

  async function end() {
    const ids = take()?.ids ?? [];
    tell();
    for (const id of ids) {
      try {
        await options.trash(id);
      } catch (e) {
        hidden.delete(id);
        failed = { id, text: String(e) };
        tell();
      }
    }
  }

  return {
    remove(ids: readonly string[], back: () => void = () => {}) {
      const fresh = ids.filter((id) => !hidden.has(id));
      if (dropped || fresh.length === 0) {
        return;
      }
      if (notice !== null) {
        void end();
      }
      fresh.forEach((id) => hidden.add(id));
      notice = { ids: fresh, back };
      failed = null;
      time();
      tell();
    },
    /** The notes put back, or none when no notice shows. */
    undo(): string[] {
      const taken = take();
      if (taken === null) {
        return [];
      }
      taken.ids.forEach((id) => hidden.delete(id));
      tell();
      taken.back();
      return taken.ids;
    },
    hold(on: boolean) {
      if (on !== held) {
        held = on;
        time();
      }
    },
    drop() {
      dropped = true;
      take()?.ids.forEach((id) => hidden.delete(id));
      tell();
    },
    dismiss() {
      failed = null;
      tell();
    },
  };
}
