// The names a speakers answer suggests for a note's speakers (docs/specs/summary.md R23).
import { test } from "node:test";
import assert from "node:assert/strict";
import { labels, suggestedNames } from "../src/lib/speakers.ts";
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
test("a speaker's names Delia gives by itself are in every language, whatever the window's", () => {
  const before = S.appLanguage();
  const speaker = (id: string, isMe = false) => ({ id, name: "Ana Ruiz", color: 0, isMe, voicePrint: null });
  assert.deepEqual(
    labels([speaker("me", true), speaker("p2"), speaker("others")]).map((label) => label.automatic),
    [
      ["Me", "Я", "Yo"],
      ["Person 2", "Участник 2", "Persona 2"],
      ["Others", "Собеседники", "Otros"],
    ],
  );
  assert.equal(S.appLanguage(), before, "the window's own language again after");
});
