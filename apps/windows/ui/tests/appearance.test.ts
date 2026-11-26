// Settings' Language list (docs/specs/setup.md R24).
import { test } from "node:test";
import assert from "node:assert/strict";
import { opensList } from "../src/lib/appearance.ts";

const key = (key: string, more: Partial<{ altKey: boolean; ctrlKey: boolean; metaKey: boolean; isComposing: boolean }> = {}) => ({
  key,
  altKey: false,
  ctrlKey: false,
  metaKey: false,
  isComposing: false,
  ...more,
});

// spec: setup R24
test("a key that would pick another language on the closed list opens it instead, so only Enter or a click picks", () => {
  for (const moves of ["ArrowUp", "ArrowDown", "ArrowLeft", "ArrowRight", "Home", "End", "PageUp", "PageDown", "e", "Р", " "]) {
    assert.equal(opensList(key(moves)), true, moves);
    assert.equal(opensList(key(moves, { altKey: true })), false, `Alt+${moves} is Windows' own`);
  }
  assert.equal(opensList(key("E", { ctrlKey: true })), false, "a shortcut");
  assert.equal(opensList(key("1", { ctrlKey: true })), false, "the page's shortcut");
  assert.equal(opensList(key("a", { metaKey: true })), false);
  assert.equal(opensList(key("р", { isComposing: true })), false, "an IME composing");
  for (const stays of ["Tab", "Enter", "Escape", "F4", "Shift", "Unidentified"]) {
    assert.equal(opensList(key(stays)), false, stays);
  }
});
