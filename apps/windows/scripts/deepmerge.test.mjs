import assert from "node:assert/strict";
import { createRequire } from "node:module";
import { test } from "node:test";
import { svelte } from "@sveltejs/vite-plugin-svelte";
import { resolveConfig } from "vite";

// Resolve the plugin's dependency even when npm nests the scoped override.
const deepmerge = createRequire(import.meta.resolve("@sveltejs/vite-plugin-svelte"))("deepmerge");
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
