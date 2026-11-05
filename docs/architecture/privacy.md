# Privacy and network

App-owned requests in `apps/windows/crates/delia-net/src/download.rs`, their destinations in `shared/config/models.json`, and the client settings in `shared/config/net.json`.

## Destinations

The Windows app's explicit HTTP client downloads models. It sends no call content, account id, telemetry or analytics. Mac has no network client. Neither app implements calendar access, summaries, update checks or an MCP server.

| Host | When | What it receives |
|---|---|---|
| `huggingface.co` | Setup downloads a model file ([Model downloads](../specs/models.md)). | A GET of a pinned model URL, with User-Agent `Delia/<version>`. |
| `*.hf.co` | A model host redirects to an allowed download host. | A GET of the redirect URL, which may contain a signed query, with the same User-Agent. The rule also allows the base host `hf.co`. |

The manifest allows these redirect hosts; it does not predict which one a server will choose. The client accepts at most two redirects and requires HTTPS. Its test-only client accepts loopback HTTP without a proxy.

TLS validation uses the Windows certificate store through `RootCerts::PlatformVerifier`. Certificate validation can cause OS requests for revocation or missing intermediate certificates. Their destinations depend on the certificate chain, not the model host allowlist.

This table describes Delia's own HTTP calls. It is not a process-level network filter or a measured inventory of OS and WebView2 traffic. Development also uses the Vite server, and the optional UI run check uses a local WebView2 DevTools port ([Windows](../platforms/windows.md)).

## Proxies

The client asks ureq for `ALL_PROXY`, `HTTPS_PROXY` or `HTTP_PROXY`, falling back to the static Windows proxy settings. An automatic proxy script is not used. An ordinary tunnel sees the destination host while HTTPS protects the request. A TLS-inspecting proxy trusted by the Windows certificate store can also read the request and response.

## Local data

Audio, transcripts and voice prints stay in the data folder. Markdown export writes to the path the user chooses. There is no upload path for them. A voice print is voice-derived data, not a verified identity or an anonymity guarantee ([Voice prints](../specs/voice-prints.md)). Logs are local stderr diagnostics, without a general redaction layer ([Storage](storage.md)).
