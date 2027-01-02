# Host the server

Put Delia's website and update server on a Cloudflare account, under one address, by hand or as infrastructure code. Start in `site/wrangler.jsonc`.

This page is the contract for whoever runs the account, a person or an agent, with nothing but this repository to read. The account and its tokens are never written here, and of the address only the README's link for readers. [The website](site.md) and [Give a version out](updates.md) say what each half does.

The server is finished. Deploy the files of one commit on `main` unchanged, record that commit where they are deployed, and propose a change here as a pull request rather than patching a copy.

## One Worker, one address

| Path | What answers |
|---|---|
| `/` and every other path | the website, `site/public/` |
| `/updates/latest.json`, `/updates/latest-mac.json`, `/updates/files/<installer>` | the update server, which installed apps ask |
| `/download`, `/download/mac` | the newest Windows installer and the newest Mac disk image, for a person's browser |

| | |
|---|---|
| Name | `delia` |
| Code | `site/worker.js`, which imports `tools/updates/worker.js`: ES modules, no package. `npx wrangler@4.176.0 deploy --config site/wrangler.jsonc --dry-run --outdir <folder>` writes them as one file without deploying |
| Settings | `site/wrangler.jsonc`, with the [Workers compatibility date](https://developers.cloudflare.com/workers/configuration/compatibility-flags/) `2026-12-16` and the bindings below |
| `ASSETS` | the files of `site/public/`, with `404-page` for what is not found; the Worker runs first for `/`, `/download`, `/download/*` and `/updates/*` |
| `RELEASES` | the R2 bucket `delia-releases`, private, with no public address of its own, protected from deletion |
| `OFFER_DOWNLOAD` | `yes`: the page shows the Windows download, for everyone, once a version was given out. Any other value hides it; the owner decides |

- **The address is for good.** The address and `/updates` are built into every installer, and an installed Delia asks no other.
- **No second address.** The Worker's `workers.dev` address and its preview addresses are off. Without an own domain, set `workers_dev` to `true` in `site/wrangler.jsonc`.
- **No logs.** Observability, log push and tail consumers stay off: [Privacy and network](../architecture/privacy.md) and the website promise it.
- **`site/public/_headers`** holds the website's security headers and must be applied. A deployment that ignores that file is not finished.

## The account's own settings

A setting of the whole zone can break the server. Exempt only this address, and ask the owner when a setting cannot be exempted.

- **`/updates/`:** the app sends `User-Agent: Delia`, runs no script and cannot answer a challenge. Bot protection, browser checks and challenge rules must let it through. `/updates/latest.json` is signed text for text, so nothing may change it, cache it or redirect it, nor the Mac's `/updates/latest-mac.json`.
- **The website:** nothing may add to the page or change it: analytics, script loaders, email hiding, tag managers. The content policy blocks what they add, and the page promises that there is no tracking.

## The upload token

`tools/release.py publish` runs on the owner's PC and the owner's Mac and uploads with Wrangler, which reads `CLOUDFLARE_API_TOKEN` and `CLOUDFLARE_ACCOUNT_ID`. No `wrangler login` is needed with them. Give it the narrowest token with which `wrangler r2 object put delia-releases/<file> --remote` works, kept in the account's secret store. Wrangler uses Cloudflare's REST API, which does not take R2's tokens for a single bucket, so this one reaches every bucket of the account.

Whoever hosts the server never makes, asks for or stores a signing key, never writes `latest.json` or `latest-mac.json`, and never publishes a version: an update goes to every user.

## Check it

The files of a version are the owner's, so use a test file of your own, `files/test.exe` in the bucket, of about 1 MB, and delete it afterwards. Send `User-Agent: Delia` to `/updates/`.

| Request | Answer |
|---|---|
| `GET /` | 200, once a version was given out with its number and the Windows download, `Cache-Control: no-cache`, the `Content-Security-Policy` of `site/public/_headers`, no `Set-Cookie` |
| the page's HTML | `site/public/index.html`, but for the address in `og:image`, one added canonical link and, once a version was given out, the parts marked `data-released` in place of those marked `data-unreleased` |
| `GET /fonts/google-sans-flex-rounded.woff2` | 200, `immutable` |
| `GET /nope` | 404, the page of `site/public/404.html` |
| `GET /updates/latest.json`, `GET /updates/latest-mac.json` | the newest version's list; 404, `text/plain`, until the first version for that system |
| `GET /updates/files/test.exe` | 200, the same SHA-256 as the file |
| the same with `Range: bytes=1000-` | 206, `Content-Range`, the bytes from 1000 on |
| `HEAD /updates/files/test.exe` | 200, `Content-Length`, no body |
| `PUT /updates/latest.json` | 405 |
| `GET /updates/anything-else` | 404, `text/plain` |
| `GET /download`, `GET /download/mac` | 302 to the newest installer under `/updates/files/`; 404, `text/plain`, until the first version for that system |

Open the website once, light and dark: the browser's console shows no error.

## Report to the owner

- the commit deployed and the answers above
- each zone setting that was changed or stands in the way
- how the owner loads the two token values for one session in PowerShell, without printing them

The owner's next steps are [Windows, once](updates.md#windows-once) and [Mac, once](updates.md#mac-once).

## Source reference

The Worker `site/worker.js` and the update server it imports, `tools/updates/worker.js`; the settings `site/wrangler.jsonc`; the page in `site/public/`; and the tests `site/site.test.mjs` and `tools/updates/worker.test.mjs`.
