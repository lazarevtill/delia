// The version Settings names (docs/specs/setup.md R25).
import { test } from "node:test";
import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import { version } from "../src/lib/version.ts";

// spec: setup R25
test("Settings names the version the program is built with", () => {
  const cargo = readFileSync(new URL("../../Cargo.toml", import.meta.url), "utf8");
  assert.equal(version, /^version = "(.+)"$/m.exec(cargo)?.[1]);
});
