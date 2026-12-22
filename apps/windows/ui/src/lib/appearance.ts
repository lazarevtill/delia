// Settings' Theme and Language (docs/specs/setup.md R24). In a list "" is Windows' own, which the shell keeps as none.
import { pillSwitch } from "./pill.ts";

/** What the shell saves for a list's choice: none for Windows' own. */
export function toShell(chosen: string): string | null {
  return chosen === "" ? null : chosen;
}

/** The list's choice for what the shell saved. */
export function fromShell(saved: string | null): string {
  return saved ?? "";
}

// The keys that move a closed list's choice at once in WebView2, firing `change` at each.
const MOVES = new Set(["ArrowUp", "ArrowDown", "ArrowLeft", "ArrowRight", "Home", "End", "PageUp", "PageDown"]);

/** Whether a key on a closed list that saves its choice at once would pick another: such a key opens the list instead, where only Enter or a click picks (WCAG 3.2.2). Alt, Ctrl and the Windows key keep
 * their own meaning. */
export function opensList(event: {
  key: string;
  altKey: boolean;
  ctrlKey: boolean;
  metaKey: boolean;
  isComposing: boolean;
}): boolean {
  if (event.altKey || event.ctrlKey || event.metaKey || event.isComposing) {
    return false;
  }
  return MOVES.has(event.key) || [...event.key].length === 1;
}

/** `opensList` as a list's `onkeydown`, for each list whose choice acts at once: a language makes the page again, the
 * audio's limits delete audio for good, and an engine starts taking the calls. */
export function openOnKey(event: KeyboardEvent & { currentTarget: HTMLSelectElement }): void {
  if (!opensList(event)) {
    return;
  }
  if (typeof event.currentTarget.showPicker === "function") {
    event.preventDefault();
    event.currentTarget.showPicker();
  } else if (event.key !== " ") {
    event.preventDefault(); // an older WebKitGTK cannot open it from here: Space, which opens it there, is left to it
  }
}

/** What a Settings page shows of a list: its choice, and why a change failed. */
export interface ListShown {
  show: (chosen: string) => void;
  fail: (error: string) => void;
}

/** A Settings list's saves in the order picked (`pillSwitch`), which outlive the page a new language makes again: the
 * page shown hears them, as a pick made on it may follow one still saving from the page before. `read` and `save`
 * speak the shell's none for Windows' own; `failed` hears every failure the page shown is told. */
export function listSaved(
  read: () => Promise<string | null>,
  save: (chosen: string | null) => Promise<unknown>,
  failed: () => void = () => {},
) {
  let page: ListShown | null = null;
  const saved = pillSwitch<string>(
    () => read().then(fromShell),
    (chosen) => save(toShell(chosen)),
    (chosen) => page?.show(chosen),
    (error) => {
      failed();
      page?.fail(error);
    },
  );
  return {
    ...saved,
    /** The page shown from now on; what it gives back lets go of it, unless another page took its place since. */
    shownOn(shown: ListShown): () => void {
      page = shown;
      return () => {
        if (page === shown) {
          page = null;
        }
      };
    },
  };
}
