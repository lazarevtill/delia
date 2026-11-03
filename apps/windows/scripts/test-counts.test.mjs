// The zero-test guard of scripts/check-all.mjs (docs/operations/build.md).
import { test } from "node:test";
import assert from "node:assert/strict";
import { packagesWithoutTests, passedPerTarget } from "./test-counts.mjs";

const output = [
  "   Compiling delia-core v0.1.0 (C:\\delia\\apps\\windows\\crates\\delia-core)",
  "    Finished `test` profile [unoptimized + debuginfo] target(s) in 9.10s",
  "     Running unittests src\\lib.rs (target\\debug\\deps\\delia_core-5c0e1f2a3b4d5e6f.exe)",
  "",
  "running 2 tests",
  "test result: ok. 2 passed; 0 failed; 0 ignored; 0 measured; 0 filtered out; finished in 0.01s",
  "",
  "     Running tests\\fixtures.rs (target\\debug\\deps\\fixtures-0a1b2c3d4e5f6a7b.exe)",
  "test result: ok. 0 passed; 0 failed; 1 ignored; 0 measured; 0 filtered out; finished in 0.00s",
  "     Running unittests src\\lib.rs (target\\debug\\deps\\delia_net-1a2b3c4d5e6f7a8b.exe)",
  "test result: ok. 0 passed; 0 failed; 3 ignored; 0 measured; 0 filtered out; finished in 0.00s",
  "     Running unittests src/main.rs (target/debug/deps/delia-9f8e7d6c5b4a3f2e)",
  "test result: ok. 0 passed; 0 failed; 0 ignored; 0 measured; 0 filtered out; finished in 0.00s",
  "   Doc-tests delia_lib",
  "test result: ok. 4 passed; 0 failed; 0 ignored; 0 measured; 0 filtered out; finished in 0.20s",
].join("\r\n");

const metadata = {
  packages: [
    { name: "delia-core", targets: [{ name: "delia_core" }, { name: "fixtures" }] },
    { name: "delia-net", targets: [{ name: "delia_net" }] },
    { name: "delia", targets: [{ name: "delia_lib" }, { name: "delia" }, { name: "build-script-build" }] },
  ],
};

test("passed tests are counted per test target, doc-tests included", () => {
  const passed = passedPerTarget(output);
  assert.equal(passed.get("delia_core"), 2);
  assert.equal(passed.get("fixtures"), 0);
  assert.equal(passed.get("delia"), 0);
  assert.equal(passed.get("delia_lib"), 4);
});

test("a package whose targets passed no test is named, ignored tests not counting", () => {
  assert.deepEqual(packagesWithoutTests(metadata, passedPerTarget(output)), ["delia-net"]);
});
