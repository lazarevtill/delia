// What is typed in a Settings form and not saved, kept while the window lives, as leaving Settings unmakes the page
// (docs/specs/summary.md R19, vocabulary.md R1). A save can end after its page was left, also under a page opened since.

/** One form's draft. `keep` holds what a page left holds unsaved, `take` gives it to the page that shows next, and
 * `saved` tells what a save that ended wrote: a draft of exactly that goes, a newer one stays, and the page shown now
 * hears it, to close a form that holds the same. */
export function keptForm<T>() {
  let held: T | null = null;
  let shown: ((written: T) => void) | null = null;
  return {
    keep(typed: T | null): void {
      held = typed;
    },
    take(): T | null {
      const typed = held;
      held = null;
      return typed;
    },
    saved(written: T): void {
      if (sameForm(held, written)) {
        held = null;
      }
      shown?.(written);
    },
    /** The page shown from now on; what it gives back lets go of it, unless another took its place since. */
    shownOn(hears: (written: T) => void): () => void {
      shown = hears;
      return () => {
        if (shown === hears) {
          shown = null;
        }
      };
    },
  };
}

/** Whether two forms hold the same. */
export function sameForm(a: unknown, b: unknown): boolean {
  return JSON.stringify(a) === JSON.stringify(b);
}
