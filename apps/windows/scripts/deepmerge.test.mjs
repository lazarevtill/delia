import assert from "node:assert/strict";
import { createRequire } from "node:module";
import { test } from "node:test";
import { svelte } from "@sveltejs/vite-plugin-svelte";
import { resolveConfig } from "vite";
import deepmerge from "../vendor/deepmerge/dist/cjs.js";
import umdDeepmerge from "../vendor/deepmerge/dist/umd.js";

const replaceArrays = { arrayMerge: (target, source) => source ?? target };

test("GHSA-gcqx-w48m-w2h4: target and source keys cannot poison the merged prototype", () => {
  const payload = JSON.parse('{"__proto__":{"deliaInjected":true},"safe":1}');
  const results = [
    deepmerge(payload, {}, replaceArrays),
    deepmerge(Object.create(null), payload, replaceArrays),
    deepmerge({ nested: null }, { nested: payload }, replaceArrays).nested,
    deepmerge({ nested: false }, { nested: payload }, replaceArrays).nested,
    deepmerge({ nested: payload }, {}, replaceArrays).nested,
  ];
  for (const result of results) {
    assert.equal(Object.getPrototypeOf(result), Object.prototype);
    assert.equal(Object.hasOwn(result, "__proto__"), false);
    assert.equal(result.deliaInjected, undefined);
    assert.equal(result.safe, 1);
  }
  assert.equal(Object.prototype.deliaInjected, undefined);
  assert.equal(Object.hasOwn(payload, "__proto__"), true);
});

for (const [format, merge] of [["CommonJS", deepmerge], ["UMD", umdDeepmerge]]) {
  for (const key of ["__proto__", "constructor", "prototype"]) {
    test(`GHSA-gcqx-w48m-w2h4 (${format}): never copy or merge ${key}`, () => {
      const payload = { [key]: { deliaInjected: true }, safe: 1 };
      const results = [
        merge(payload, {}),
        merge({}, payload),
        merge(payload, payload),
        merge(Object.create(null), payload),
        merge({ nested: payload }, {}).nested,
        merge({}, { nested: payload }).nested,
        ...[null, undefined, false, 0, ""].map((value) => merge({ nested: value }, { nested: payload }).nested),
        merge([], [payload])[0],
        merge.all([payload, { safe: 1 }]),
      ];
      for (const result of results) {
        assert.equal(Object.getPrototypeOf(result), Object.prototype);
        assert.equal(Object.hasOwn(result, key), false);
        assert.equal(result.deliaInjected, undefined);
        assert.equal(result.safe, 1);
      }
      const unreadable = Object.defineProperty({ safe: 1 }, key, {
        enumerable: true,
        get() { assert.fail(`must not read ${key}`); },
      });
      assert.deepEqual(merge(unreadable, {}), { safe: 1 });
      assert.deepEqual(merge(Object.create(null), unreadable), { safe: 1 });
      assert.equal(Object.prototype.deliaInjected, undefined);
      assert.equal(Object.hasOwn(payload, key), true);
    });
  }

  test(`GHSA-gcqx-w48m-w2h4 (${format}): a throwing property check fails closed`, () => {
    const failure = new Error("cannot inspect target");
    const target = new Proxy({}, { has() { throw failure; } });
    assert.throws(() => merge(target, { safe: 1 }), (error) => error === failure);
  });

  test(`GHSA-gcqx-w48m-w2h4 (${format}): copying a safe key bypasses inherited setters`, () => {
    const key = Symbol("inherited setter");
    let calls = 0;
    Object.defineProperty(Object.prototype, key, {
      configurable: true,
      set() { calls += 1; },
    });
    try {
      const merged = merge({ [key]: 1 }, {});
      assert.equal(calls, 0);
      assert.deepEqual(Object.getOwnPropertyDescriptor(merged, key), {
        value: 1, writable: true, enumerable: true, configurable: true,
      });
    } finally {
      delete Object.prototype[key];
    }
  });
}

test("Svelte merge API: recursively merge options, replace arrays and preserve callbacks", () => {
  const markup = ({ content }) => ({ code: content });
  const target = {
    extensions: [".svelte"],
    compilerOptions: { dev: false, css: "external" },
    preprocess: [{ markup }],
  };
  const source = { extensions: [".custom"], compilerOptions: { dev: true } };
  const merged = deepmerge(target, source, replaceArrays);
  assert.deepEqual(merged, {
    extensions: [".custom"],
    compilerOptions: { dev: true, css: "external" },
    preprocess: [{ markup }],
  });
  assert.equal(merged.preprocess[0].markup, markup);
  assert.deepEqual(target.extensions, [".svelte"]);
  assert.equal(target.compilerOptions.dev, false);
  assert.deepEqual(source.compilerOptions, { dev: true });
});

test("Svelte plugin resolves its options through the installed merge dependency", async () => {
  const pluginRequire = createRequire(import.meta.resolve("@sveltejs/vite-plugin-svelte"));
  assert.equal(pluginRequire("deepmerge"), deepmerge);
  const markup = ({ content }) => ({ code: content });
  const config = await resolveConfig({
    configFile: false,
    plugins: [svelte({
      configFile: false,
      extensions: [".custom"],
      preprocess: [{ markup }],
      compilerOptions: { preserveWhitespace: true },
    })],
  }, "build");
  const options = config.plugins.find((plugin) => plugin.name === "vite-plugin-svelte:config").api.options;
  assert.deepEqual(options.extensions, [".custom"]);
  assert.equal(options.preprocess[0].markup, markup);
  assert.equal(options.compilerOptions.preserveWhitespace, true);
  assert.equal(options.isBuild, true);
});
