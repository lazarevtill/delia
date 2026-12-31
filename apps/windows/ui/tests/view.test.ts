// The window's page and selected note, kept in its URL so the shell opens a new window where a closed one was
// (docs/platforms/windows.md).
import assert from "node:assert/strict";
import { test } from "node:test";
import { asCalendar, followingShown, noteOf, pageOf, sidebar, withCalendar, withList, withNote } from "../src/lib/view.ts";
import type { StepState, StepView } from "../src/lib/setup.ts";
import { S, each } from "../src/lib/strings.ts";

// spec: mcp R1. Opening Summary settings adds a second navigation landmark to the window.
test("assistive technology can distinguish the sidebar from Settings navigation in every language", () => {
  for (const [pages, sections] of each(() => [S.navLabel(), S.settingsSections()])) {
    assert.notEqual(pages, sections);
  }
});

function step(id: string, state: StepState): StepView {
  return { id, state, reason: null, needsUser: false, progress: null };
}

// spec: setup R13 R14
test("Setup leaves the sidebar as setup completes, also in the launch it completes in, and stays a page", () => {
  const running = [step("a", "done"), step("b", "running")];
  const finished = [step("a", "done"), step("b", "skipped")];
  assert.deepEqual(sidebar(running, false), ["home", "meetings", "notes", "assistants", "settings", "setup"]);
  assert.deepEqual(sidebar(finished, false), ["home", "meetings", "notes", "assistants", "settings"]);
  // Complete at launch: never, also while a step runs again.
  assert.deepEqual(sidebar(running, true), ["home", "meetings", "notes", "assistants", "settings"]);
  // Before the window has the steps, Setup stays, so it never flickers away and back.
  assert.deepEqual(sidebar([], false), ["home", "meetings", "notes", "assistants", "settings", "setup"]);
  // Home's progress link and a window made again on Setup still reach it.
  assert.equal(pageOf(new URL("http://tauri.localhost/index.html#setup")), "setup");
});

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

test("after Back or Forward the URL names the note still shown, so a window made again shows it too", () => {
  const a = "1762070400000";
  const b = "1762074000000";
  // B is shown, but history went back to an entry made while A was selected.
  const back = new URL(`http://tauri.localhost/index.html?note=${a}#notes`);
  assert.equal(noteOf(new URL(followingShown(back, b) ?? back.href)), b);
  assert.equal(pageOf(new URL(followingShown(back, b) ?? back.href)), "notes", "the page stays as history set it");
  // An entry from before any note was picked.
  const home = new URL("http://tauri.localhost/index.html#home");
  assert.equal(noteOf(new URL(followingShown(home, b) ?? home.href)), b);
  // Nothing to change.
  assert.equal(followingShown(new URL(`http://tauri.localhost/index.html?note=${b}#notes`), b), null);
  assert.equal(followingShown(home, null), null);
});

// spec: note R7, shortcuts R4. A narrow window showing the list alone says so in its URL, keeping the note and the page.
test("the URL says when Notes shows its list alone", () => {
  const shown = new URL("http://tauri.localhost/index.html?note=17#notes");
  const list = new URL(withList(shown, true));
  assert.equal(list.searchParams.get("list"), "1");
  assert.equal(noteOf(list), "17");
  assert.equal(pageOf(list), "notes");
  assert.equal(new URL(withList(list, false)).href, shown.href);
});

// spec: calendar R16
test("Meetings' calendar view stays in the URL beside the selected note, so a window made again opens in it", () => {
  const list = new URL("http://tauri.localhost/index.html?note=1762070400000#meetings");
  assert.equal(asCalendar(list), false);
  const calendar = new URL(withCalendar(list, true));
  assert.equal(asCalendar(calendar), true);
  assert.equal(noteOf(calendar), "1762070400000");
  assert.equal(pageOf(calendar), "meetings");
  assert.equal(withCalendar(calendar, false), list.href);
});

// spec: mcp R1. Navigation is independent of setup and retains the selected note.
test("the assistants page is always reachable and retains the selected note", () => {
  const home = new URL("http://tauri.localhost/index.html?note=17#home");
  const assistants = new URL("#assistants", home);
  assert.equal(pageOf(assistants), "assistants");
  assert.equal(noteOf(assistants), "17");
  assert.equal(sidebar([], false).includes("assistants"), true);
  assert.equal(sidebar([], true).includes("assistants"), true);
  assert.equal(pageOf(new URL(withNote(assistants, "18"))), "assistants");
});
