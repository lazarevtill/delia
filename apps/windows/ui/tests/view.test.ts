// The window's page and selected note, kept in its URL so the shell opens a new window where a closed one was
// (docs/platforms/windows.md).
import assert from "node:assert/strict";
import { test } from "node:test";
import { noteOf, pageOf, withNote } from "../src/lib/view.ts";

test("a selected note stays in the URL on every page, so a window made again finds it", () => {
  const notes = new URL("http://tauri.localhost/index.html#notes");
  assert.equal(noteOf(notes), null);

  const picked = new URL(withNote(notes, "1762070400000"));
  assert.equal(pageOf(picked), "notes");
  assert.equal(noteOf(picked), "1762070400000");

  // A sidebar link changes only the hash.
  const settings = new URL("#settings", picked);
  assert.equal(pageOf(settings), "settings");
  assert.equal(noteOf(settings), "1762070400000");

  assert.equal(noteOf(new URL(withNote(picked, "1762074000000"))), "1762074000000", "the newer pick replaces the older");
});

test("a hash that names no page is Home", () => {
  assert.equal(pageOf(new URL("http://tauri.localhost/")), "home");
  assert.equal(pageOf(new URL("http://tauri.localhost/index.html#nowhere")), "home");
  assert.equal(pageOf(new URL("http://tauri.localhost/index.html#setup")), "setup");
});
