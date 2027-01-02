import assert from "node:assert/strict";
import { test } from "node:test";
import { svelte } from "@sveltejs/vite-plugin-svelte";
import { build, resolveConfig } from "vite";
import { fileURLToPath } from "node:url";
import { each, S } from "../ui/src/lib/strings.ts";
import lock from "../package-lock.json" with { type: "json" };

// The real UI uses S through static property reads. An entry that asks for a single label should only pay for it.
test("Vite drops unused catalog accessors while retaining the requested translations", async () => {
  const entry = "virtual:one-label";
  const catalog = fileURLToPath(new URL("../ui/src/lib/strings.ts", import.meta.url));
  const result = await build({
    configFile: false,
    logLevel: "silent",
    plugins: [{
      name: "one-label",
      resolveId(id) {
        if (id === entry) return "\0" + id;
        if (id === "delia-labels") return catalog;
      },
      load(id) {
        if (id === "\0" + entry) return 'import { S } from "delia-labels"; console.log(S.mcpOpenDraft())';
      },
    }],
    build: { write: false, rolldownOptions: { input: { example: entry } } },
  });
  const js = result.output.filter((item) => item.type === "chunk").map((chunk) => chunk.code).join("");
  for (const text of each(S.mcpOpenDraft)) assert.ok(js.includes(text));
  assert.ok(!js.includes(S.mcpAppClaudeCode()));
});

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
