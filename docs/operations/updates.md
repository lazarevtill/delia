# Give a version out

Set up the update server once, then give each Windows or Mac version out with two commands. Start in `tools/release.py`.

The server is a small Cloudflare Worker, `tools/updates/worker.js`, in front of the R2 bucket `delia-releases`. Delia's one server serves it under `/updates`, beside the website ([Host the server](hosting.md)). It answers `/latest.json` and `/latest-mac.json`, the lists that installed apps read ([Updates](../specs/updates.md) R2); `/files/<installer>`; and `/download` and `/download/mac`, the newest installer for a new user. It cannot be written to over the web: only `tools/release.py`, with the owner's Cloudflare login, uploads. Its logs are off.

A person who takes over the server still cannot give out an update. Windows apps take only a list signed with the owner's key, which the owner keeps in Credential Manager and, as a copy, in a secret store of their own. Mac apps take only a disk image and an app signed with the owner's Developer ID, whose key never leaves the Mac's Keychain.

## The server, once

On either computer, from the repository root. When somebody else runs the Cloudflare account, give them [Host the server](hosting.md) in place of these steps:

1. In the Cloudflare dashboard, turn on R2 for the account.
2. Log in, make the bucket and deploy the Worker:

   ```
   npx wrangler@4.173.1 login
   npx wrangler@4.173.1 r2 bucket create delia-releases
   npx wrangler@4.173.1 deploy --config site/wrangler.jsonc
   ```

3. Give the Worker its address: in the dashboard, add an own domain under the Worker's Settings › Domains & Routes. Without one, set `workers_dev` to `true` in `site/wrangler.jsonc` before `deploy`, which then prints the address.

No code or setting in the repository holds the address: each computer that builds a version keeps it, with `/updates` at its end, in `DELIA_UPDATE_URL`, as below. A Delia built before its computer was set up has no updater, so its user installs the first version made after by hand.

## Windows, once

1. Save the address for your user, in PowerShell, and open a new terminal:

   ```
   [Environment]::SetEnvironmentVariable("DELIA_UPDATE_URL", "https://<the server's address>/updates", "User")
   ```

2. Make the signing key, then commit `shared/config/updates.json`, which now holds its public half:

   ```
   python tools/release.py keygen
   ```

   The secret half is in Credential Manager as `release-signing.cloud.lazarev.delia`. Put a copy into your own secret store at once, never into a file, a chat or this repository: if the key is lost, no installed Windows Delia can be updated again, and everyone installs a version with a new key by hand, once. Whoever can read the copy can sign an update, so give nobody else access to it.

## Mac, once

It needs a paid Apple Developer Program membership.

1. In Xcode, Settings › Accounts, add the Apple Account; then under Manage Certificates add a **Developer ID Application** certificate. Only the account's holder can make one. It goes into the login Keychain, and the Keychain may hold only one.
2. Give Apple's notary a login. Make an app-specific password at [account.apple.com](https://account.apple.com), then run this; it asks for that password and keeps it in the Keychain:

   ```
   xcrun notarytool store-credentials delia-notary --apple-id <your Apple Account> --team-id <your team id>
   ```

3. Add the server's address to your shell profile, and open a new terminal:

   ```
   export DELIA_UPDATE_URL="https://<the server's address>/updates"
   ```

Keep the same Apple team for good: an installed Delia takes only updates of the team that signed it, and macOS keeps its permissions for that team alone. A renewed certificate of the same team changes nothing. The first Developer ID version is a new app to macOS for anyone who has a build signed another way, so it asks once more for the microphone, the call's sound and the calendar.

## Each version

With the version raised and merged ([Build](build.md#versions)), on a clean checkout of `main`, on the Windows PC with `python` and on the Mac with `python3`:

```
python tools/release.py build
python tools/release.py publish
```

`build` makes the installer with the server's address in it and notes beside it the commit it came from. On the Mac it builds the Release app, signs llama.cpp's server, the helper for AI apps and the app with the Developer ID and Hardened Runtime, runs both of them signed, and makes `_prive/release/Delia_<version>_arm64.dmg`, which Apple notarizes; the notary's answer can take some minutes. An image Apple refuses stops the build: `xcrun notarytool log <id> --keychain-profile delia-notary` says why.

`publish` needs a Cloudflare login: `CLOUDFLARE_API_TOKEN` and `CLOUDFLARE_ACCOUNT_ID` in the terminal's environment ([the upload token](hosting.md#the-upload-token)), or `npx wrangler@4.173.1 login`. It refuses an installer that this commit did not make, a commit that is not on `origin/main`, uncommitted changes, a version whose tag names another commit, and a version not newer than the server's. It uploads the installer, reads it back, uploads the list and pushes the tag, `v<version>` for Windows and `mac-v<version>` for the Mac. From then on installed apps find the version within a day.

A version that turns out bad is not taken back: raise the version, fix it and publish again.

## After a change to the Worker

`python -m unittest discover -s tools/tests -p test_release.py` runs its tests; then deploy it again as above, before a version that needs the change is published. Its Wrangler is pinned in `tools/release.py` and here ([Dependencies](../architecture/dependencies.md)).
