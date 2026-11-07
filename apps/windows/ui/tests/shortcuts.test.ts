// The keyboard shortcuts' pure key handling (docs/specs/shortcuts.md), on the shared fixture.
import { test } from "node:test";
import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import { type Keys, WINDOW, recorded, windowCommand } from "../src/lib/shortcuts.ts";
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
test("Ctrl with R, E or comma alone is a window command, never with Alt or AltGr, repeating or composing", () => {
  assert.ok(fixture.window.length > 0);
  for (const press of fixture.window) {
    assert.equal(windowCommand(keys(press.keys)), press.command, press.name);
  }
});

// spec: shortcuts R7 R8. What the title shows and what aria-keyshortcuts names are the key the command answers to.
test("each window shortcut shows its keys as Ctrl and names them to screen readers as Control", () => {
  const letters: Record<number, string> = { 82: "R", 69: "E", 188: "," };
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
