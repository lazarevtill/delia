// The website without a browser (docs/operations/site.md). Run by tools/tests/test_site.py.
import { test } from "node:test";
import assert from "node:assert/strict";
import { existsSync, readFileSync } from "node:fs";
import worker, { offered } from "./worker.js";
import { bodyWithWave, SCRIPT } from "./public/call.js";

const read = (path) => readFileSync(new URL(path, import.meta.url), "utf-8");
const page = read("public/index.html");
const lost = read("public/404.html");
const style = read("public/style.css");
const NAME = "Delia_0.4.0_x64-setup.exe";
const list = (version) => JSON.stringify({ release: JSON.stringify({ version, "windows-x86_64": { file: NAME } }), signature: "ab" });
const IMAGE = "Delia_0.2.0_arm64.dmg";
const macList = JSON.stringify({ version: "0.2.0", "macos-arm64": { file: IMAGE } });
const bucket = (files) => ({
  head: async (key) => (key in files ? { size: files[key].length } : null),
  get: async (key) => (key in files ? { body: files[key], json: async () => JSON.parse(files[key]) } : null),
});
const RELEASES = bucket({ "latest.json": list("0.4.0"), [`files/${NAME}`]: "0123456789", "latest-mac.json": macList, [`files/${IMAGE}`]: "image" });
const ask = (path, init) => worker.fetch(new Request(`https://delia.example${path}`, init), { RELEASES });

test("the page offers a version only when the owner does and there is one", async () => {
  const yes = (files) => offered({ OFFER_DOWNLOAD: "yes", RELEASES: bucket(files) });
  assert.equal(await yes({ "latest.json": list("0.4.0") }), "0.4.0");
  assert.equal(await offered({ OFFER_DOWNLOAD: "no", RELEASES }), null);
  assert.equal(await offered({ RELEASES }), null);
  assert.equal(await yes({}), null);
  assert.equal(await yes({ "latest.json": "{" }), null);
  assert.equal(await yes({ "latest.json": list("<b>1</b>") }), null);
});

test("installed apps find the update server under /updates", async () => {
  assert.equal(await (await ask("/updates/latest.json")).text(), list("0.4.0"));
  assert.equal(await (await ask(`/updates/files/${NAME}`)).text(), "0123456789");
  assert.equal(await (await ask("/updates/latest-mac.json")).text(), macList);
  assert.equal(await (await ask(`/updates/files/${IMAGE}`)).text(), "image");
  assert.equal((await ask("/updates/latest.json", { method: "PUT", body: "x" })).status, 405);
  assert.equal((await ask("/updates/secret")).status, 404);
});

test("/download leads to the newest installer, whatever the page offers", async () => {
  for (const [path, file] of [["/download", NAME], ["/updates/download", NAME], ["/download/mac", IMAGE], ["/updates/download/mac", IMAGE]]) {
    const answer = await ask(path);
    assert.equal(answer.status, 302);
    assert.equal(answer.headers.get("location"), `/updates/files/${file}`);
  }
});

test("the page itself offers no download", () => {
  const offers = page.match(/<[^>]*data-released[^>]*>/g);
  assert.ok(offers.length > 0 && offers.every((tag) => / hidden>$/.test(tag)));
  assert.ok(page.match(/<a[^>]*href="\/download"[^>]*>/g).every((tag) => tag.includes("data-released")));
});

test("Delia is the brand's own drawing", () => {
  const path = (name) => /<path[^>]*fill="url\(#warm\)"\s+d="([^"]+)"/.exec(read(`../shared/brand/mascot/delia-${name}.svg`))[1];
  assert.ok(page.includes(`id="body" d="${path("base")}"`));
  const plain = (d) => d.replace(/(\d)\.00/g, "$1");
  assert.equal(plain(bodyWithWave(1)), path("listening"));
  assert.equal(bodyWithWave(7), bodyWithWave(1));
  assert.match(bodyWithWave(0), / 110\.00S64 110\.00 /);
});

