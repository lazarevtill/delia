# The website

Change, check and publish Delia's one-page website. Start in `site/public/index.html`.

The site is static: `site/public/` holds the page, its style, its script, one font and the pictures, with nothing to build. `site/worker.js`, a small Cloudflare Worker, serves it. The page loads nothing from another host, sets no cookie, has no analytics, and its content policy in `site/public/_headers` refuses anything else. The Worker keeps no log.

## What it says

- **Only what is true on `main`.** A changed feature, platform or destination of data changes the page in the same pull request, as it changes the docs.
- **The download shows by itself.** The page says there is no installer until the Worker has the binding `UPDATES` to the update server ([Give a version out](updates.md)) and that server gives out a version. Then the page names the version and links `/download`, which the Worker passes on with `/files/`. Without the binding, or while the server does not answer, the page is as before. The binding is therefore the switch for offering Delia to the public: add it once the installer is ready for anyone ([the plan](../../plans/2026-12-24-first-public-release.md)).
- **The call at the top is made up.** It plays once by itself, unless the system asks for less motion. Its button stops it and plays it again.
- **The window's picture** is the Windows app's own page with made-up calls, `site/public/img/`, light and dark. Take it again when the Notes page changes.

Delia's shapes and colours are the brand's ([Brand identity](../brand/identity.md), [Brand colours](../brand/colours.md)), and her movement follows [Motion](../brand/motion.md), except that the check stands over her, where the red light was. `site/site.test.mjs` compares the drawing and the colours with `shared/brand/`.

## Check it

```
python -m unittest tools.tests.test_site
npx wrangler@4.173.1 dev --config site/wrangler.jsonc
```

The first runs the site's tests: the brand, every link, the download rules. The second serves the site on this computer. Look at it light, dark, at a phone's width and with reduced motion.

## Publish it

From the repository root, on `main`, with the owner's go-ahead:

```
npx wrangler@4.173.1 deploy --config site/wrangler.jsonc
```

[Host the servers](hosting.md) has the account's side and the checks. The address is the Cloudflare account's, and this repository does not name it. The page takes its own address from the request, for the link and the picture other apps show. Turn off, for that address, any Cloudflare setting that adds a script to pages or changes them: the content policy blocks such a script, and the page promises that there is no tracking.

## Source reference

The page `site/public/index.html`, `site/public/style.css`, `site/public/delia.js` and `site/public/call.js`, the not-found page `site/public/404.html`, the Worker `site/worker.js` with `site/wrangler.jsonc`, and the tests `site/site.test.mjs`, run by `tools/tests/test_site.py`.
