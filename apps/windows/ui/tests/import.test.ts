// Where the imports are (docs/specs/import.md R5).
import { test } from "node:test";
import assert from "node:assert/strict";
import { NO_IMPORT, importStatus, newerView } from "../src/lib/import.ts";

const labels = {
  importing: (name: string) => `Importing ${name}…`,
  waiting: (count: string) => `${count} more waiting.`,
};

// spec: import R5
test("the line names the file under way and how many wait after it", () => {
  assert.equal(importStatus(NO_IMPORT, labels), null);
  assert.equal(importStatus({ importing: "Team sync.mp4", waiting: 0, error: null }, labels), "Importing Team sync.mp4…");
  assert.equal(
    importStatus({ importing: "a.mp3", waiting: 2, error: null }, labels),
    "Importing a.mp3… 2 more waiting.",
  );
  // A failure is shown on its own line, beside the next import.
  assert.equal(importStatus({ importing: null, waiting: 0, error: "x" }, labels), null);
});

// spec: import R5
test("a read that answers after an event keeps what the event said", () => {
  const heard = { importing: "b.mp3", waiting: 0, error: null };
  assert.deepEqual(newerView(heard, true, NO_IMPORT), heard);
  assert.deepEqual(newerView(NO_IMPORT, false, heard), heard);
});
