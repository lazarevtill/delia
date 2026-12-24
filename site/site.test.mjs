// The website without a browser (docs/operations/site.md). Run by tools/tests/test_site.py.
import { test } from "node:test";
import assert from "node:assert/strict";
import { existsSync, readFileSync } from "node:fs";
import { newest } from "./worker.js";
import { bodyWithWave, SCRIPT } from "./public/call.js";

const read = (path) => readFileSync(new URL(path, import.meta.url), "utf-8");
const page = read("public/index.html");
const lost = read("public/404.html");
const style = read("public/style.css");
const answers = (text, status = 200) => ({ UPDATES: { fetch: async () => new Response(text, { status }) } });
const list = (version) => JSON.stringify({ release: JSON.stringify({ version }), signature: "ab" });

test("a download is offered only for a version the update server gives out", async () => {
  assert.equal(await newest(answers(list("0.4.0"))), "0.4.0");
  assert.equal(await newest({}), null);
  assert.equal(await newest(answers("Not found", 404)), null);
  assert.equal(await newest(answers(list("0.4.0"), 500)), null);
  assert.equal(await newest(answers(list("<b>1</b>"))), null);
  assert.equal(await newest({ UPDATES: { fetch: async () => Promise.reject(new Error("down")) } }), null);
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
