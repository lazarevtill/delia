# Privacy and network

App-owned requests in `apps/windows/crates/delia-net/src/download.rs` and the Mac library `apps/mac/Packages/DeliaKit/Sources/DeliaNet`, the model-fetching tool `tools/delialib/models.py`, their manifests `shared/config/models.json` and `shared/config/models-mac.json`, client settings in `shared/config/net.json`, and local Mac loading in `apps/mac/Packages/DeliaKit/Sources/DeliaSpeech/ParakeetEngine.swift`.

## Destinations

The Windows app's explicit HTTP client downloads models. It sends no call content, account id, telemetry or analytics. The Mac app makes no network request. The DeliaNet library in its packages downloads models from the same hosts by the same rules, sending nothing about the user or their calls, but the app does not link it. The Mac speech module loads local models through FluidAudio with its model hub offline and its logger set once to `.fault` with the console mirror off, before loading. It never calls FluidAudio's download or automatic model-loading recovery methods. Neither app implements calendar access, summaries, update checks or an MCP server.

| Host | When | What it receives |
|---|---|---|
| `huggingface.co` | Setup downloads a model file ([Model downloads](../specs/models.md)). | A GET of a pinned model URL, with User-Agent `Delia/<version>`. |
| `*.hf.co` | A model host redirects to an allowed download host. | A GET of the redirect URL, which may contain a signed query, with the same User-Agent. The rule also allows the base host `hf.co`. |

The manifest allows these redirect hosts; it does not predict which one a server will choose. The client accepts at most two redirects and requires HTTPS. Its test-only client accepts loopback HTTP without a proxy. DeliaNet sends the User-Agent it is given (`Delia` in `shared/config/net.json`) and `Accept-Language: *` in place of the user's languages; only its test initializer reaches a loopback HTTP server.

TLS validation uses the Windows certificate store through `RootCerts::PlatformVerifier`; DeliaNet uses URLSession's validation against the macOS system trust store. Certificate validation can cause OS requests for revocation or missing intermediate certificates. Their destinations depend on the certificate chain, not the model host allowlist.

This table describes Delia's own HTTP calls. It is not a process-level network filter or a measured inventory of OS and WebView2 traffic. Development also uses the Vite server, and the optional UI run check uses a local WebView2 DevTools port ([Windows](../platforms/windows.md)).

## Model-fetching tool

The `models` command in `tools/delialib/models.py` downloads files for hardware tests and the bench from the selected model manifest, defaulting to `shared/config/models-mac.json`. The checked-in manifests use the Hugging Face hosts above. The tool uses Python's standard `urllib` client and user agent, with its proxy and redirect behavior; it does not enforce the app's R2 redirect-host allowlist. It sends no call content.

## Proxies

The Windows client asks ureq for `ALL_PROXY`, `HTTPS_PROXY` or `HTTP_PROXY`, falling back to the static Windows proxy settings. An automatic proxy script is not used. An ordinary tunnel sees the destination host while HTTPS protects the request. A TLS-inspecting proxy trusted by the Windows certificate store can also read the request and response.

DeliaNet uses the proxy configured in macOS network settings, as URLSession applies it, and does not read the proxy environment variables. Each transfer has its own ephemeral session without a URL cache, cookies or stored credentials, invalidated when the transfer ends. A TLS-inspecting proxy trusted by the macOS trust store can read the request and response.

## Local data

Audio, transcripts, the user's My notes and voice prints stay in the data folder. Markdown export writes to the path the user chooses. There is no upload path for them. A voice print is voice-derived data, not a verified identity or an anonymity guarantee ([Voice prints](../specs/voice-prints.md)). Logs are local stderr diagnostics, without a general redaction layer ([Storage](storage.md)).
