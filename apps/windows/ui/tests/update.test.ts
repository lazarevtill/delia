// Delia's own updates as Settings shows them (docs/specs/updates.md).
import { test } from "node:test";
import assert from "node:assert/strict";
import { checking, phaseText } from "../src/lib/update.ts";

// spec: updates R5
test("the line says where the update is, and nothing before a look", () => {
  assert.equal(phaseText({ kind: "idle" }), "");
  assert.equal(phaseText({ kind: "downloading", version: "0.4.0", percent: 40 }), "Downloading version 0.4.0: 40 %");
  assert.equal(
    phaseText({ kind: "ready", version: "0.4.0" }),
    "Version 0.4.0 is ready. It installs the next time Delia starts.",
  );
});

// spec: updates R1
test("Check for updates waits while a look or a download runs", () => {
  assert.equal(checking({ kind: "checking" }), true);
  assert.equal(checking({ kind: "downloading", version: "0.4.0", percent: 1 }), true);
  assert.equal(checking({ kind: "ready", version: "0.4.0" }), false);
  assert.equal(checking({ kind: "failed" }), false);
});
