# Privacy and network

Every host Delia's checked-in model manifests use and what each one receives. Network code: `apps/windows/crates/delia-net` and `tools/delialib/models.py`.

## Destinations

Delia sends no telemetry and no analytics. The app's model downloads use these hosts:

| Host | When | What it receives |
|---|---|---|
| `huggingface.co` | Setup downloads a model file ([Model downloads](../specs/models.md)). | A GET of a pinned model URL from `shared/config/models.json`, with User-Agent `Delia/<version>`. No call content, no account and no identifier is sent. |
| `*.hf.co` | `huggingface.co` redirects a large file to its download servers, for example `us.aws.cdn.hf.co`. | A GET of the address `huggingface.co` redirected to, for a pinned model URL, with User-Agent `Delia/<version>`. No call content, no account and no identifier is sent. |
| The certificate authorities of those hosts: the revocation addresses in their certificates | Windows checks a download host's certificate. | Windows' own check that the certificate is not revoked, by its serial number, and a missing intermediate certificate when the chain needs one. No call content, no account and no identifier is sent. |

## Model-fetching tool

The `models` command in `tools/delialib/models.py` downloads files for hardware tests and the bench from the selected model manifest, defaulting to `shared/config/models-mac.json`. The checked-in manifests use the Hugging Face hosts above. The tool uses Python's standard `urllib` client and user agent, with its proxy and redirect behavior; it does not enforce the app's R2 redirect-host allowlist. It sends no call content.

## Proxies

A proxy set in the environment variable `ALL_PROXY`, `HTTPS_PROXY` or `HTTP_PROXY` carries these requests, else the proxy set by hand in the Windows proxy settings. It sees the host names; the requests themselves stay encrypted.
