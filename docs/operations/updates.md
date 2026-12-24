# Give a version out

Set up the update server once, then give each Windows version out with two commands. Start in `tools/release.py`.

The server is a small Cloudflare Worker, `tools/updates/worker.js`, in front of the R2 bucket `delia-releases`. Delia's one server serves it under `/updates`, beside the website ([Host the server](hosting.md)). It answers `/latest.json`, the signed list that installed apps read ([Updates](../specs/updates.md) R2); `/files/<installer>`; and `/download`, the newest installer for a new user. It cannot be written to over the web: only `tools/release.py`, with the owner's Cloudflare login, uploads. Its logs are off.

A person who takes over the server still cannot give out an update: installed apps take only a list signed with the owner's key, which never leaves the owner's Credential Manager.

## Once

On the Windows PC, from the repository root. When somebody else runs the Cloudflare account, give them [Host the server](hosting.md) in place of steps 1 and 2:

1. In the Cloudflare dashboard, turn on R2 for the account.
2. Log in, make the bucket and deploy the Worker. `deploy` prints the server's address:

   ```
   npx wrangler@4.173.1 login
   npx wrangler@4.173.1 r2 bucket create delia-releases
   npx wrangler@4.173.1 deploy --config site/wrangler.jsonc
   ```

3. Save that address with `/updates` at its end for your user, in PowerShell, and open a new terminal. It is not written into the repository:

   ```
   [Environment]::SetEnvironmentVariable("DELIA_UPDATE_URL", "https://<the address deploy printed>/updates", "User")
   ```

4. Make the signing key, then commit `shared/config/updates.json`, which now holds its public half:

   ```
   python tools/release.py keygen
   ```

   The secret half is in Credential Manager as `release-signing.cloud.lazarev.delia`. If it is lost, no installed Delia can be updated again: everyone installs a version with a new key by hand, once.

A Delia built before these steps has no updater, so its user installs the first version made after them by hand.

## Each version

With the version raised and merged ([Build](build.md#versions)), on a clean checkout of `main`:

```
python tools/release.py build
python tools/release.py publish
```

`build` makes the installer with the server's address in it and notes beside it the commit it came from. `publish` refuses an installer that this commit did not make, a commit that is not on `origin/main`, uncommitted changes, a version whose tag names another commit, and a version not newer than the server's. It uploads the installer, reads it back, uploads the signed list and pushes the tag `v<version>`. From then on installed apps find the version within a day.

A version that turns out bad is not taken back: raise the version, fix it and publish again.

## After a change to the Worker

`python -m unittest discover -s tools/tests -p test_release.py` runs its tests; then deploy it again as above. Its Wrangler is pinned in `tools/release.py` and here ([Dependencies](../architecture/dependencies.md)).
