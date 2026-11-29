// The keyboard shortcuts (docs/specs/shortcuts.md): the window's own (R7, R8) and what the Settings recorder makes of
// a key press (R1, R5). Keys are Windows virtual keys, the `keyCode` WebView2 reports, as RegisterHotKey reads them:
// a letter is the same key on a Latin and a Cyrillic layout, and stays the letter on AZERTY or QWERTZ.

/** The parts of a key press the shortcuts read: a KeyboardEvent, or a fixture's case. */
export type Keys = Pick<KeyboardEvent, "keyCode" | "ctrlKey" | "altKey" | "shiftKey" | "metaKey" | "repeat" | "isComposing">;

/** R7, R8: the window's shortcuts: the key of each, its text for `title`, and its name for `aria-keyshortcuts`. */
export const WINDOW = {
  record: { keyCode: 82, text: "Ctrl+R", aria: "Control+R" },
  export: { keyCode: 69, text: "Ctrl+E", aria: "Control+E" },
  find: { keyCode: 70, text: "Ctrl+F", aria: "Control+F" },
  settings: { keyCode: 188, text: "Ctrl+,", aria: "Control+," },
  search: { keyCode: 75, text: "Ctrl+K", aria: "Control+K" },
  newNote: { keyCode: 78, text: "Ctrl+N", aria: "Control+N" },
} as const;

export type WindowCommand = keyof typeof WINDOW;

const COMMANDS = Object.keys(WINDOW) as WindowCommand[];

/**
 * R7: the window command of a key press: Ctrl and one of its keys with no other modifier, so AltGr, which Windows
 * reports as Ctrl and Alt, keeps typing its letters; never for auto-repeat or while an input method composes.
 */
export function windowCommand(keys: Keys): WindowCommand | null {
  if (!keys.ctrlKey || keys.altKey || keys.shiftKey || keys.metaKey || keys.repeat || keys.isComposing) {
    return null;
  }
  return COMMANDS.find((command) => WINDOW[command].keyCode === keys.keyCode) ?? null;
}

/**
 * R7: the window shortcut a key press belongs to, its repeats included: WebView2 never gets these keys, so a held
 * Ctrl+R never reloads the page, while `windowCommand` runs the command once. Not with Alt (AltGr), nor while an
 * input method composes.
 */
export function windowKey(keys: Keys): WindowCommand | null {
  return windowCommand({ ...pick(keys), repeat: false });
}

/** R7, R8: Ctrl+Z, the Undo of a delete's notice (docs/specs/note.md R17), apart from `WINDOW`: WebView2 keeps it as
 * a text field's own undo. */
export const UNDO = { keyCode: 90, text: "Ctrl+Z", aria: "Control+Z" } as const;

/** R7: whether a key press is the notice's Undo: Ctrl+Z with no other modifier, never in a text field (`typing`), for
 * auto-repeat or while an input method composes. */
export function undoKey(keys: Keys, typing: boolean): boolean {
  const { keyCode, ctrlKey, altKey, shiftKey, metaKey, repeat, isComposing } = keys;
  return keyCode === UNDO.keyCode && ctrlKey && !altKey && !shiftKey && !metaKey && !repeat && !isComposing && !typing;
}

/** docs/specs/note.md R7: whether a key press on a Notes row chooses every note the list shows: Ctrl+A with no other
 * modifier, held or not, never while an input method composes. Not in `WINDOW`: a text field selects its own text. */
export function chooseAllKey(keys: Keys): boolean {
  const { keyCode, ctrlKey, altKey, shiftKey, metaKey, isComposing } = keys;
  return keyCode === 65 && ctrlKey && !altKey && !shiftKey && !metaKey && !isComposing;
}

function pick(keys: Keys): Keys {
  const { keyCode, ctrlKey, altKey, shiftKey, metaKey, repeat, isComposing } = keys;
  return { keyCode, ctrlKey, altKey, shiftKey, metaKey, repeat, isComposing };
}

/**
 * R5: ends a recording of a new combination when the window loses the focus, as when the user turns to another
 * program while the Change button keeps the page's focus. Calls `end` once; the result stops listening.
 */
export function endsOnWindowBlur(
  target: { addEventListener(type: "blur", listener: () => void): void; removeEventListener(type: "blur", listener: () => void): void },
  end: () => void,
): () => void {
  const listener = () => {
    target.removeEventListener("blur", listener);
    end();
  };
  target.addEventListener("blur", listener);
  return () => target.removeEventListener("blur", listener);
}

/**
 * R5, R6: the shell's release of the old combination while Change records, its return, and the setting of a new one,
 * one after another in the order asked: each waits for the one before, whatever answered first. An end that comes
 * quickly, as when Settings closes, never leaves the old combination released, and a Change started right after another
 * ended never has the old combination given back under it. The page keeps one for all its Settings pages.
 */
export function captureCommands<T>(send: (on: boolean) => Promise<T>): {
  begin(): void;
  end(): Promise<T>;
  run<R>(job: () => Promise<R>): Promise<R>;
} {
  let last: Promise<unknown> = Promise.resolve();
  const run = <R>(job: () => Promise<R>): Promise<R> => {
    const next = last.catch(() => {}).then(job);
    last = next;
    return next;
  };
  return {
    begin() {
      void run(() => send(true)).catch(() => {});
    },
    end: () => run(() => send(false)),
    run,
  };
}

/** Shift, Ctrl, Alt and the two Windows keys: held alone, the recorder waits for the key. */
const MODIFIERS = [16, 17, 18, 91, 92];

/** R1: a key's name in a combination: A to Z, 0 to 9 on the main keys, F1 to F11; null for any other key. */
function keyName(keyCode: number): string | null {
  if ((keyCode >= 65 && keyCode <= 90) || (keyCode >= 48 && keyCode <= 57)) {
    return String.fromCharCode(keyCode);
  }
  return keyCode >= 112 && keyCode <= 122 ? `F${keyCode - 111}` : null;
}

export type Recorded = { kind: "combination"; text: string } | { kind: "wait" | "cancel" | "pass" | "invalid" };

/**
 * R5: what a key press does in the Settings recorder: a combination (R1) is chosen; Esc cancels; Tab passes, so the
 * focus moves on and the recording ends; modifiers held alone wait for the key; anything else is not a combination.
 */
export function recorded(keys: Keys): Recorded {
  if (keys.keyCode === 27) {
    return { kind: "cancel" };
  }
  if (keys.keyCode === 9) {
    return { kind: "pass" };
  }
  if (MODIFIERS.includes(keys.keyCode)) {
    return { kind: "wait" };
  }
  const key = keyName(keys.keyCode);
  const held = [keys.ctrlKey && "Ctrl", keys.altKey && "Alt", keys.shiftKey && "Shift"].filter((m) => m !== false);
  if (key === null || keys.metaKey || held.length < 2) {
    return { kind: "invalid" };
  }
  return { kind: "combination", text: [...held, key].join("+") };
}

/**
 * Note R20, collections R6: a question's confirming button takes the focus, and Enter acts on keydown, so the repeats
 * of a key still held from opening the question would answer it: they are stopped on that button.
 */
export function ignoreHeld(event: { repeat: boolean; preventDefault(): void }): void {
  if (event.repeat) {
    event.preventDefault();
  }
}
