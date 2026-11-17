// The people of a call as the note page edits them (docs/specs/people.md R3).
import { test } from "node:test";
import assert from "node:assert/strict";
import { LIMITS, addPerson, removePerson } from "../src/lib/people.ts";
import config from "../../../../shared/config/people.json" with { type: "json" };

test("the limits come from shared/config/people.json", () => {
  assert.deepEqual(LIMITS, config);
});

// spec: people R3
test("a name is added trimmed, once ignoring case, and a blank one adds nothing", () => {
  assert.deepEqual(addPerson([], "  Ana Ruiz "), { people: ["Ana Ruiz"], error: null });
  assert.deepEqual(addPerson(["Ana Ruiz"], "ANA RUIZ"), { people: ["Ana Ruiz"], error: null });
  assert.deepEqual(addPerson(["Ana Ruiz"], " \t"), { people: ["Ana Ruiz"], error: null });
  assert.deepEqual(addPerson(["Ana Ruiz"], "Боб"), { people: ["Ana Ruiz", "Боб"], error: null });
});

// spec: people R3
test("a name past the limits is refused and the list stays", () => {
  const long = "N".repeat(config.maxNameChars + 1);
  assert.deepEqual(addPerson([], long), { people: [], error: "tooLong" });
  assert.deepEqual(addPerson([], "😀".repeat(config.maxNameChars)).error, null, "characters, not UTF-16 units");
  const full = Array.from({ length: config.maxAttendees }, (_, i) => `P${i}`);
  assert.deepEqual(addPerson(full, "One more"), { people: full, error: "tooMany" });
});

// spec: people R3
test("Remove takes out that person only", () => {
  assert.deepEqual(removePerson(["A", "B", "C"], 1), ["A", "C"]);
  assert.deepEqual(removePerson(["A"], 5), ["A"]);
});
