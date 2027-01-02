import assert from "node:assert/strict";
import { test } from "node:test";
import { svelte } from "@sveltejs/vite-plugin-svelte";
import { resolveConfig } from "vite";
import lock from "../package-lock.json" with { type: "json" };

test("GHSA-gcqx-w48m-w2h4: the build no longer resolves deepmerge", () => {
  for (const [path, entry] of Object.entries(lock.packages)) {
    assert.doesNotMatch(path, /(^|\/)deepmerge$/);
    assert.notEqual(entry.name, "deepmerge");
  }
});

test("Svelte options retain compiler defaults, replace arrays and preserve callbacks", async () => {
  const markup = ({ content }) => ({ code: content });
  const compilerOptions = { preserveWhitespace: true };
  const config = await resolveConfig({
    configFile: false,
    plugins: [svelte({
      configFile: false,
      extensions: [".custom"],
      preprocess: [{ markup }],
      compilerOptions,
    })],
  }, "build");
  const options = config.plugins.find((plugin) => plugin.name === "vite-plugin-svelte:config").api.options;
  assert.deepEqual(options.extensions, [".custom"]);
  assert.equal(options.preprocess[0].markup, markup);
  assert.equal(options.compilerOptions.preserveWhitespace, true);
  assert.equal(options.compilerOptions.css, "external");
  assert.deepEqual(compilerOptions, { preserveWhitespace: true });
  assert.equal(options.isBuild, true);
});
