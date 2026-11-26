// Settings' Theme and Language (docs/specs/setup.md R24). In a list "" is Windows' own, which the shell keeps as none.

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

/** Whether a key on Language's closed list would pick another language at once, and make the page again at each step:
 * such a key opens the list instead, where only Enter or a click picks (WCAG 3.2.2). Alt, Ctrl and the Windows key keep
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
