// The keyboard shortcuts' pure key handling (docs/specs/shortcuts.md), on the shared fixture.
import { test } from "node:test";
import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import {
  type Keys,
  UNDO,
  WINDOW,
  captureCommands,
  endsOnWindowBlur,
  chooseAllKey,
  ignoreHeld,
  recorded,
  undoKey,
  windowCommand,
  windowKey,
} from "../src/lib/shortcuts.ts";
import { canExport } from "../src/lib/notes.ts";
import type { NoteFile } from "../src/lib/note-file.ts";

interface Case {
  name: string;
  keys: Partial<Keys>;
}

const fixture = JSON.parse(
  readFileSync(new URL("../../../../shared/fixtures/shortcuts/combinations.json", import.meta.url), { encoding: "utf-8" }),
) as {
  presses: (Case & { recorded: string })[];
  window: (Case & { command: string | null })[];
};

/** A fixture's key press, with every modifier and flag it leaves out unset. */
function keys(partial: Partial<Keys>): Keys {
  return {
    keyCode: 0,
    ctrlKey: false,
    altKey: false,
    shiftKey: false,
    metaKey: false,
    repeat: false,
    isComposing: false,
    ...partial,
  };
}

// spec: shortcuts R1 R5
test("the recorder makes a combination of two or more modifiers and one key, and waits, cancels or lets Tab pass", () => {
  assert.ok(fixture.presses.length > 0);
  for (const press of fixture.presses) {
    const made = recorded(keys(press.keys));
    const got = made.kind === "combination" ? made.text : made.kind;
    assert.equal(got, press.recorded, press.name);
  }
});

// spec: shortcuts R7
test("Ctrl with R, E, F, K or comma alone is a window command, never with Alt or AltGr, repeating or composing", () => {
  assert.ok(fixture.window.length > 0);
  for (const press of fixture.window) {
    assert.equal(windowCommand(keys(press.keys)), press.command, press.name);
  }
});

// spec: shortcuts R7 R8. What the title shows and what aria-keyshortcuts names are the key the command answers to.
test("each window shortcut shows its keys as Ctrl and names them to screen readers as Control", () => {
  const letters: Record<number, string> = { 82: "R", 69: "E", 70: "F", 75: "K", 78: "N", 188: "," };
  for (const [command, shortcut] of Object.entries(WINDOW)) {
    assert.equal(shortcut.text, `Ctrl+${letters[shortcut.keyCode]}`, command);
    assert.equal(shortcut.aria, `Control+${letters[shortcut.keyCode]}`, command);
    assert.equal(windowCommand(keys({ keyCode: shortcut.keyCode, ctrlKey: true })), command);
  }
});

// spec: shortcuts R7
// spec: note R9
test("only a ready note can be exported, by its button or Ctrl+E", () => {
  const note = (status: string) => ({ status }) as NoteFile;
  assert.equal(canExport(note("ready")), true);
  for (const status of ["draft", "recording", "processing", "failed"]) {
    assert.equal(canExport(note(status)), false, status);
  }
  assert.equal(canExport(null), false);
});

// spec: shortcuts R7. A held key's repeats run nothing, yet WebView2 never gets them: Ctrl+R held never reloads.
test("a repeated window shortcut runs nothing and still keeps WebView2's own action away", () => {
  const held = keys({ keyCode: 82, ctrlKey: true, repeat: true });
  assert.equal(windowCommand(held), null);
  assert.equal(windowKey(held), "record");
  assert.equal(windowKey(keys({ keyCode: 82, ctrlKey: true })), "record");
  assert.equal(windowKey(keys({ keyCode: 69, ctrlKey: true, altKey: true, repeat: true })), null, "AltGr types");
  assert.equal(windowKey(keys({ keyCode: 82, ctrlKey: true, isComposing: true })), null, "an input method composes");
});

// spec: shortcuts R7 R8, note R17. Ctrl+Z stays a text field's own undo.
test("Ctrl+Z alone, outside a text field, is the delete notice's Undo, shown as Ctrl+Z", () => {
  assert.equal(UNDO.text, "Ctrl+Z");
  assert.equal(UNDO.aria, "Control+Z");
  assert.equal(undoKey(keys({ keyCode: 90, ctrlKey: true }), false), true);
  assert.equal(undoKey(keys({ keyCode: 90, ctrlKey: true }), true), false, "in a text field");
  assert.equal(undoKey(keys({ keyCode: 90, ctrlKey: true, shiftKey: true }), false), false, "Ctrl+Shift+Z");
  assert.equal(undoKey(keys({ keyCode: 90, ctrlKey: true, altKey: true }), false), false, "AltGr types");
  assert.equal(undoKey(keys({ keyCode: 90, ctrlKey: true, repeat: true }), false), false, "a held key undoes once");
  assert.equal(undoKey(keys({ keyCode: 90, ctrlKey: true, isComposing: true }), false), false, "an input method composes");
  assert.equal(undoKey(keys({ keyCode: 90 }), false), false, "Z alone");
  assert.equal(windowKey(keys({ keyCode: 90, ctrlKey: true })), null, "WebView2 keeps Ctrl+Z for its fields");
});

