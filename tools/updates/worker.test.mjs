// The update server against a bucket in memory (docs/operations/updates.md). Run by tools/tests/test_release.py.
import { test } from "node:test";
import assert from "node:assert/strict";
import worker from "./worker.js";

const NAME = "Delia_0.4.0_x64-setup.exe";
const list = JSON.stringify({ release: JSON.stringify({ version: "0.4.0", "windows-x86_64": { file: NAME } }), signature: "ab" });
const IMAGE = "Delia_0.2.0_arm64.dmg";
const macList = JSON.stringify({ version: "0.2.0", "macos-arm64": { file: IMAGE } });
const bucket = (files) => ({
  head: async (key) => (key in files ? { size: files[key].length } : null),
  get: async (key, { range } = {}) =>
    key in files
      ? { body: files[key].slice(range?.offset ?? 0), json: async () => JSON.parse(files[key]) }
      : null,
});
const RELEASES = bucket({ "latest.json": list, [`files/${NAME}`]: "0123456789", "latest-mac.json": macList, [`files/${IMAGE}`]: "image", secret: "no" });
const ask = (path, init, env = { RELEASES }) => worker.fetch(new Request(`https://updates.example${path}`, init), env);

test("the list is served as signed and never cached", async () => {
  const answer = await ask("/latest.json");
  assert.equal(answer.headers.get("cache-control"), "no-cache");
  assert.equal(await answer.text(), list);
});

test("/download leads to the newest installer", async () => {
  const answer = await ask("/download");
  assert.equal(answer.status, 302);
  assert.equal(answer.headers.get("location"), `/files/${NAME}`);
});

test("the Mac has its own list, download and disk image", async () => {
  const answer = await ask("/latest-mac.json");
  assert.deepEqual([answer.headers.get("cache-control"), await answer.text()], ["no-cache", macList]);
  assert.equal((await ask("/download/mac")).headers.get("location"), `/files/${IMAGE}`);
  assert.equal(await (await ask(`/files/${IMAGE}`)).text(), "image");
  const windowsOnly = { RELEASES: bucket({ "latest.json": list }) };
  assert.equal((await ask("/latest-mac.json", {}, windowsOnly)).status, 404);
  assert.equal((await ask("/download/mac", {}, windowsOnly)).status, 404);
});

test("an installer comes whole, or from the byte a resumed download asks for", async () => {
  const whole = await ask(`/files/${NAME}`);
  assert.deepEqual([whole.status, whole.headers.get("content-length"), await whole.text()], [200, "10", "0123456789"]);
  const rest = await ask(`/files/${NAME}`, { headers: { range: "bytes=4-" } });
  assert.deepEqual([rest.status, rest.headers.get("content-range"), await rest.text()], [206, "bytes 4-9/10", "456789"]);
  assert.equal((await ask(`/files/${NAME}`, { headers: { range: "bytes=10-" } })).status, 416);
  const head = await ask(`/files/${NAME}`, { method: "HEAD" });
  assert.deepEqual([head.status, await head.text()], [200, ""]);
});

test("nothing else is served, and nothing can be written", async () => {
  for (const path of ["/", "/secret", "/files/secret", "/files/../latest.json", "/files/other.exe", "/files/a%2Fb.exe"]) {
    assert.notEqual((await ask(path)).status, 206, path);
  }
  assert.equal((await ask("/secret")).status, 404);
  assert.equal((await ask("/files/other.exe")).status, 404);
  assert.equal((await ask(`/files/${NAME}`, { method: "PUT", body: "x" })).status, 405);
  assert.equal((await ask("/latest.json", {}, { RELEASES: bucket({}) })).status, 404);
  assert.equal((await ask("/download", {}, { RELEASES: bucket({}) })).status, 404);
});
