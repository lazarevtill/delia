# deepmerge 4.3.1 patch

Vendored npm source and bundles in `index.js`, `dist/cjs.js` and `dist/umd.js`, used only by the Windows Svelte build.

Checked 2026-11-04. Source: the exact [npm 4.3.1 tarball](https://registry.npmjs.org/deepmerge/-/deepmerge-4.3.1.tgz), published 2023-03-16. Its SHA-512 matches both npm's `dist.integrity` and `apps/windows/package-lock.json` at `2e28c76^`; the lockfile has no SHA-1, so SHA-1 was checked against npm's `dist.shasum`:

- SHA-1: `44b5f2147cd3b00d4b56137685966f26fd25dd4a`
- Integrity: `sha512-3sUqbMEc77XqpdNO7FRyRog+eW3ph+GYCbj+rK+uYyRMuwsVy0rMiVtPn+QJlKFvWP/1PYpapqYn0Me2knFn+A==`

[GHSA-gcqx-w48m-w2h4](https://github.com/advisories/GHSA-gcqx-w48m-w2h4) concerns the returned object's prototype, not global `Object.prototype`: the source guard depends on the target's shape and the target-copy loop has no guard. A null-prototype target, a nested null/primitive placeholder or an own `__proto__` key can bypass it.

The same small patch is applied to the source and both shipped bundles, following [upstream issue 273](https://github.com/TehShrike/deepmerge/issues/273):

- Reject `__proto__`, `constructor` and `prototype` before reading, copying or merging them in either loop.
- Write own data properties with `Object.defineProperty` to avoid inherited setters.
- Handle primitive targets explicitly; let a throwing object-property check abort the merge instead of treating it as a safe, absent key.

The only manifest change removes `devDependencies`: npm installs these obsolete upstream development tools for an in-repository file link, although the build uses the self-contained CommonJS bundle. The exact original manifest is retained in `package.upstream.json`; the package name, version, entry point, scripts and all other fields in `package.json` are unchanged. All other tarball files, including the MIT copyright and terms in `license.txt`, are unchanged. `NOTICE.md` covers linked binary libraries, ported Coucou code and models; this build-only dependency retains its notice here in `license.txt`.

The override is `file:./vendor/deepmerge` under `@sveltejs/vite-plugin-svelte`. The lockfile links `node_modules/deepmerge` to `vendor/deepmerge`. npm 11.12.1 initially resolved this nested relative override inside the plugin directory; correcting the lock target before `npm install` avoids that resolution bug. `npm ci` and the integration test verify the committed resolution.

From `apps/windows`, run `node --test scripts/deepmerge.test.mjs`. It tests both bundles, dangerous keys on target and source, nested placeholders, arrays, throwing checks, inherited setters and the Svelte plugin's actual dependency resolution. The unpatched 4.3.1 must fail the security cases; the patched copy must pass.