// spec: note R7. Ctrl+A on a Notes row chooses every note the list shows: the A key on any layout, as a Cyrillic
// layout's Ф, held or not, never with another modifier (AltGr types) or while an input method composes.
test("Ctrl+A chooses every listed note", () => {
  assert.equal(chooseAllKey(keys({ keyCode: 65, ctrlKey: true })), true);
  assert.equal(chooseAllKey(keys({ keyCode: 65, ctrlKey: true, repeat: true })), true, "a held key chooses them again");
  assert.equal(chooseAllKey(keys({ keyCode: 65, ctrlKey: true, shiftKey: true })), false, "Ctrl+Shift+A");
  assert.equal(chooseAllKey(keys({ keyCode: 65, ctrlKey: true, altKey: true })), false, "AltGr types");
  assert.equal(chooseAllKey(keys({ keyCode: 65, ctrlKey: true, isComposing: true })), false, "an input method composes");
  assert.equal(chooseAllKey(keys({ keyCode: 65 })), false, "A alone");
  assert.equal(windowKey(keys({ keyCode: 65, ctrlKey: true })), null, "not a window shortcut: a text field selects its text");
});

// spec: shortcuts R5. Leaving the window, as for another program, ends the recording and gives the old combination
// back, even when the Change button keeps the page's focus.
test("Change ends when the window loses the focus, once", () => {
  const listeners = new Map<string, () => void>();
  const target = {
    addEventListener: (type: string, listener: () => void) => void listeners.set(type, listener),
    removeEventListener: (type: string, listener: () => void) => {
      if (listeners.get(type) === listener) {
        listeners.delete(type);
      }
    },
  };
  let ended = 0;
  const stop = endsOnWindowBlur(target, () => ended++);
  listeners.get("blur")!();
  assert.equal(ended, 1);
  assert.ok(!listeners.has("blur"), "ended once, then no longer listened to");
  const again = endsOnWindowBlur(target, () => ended++);
  again();
  assert.ok(!listeners.has("blur"), "a recording ended otherwise stops listening");
  stop();
  assert.equal(ended, 1);
});

// spec: shortcuts R5. Leaving Settings while the release of the old combination is still on its way gives it back after
// the release, never before it, so the old combination is never left released.
test("the end of a recording waits for the release before it", async () => {
  const sent: boolean[] = [];
  let released: () => void = () => {};
  const capture = captureCommands<string>((on) => {
    sent.push(on);
    return on ? new Promise<string>((resolve) => (released = () => resolve("released"))) : Promise.resolve("restored");
  });
  capture.begin();
  let waited = false;
  const waiting = capture.run(async () => (waited = true));
  const ending = capture.end();
  await new Promise((resolve) => setImmediate(resolve));
  assert.deepEqual(sent, [true], "the old combination is given back only after its release");
  assert.ok(!waited, "a new combination is set only after the release");
  released();
  await waiting;
  assert.equal(await ending, "restored");
  assert.deepEqual(sent, [true, false]);
});

// spec: shortcuts R5 R6. A Change cancelled and started again at once: its return comes before the next release, so
// the next recording never has the old combination given back under it; a new combination is set in the same order.
test("Changes one after another keep their releases, returns and settings in order", async () => {
  const sent: string[] = [];
  const answers: (() => void)[] = [];
  const send = (what: string) =>
    new Promise<string>((resolve) => {
      sent.push(what);
      answers.push(() => resolve(what));
    });
  const capture = captureCommands<string>((on) => send(on ? "on" : "off"));
  capture.begin(); // Change A
  const endA = capture.end(); // Esc
  capture.begin(); // Change B, at once
  const set = capture.run(() => send("set")); // B chooses a combination
  const settle = () => new Promise((resolve) => setImmediate(resolve));
  for (let i = 0; i < 4; i++) {
    await settle();
    answers[i]();
  }
  assert.equal(await endA, "off");
  assert.equal(await set, "set");
  assert.deepEqual(sent, ["on", "off", "on", "set"], "each command waits for the one before");
});

// spec: note R17
test("a key held down never answers a question: its repeats do nothing on the confirming button", () => {
  let prevented = 0;
  const key = (repeat: boolean) => ({ repeat, preventDefault: () => prevented++ });
  ignoreHeld(key(false));
  assert.equal(prevented, 0, "the first press works");
  ignoreHeld(key(true));
  ignoreHeld(key(true));
  assert.equal(prevented, 2, "each repeat is stopped");
});
