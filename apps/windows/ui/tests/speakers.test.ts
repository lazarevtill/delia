// The names a speakers answer suggests for a note's speakers (docs/specs/summary.md R23).
import { test } from "node:test";
import assert from "node:assert/strict";
import { NAME_MAX_CHARS, labels, suggestedNames } from "../src/lib/speakers.ts";
import { S } from "../src/lib/strings.ts";
import fixture from "../../../../shared/fixtures/summary/speakers.json" with { type: "json" };

// spec: summary R23
test("a line `<label>: <name>` suggests a name for a speaker Delia named, never the user's own", () => {
  for (const c of fixture.cases) {
    const found = suggestedNames(c.answer, c.speakers, fixture.maxNameChars);
    assert.deepEqual(Object.fromEntries(found), c.expected, c.name);
  }
});

// spec: summary R23
// spec: setup R24
test("a speaker keeps a name Delia gave it in any language as the one it gave, so a suggestion still finds it", () => {
  const before = S.appLanguage();
  const speaker = (id: string, name: string, isMe = false) => ({ id, name, color: 0, isMe, voicePrint: null });
  const shown = labels([
    speaker("me", "Yo", true),
    speaker("p2", "Persona 2"),
    speaker("p3", "Участник 3"),
    speaker("others", "Ana Ruiz"),
  ]);
  assert.deepEqual(
    shown.map((label) => label.automatic),
    ["Yo", "Persona 2", "Участник 3", S.notesSpeakerOthers()],
    "the name Delia gave, in the language it has; a name typed is set against the window's language",
  );
  assert.equal(S.appLanguage(), before, "the window's own language again after");
  const found = suggestedNames("Persona 2: Bea Gil\nУчастник 3: Олег\nOthers: Carl", shown, NAME_MAX_CHARS);
  assert.deepEqual(Object.fromEntries(found), { p2: "Bea Gil", p3: "Олег" });
});