test("the colours are the brand's", () => {
  const { light, dark, brand } = tokens();
  for (const name of ["bg", "surface", "text", "muted", "recording", "success"]) {
    const [, l, d] = new RegExp(`--${name}: light-dark\\((#\\w+), (#\\w+)\\)`).exec(style);
    const long = (hex) => (hex.length === 4 ? hex.replace(/\w/g, "$&$&") : hex);
    assert.deepEqual([long(l), long(d)], [light[name], dark[name]], name);
  }
  assert.ok(style.includes(`--coral: ${brand.coral}`) && style.includes(`--peach: ${brand.peach}`));
});

function tokens() {
  const css = read("../shared/brand/tokens/delia-colours.css").toLowerCase();
  const block = (selector) =>
    Object.fromEntries([...css.split(selector)[1].split("}")[0].matchAll(/--delia-(\w+): (#\w+)/g)].map(([, name, hex]) => [name, hex]));
  return { brand: block(":root"), dark: block('[data-theme="dark"]'), light: block('[data-theme="light"]') };
}

test("every link in the pages leads somewhere, and nothing loads from another host", () => {
  for (const html of [page, lost]) {
    for (const [, url] of html.matchAll(/(?:href|src|srcset|content)="([^"]*[/#][^"]*)"/g)) {
      if (url.startsWith("#") && !/^#[0-9A-F]{6}$/.test(url)) {
        assert.ok(html.includes(`id="${url.slice(1)}"`), url);
      } else if (url.startsWith("/") && url !== "/" && url !== "/download") {
        assert.ok(existsSync(new URL(`public${url}`, import.meta.url)), url);
      } else if (url.startsWith("https:")) {
        const [, kind, path] = /^https:\/\/github\.com\/lazarevtill\/delia(?:\/(blob\/main)\/(.+)|\/(?:issues|releases))?$/.exec(url);
        assert.ok(kind === undefined || existsSync(new URL(`../${path}`, import.meta.url)), url);
      }
    }
    assert.ok(!/<(?:script|link|img|source)[^>]*(?:src|href|srcset)="https?:/.test(html));
    assert.ok(!/ style=|<style| on[a-z]+=/.test(html), "the page's policy blocks inline styles and handlers");
  }
  assert.ok(!/url\("?https?:/.test(style));
});

test("the made-up call speaks one line at a time, each of them once", () => {
  assert.equal(SCRIPT.length, page.match(/id="line-\d"/g).length);
  SCRIPT.forEach(({ line, at, until }, i) => assert.ok(line === i && until > at && at > (SCRIPT[i - 1]?.until ?? 0)));
});

test("replaying the example keeps one wave and reducing motion stops it immediately", async (t) => {
  let id = 0;
  const frames = new Set(), timers = new Set();
  function element() {
    const listeners = {};
    return {
      classList: { add() {}, remove() {} }, dataset: {}, style: {},
      addEventListener: (type, handler) => { listeners[type] = handler; },
      emit: (type) => listeners[type]?.(),
      querySelector: () => element(), querySelectorAll: () => [],
    };
  }
  const button = element(), call = element(), still = element(), document = element();
  document.querySelector = (selector) => ({ "#call": call, "#record": button })[selector] ?? element();
  const browser = {
    document, location: { hash: "" }, addEventListener() {}, matchMedia: () => still,
    requestAnimationFrame: () => { frames.add(++id); return id; },
    cancelAnimationFrame: (frame) => frames.delete(frame),
  };
  for (const [key, value] of Object.entries(browser)) {
    const previous = Object.getOwnPropertyDescriptor(globalThis, key);
    Object.defineProperty(globalThis, key, { value, configurable: true });
    t.after(() => previous ? Object.defineProperty(globalThis, key, previous) : delete globalThis[key]);
  }
  t.mock.method(globalThis, "setTimeout", () => { timers.add(++id); return id; });
  t.mock.method(globalThis, "clearTimeout", (timer) => timers.delete(timer));
  await import("./public/delia.js");
  assert.equal(frames.size, 1);
  button.emit("click");
  button.emit("click");
  assert.equal(frames.size, 1);
  still.matches = true;
  still.emit("change");
  assert.equal(call.dataset.state, "ready");
  assert.equal(frames.size, 0);
  assert.equal(timers.size, 0);
  still.matches = false;
  still.emit("change");
  assert.equal(timers.size, 1);
  document.hidden = true;
  document.emit("visibilitychange");
  assert.equal(timers.size, 0);
});
