# Privacy and network

Every host Delia contacts and what each one receives. Only `apps/windows/crates/delia-net` goes on the network.

## Destinations

Delia sends no telemetry and no analytics. These are the only hosts it contacts:

| Host | When | What it receives |
|---|---|---|
| `huggingface.co` | Setup downloads a model file ([Model downloads](../specs/models.md)). | A GET of a pinned model URL from `shared/config/models.json`, with User-Agent `Delia/<version>`. No call content, no account and no identifier is sent. |
| `*.hf.co` | `huggingface.co` redirects a large file to its download servers, for example `us.aws.cdn.hf.co`. | A GET of the address `huggingface.co` redirected to, for a pinned model URL, with User-Agent `Delia/<version>`. No call content, no account and no identifier is sent. |
| The certificate authorities of those hosts: the revocation addresses in their certificates | Windows checks a download host's certificate. | Windows' own check that the certificate is not revoked, by its serial number, and a missing intermediate certificate when the chain needs one. No call content, no account and no identifier is sent. |

## Proxies

A proxy set in the environment variable `ALL_PROXY`, `HTTPS_PROXY` or `HTTP_PROXY` carries these requests, else the proxy set by hand in the Windows proxy settings. It sees the host names; the requests themselves stay encrypted.
