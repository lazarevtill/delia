# Host the servers

Put the update server and the website on a Cloudflare account, by hand or as infrastructure code. Start in `tools/updates/wrangler.jsonc` and `site/wrangler.jsonc`.

This page is the contract for whoever runs the account, a person or an agent, with nothing but this repository to read. The addresses, the account and its tokens belong to that account and are never written here. [Give a version out](updates.md) and [The website](site.md) say what each server does.

Both are finished. Deploy the files of one commit on `main` unchanged, record that commit where they are deployed, and propose a change here as a pull request rather than patching a copy.

## The two Workers

| | Update server | Website |
|---|---|---|
| Name | `delia-updates` | `delia-site` |
| Code | `tools/updates/worker.js`, one ES module | `site/worker.js`, one ES module, and the files of `site/public/` |
| Settings | `tools/updates/wrangler.jsonc` | `site/wrangler.jsonc` |
| Bindings | `RELEASES`: the R2 bucket `delia-releases` | `ASSETS`: `site/public/`, with `404-page` for what is not found; the Worker runs first for `/`, `/download` and `/files/*` |
| Needs the other | no | no |

- **One address each.** With an own domain, turn off the Worker's `workers.dev` address. Preview addresses are off for both.
- **No logs.** Observability, log push and tail consumers stay off: [Privacy and network](../architecture/privacy.md) and the website promise it.
- **The bucket is private:** no public address of its own, and protected from deletion.
- **The update server's address is for good.** It is built into every installer, and an installed Delia asks no other.
- **`site/public/_headers`** holds the website's security headers and must be applied. A deployment that ignores that file is not finished.

## The website's download is off

The website offers the Windows installer once it has a service binding `UPDATES` to `delia-updates`. That offers Delia to everyone, so the owner decides when. Deploy without it.

## The account's own settings

A setting of the whole zone can break either server. Exempt only these two addresses, and ask the owner when a setting cannot be exempted.

- **Update server:** the app sends `User-Agent: Delia`, runs no script and cannot answer a challenge. Bot protection, browser checks and challenge rules must let it through. `/latest.json` is signed byte for byte, so nothing may change it, cache it or redirect it.
- **Website:** nothing may add to the page or change it: analytics, script loaders, email hiding, tag managers. The content policy blocks what they add, and the page promises that there is no tracking.

## The upload token

`tools/release.py publish` runs on the owner's PC and uploads with Wrangler, which reads `CLOUDFLARE_API_TOKEN` and `CLOUDFLARE_ACCOUNT_ID`. Give it the narrowest token with which `wrangler r2 object put delia-releases/<file> --remote` works, for that bucket only, kept in the account's secret store.

Whoever hosts the servers never makes, asks for or stores the signing key, never writes `latest.json`, and never publishes a version: an update goes to every user.

## Check them

Update server, with `User-Agent: Delia`. Before the first version there is no list, so use a test file `files/test.exe` of about 1 MB, and delete it afterwards.

| Request | Answer |
|---|---|
| `GET /latest.json` | 404 from the Worker, `text/plain`, until the first version |
| `GET /files/test.exe` | 200, the same SHA-256 as the file |
| the same with `Range: bytes=1000-` | 206, `Content-Range`, the bytes from 1000 on |
| `HEAD /files/test.exe` | 200, `Content-Length`, no body |
| `PUT /latest.json` | 405 |
| `GET /anything-else` | 404 |

Website:

| Request | Answer |
|---|---|
| `GET /` | 200, `Cache-Control: no-cache`, the `Content-Security-Policy` of `site/public/_headers`, no `Set-Cookie` |
| the page's HTML | `site/public/index.html`, but for the address in `og:image` and one added canonical link |
| `GET /fonts/google-sans-flex-rounded.woff2` | 200, `immutable` |
| `GET /nope` | 404, the page of `site/public/404.html` |
| `GET /download` | 404 without the `UPDATES` binding |

Open the website once, light and dark: the browser's console shows no error.

## Report to the owner

- the commit deployed and the answers above
- each zone setting that was changed or stands in the way
- how the owner loads the two token values for one session in PowerShell, without printing them
- the change that adds the `UPDATES` binding

The owner's next step is step 3 of [Give a version out](updates.md#once).

## Source reference

The Workers `tools/updates/worker.js` and `site/worker.js`, their settings beside them, the page in `site/public/`, and their tests `tools/updates/worker.test.mjs` and `site/site.test.mjs`.
