# Privacy and network

App-owned requests in `apps/windows/crates/delia-net/src/download.rs` and the Mac library `apps/mac/Packages/DeliaKit/Sources/DeliaNet`, the model-fetching tool `tools/delialib/models.py`, their manifests `shared/config/models.json` and `shared/config/models-mac.json`, client settings in `shared/config/net.json`, local Mac loading in `apps/mac/Packages/DeliaKit/Sources/DeliaSpeech/ParakeetEngine.swift`, and the Windows log writer `apps/windows/crates/delia-core/src/log.rs`.

## Destinations

The Windows app's explicit HTTP client downloads models. It sends no call content, account id, telemetry or analytics. The Mac app's only network requests are its model steps' downloads ([Guided setup](../specs/setup.md) R21), through the DeliaNet library: GETs of the pinned files of `models-mac.json`, from the same hosts by the same rules, sending nothing about the user or their calls. The Mac speech module loads local models through FluidAudio with its model hub offline and its logger set once to `.fault` with the console mirror off, before loading. It never calls FluidAudio's download or automatic model-loading recovery methods. Neither app implements calendar access, summaries, update checks or an MCP server.

| Host | When | What it receives |
|---|---|---|
| `huggingface.co` | Setup downloads a model file ([Model downloads](../specs/models.md)). | A GET of a pinned model URL, with User-Agent `Delia/<version>`, and the byte range still missing when it resumes a cut-off download. |
| The summary engine's host, the one the user set | The user clicks Check for an engine in Settings ([Summary and follow-ups](../specs/summary.md) R13), or writes a note's summary or a follow-up (R14, R15). | For the check, a POST of the fixed check line of `shared/config/summary.json`; for a summary or a follow-up, the note's title, its people and agenda, My notes and transcript with its speakers' names, and for a follow-up the note's summary, with the prompt of `summary.json`; each with the model name, the engine's key when one is saved for that host, and the User-Agent. An `http` engine on this computer or the user's own network is reached directly; any other only over `https`, through the proxy model downloads use (R8). |
| The summary engine's host, for a question | The user clicks Ask on Home ([Ask anything](../specs/ask.md) R3). | The question and, of the newest calls the page names before the click, their titles, starts, lengths, people, agendas, My notes, summaries and, for a call without one, its transcript. |
| `*.hf.co` | A model host redirects to an allowed download host. | A GET of the redirect URL, which may contain a signed query, with the same User-Agent and range. The rule also allows the base host `hf.co`. |

The manifest allows these redirect hosts; it does not predict which one a server will choose. The client accepts at most two redirects and requires HTTPS. Its test-only client accepts loopback HTTP without a proxy. DeliaNet sends the User-Agent it is given (`Delia` in `shared/config/net.json`) and `Accept-Language: *` in place of the user's languages; only its test initializer reaches a loopback HTTP server.

TLS validation uses the Windows certificate store through `RootCerts::PlatformVerifier`; DeliaNet uses URLSession's validation against the macOS system trust store. Certificate validation can cause OS requests for revocation or missing intermediate certificates. Their destinations depend on the certificate chain, not the model host allowlist.

This table describes Delia's own HTTP calls. It is not a process-level network filter or a measured inventory of OS and WebView2 traffic. Development also uses the Vite server, and the optional UI run check uses a local WebView2 DevTools port ([Windows](../platforms/windows.md)).

## Model-fetching tool

The `models` command in `tools/delialib/models.py` downloads files for hardware tests and the bench from the selected model manifest, defaulting to `shared/config/models.json` on Windows and `shared/config/models-mac.json` elsewhere. The checked-in manifests use the Hugging Face hosts above. The tool uses Python's standard `urllib` client and user agent, with its proxy and redirect behavior; it does not enforce the app's R2 redirect-host allowlist. It sends no call content.

## Proxies

The Windows client asks ureq for `ALL_PROXY`, `HTTPS_PROXY` or `HTTP_PROXY`, falling back to the static Windows proxy settings. An automatic proxy script is not used. An ordinary tunnel sees the destination host while HTTPS protects the request. A TLS-inspecting proxy trusted by the Windows certificate store can also read the request and response.

DeliaNet uses the proxy configured in macOS network settings, as URLSession applies it, and does not read the proxy environment variables. Each transfer has its own ephemeral session without a URL cache, cookies or stored credentials, invalidated when the transfer ends. A TLS-inspecting proxy trusted by the macOS trust store can read the request and response.

## Secrets

A summary engine's key is the one secret Delia keeps. On Windows it lives in Credential Manager, named `summary-<engine>.cloud.lazarev.delia`, and nowhere else ([Summary and follow-ups](../specs/summary.md) R9). It is saved with the host it was typed for and goes only to that host: a change of the engine's base URL to another host removes it, and a host changed by hand in `settings.json` gets no key (R12).

## Local data

Audio, transcripts, the user's My notes and voice prints stay in the data folder. Markdown export writes to the path the user chooses. There is no upload path for them. With the AI apps switch on, `delia-mcp.exe` hands an AI app that started it the titles, My notes, summaries and transcripts of the ready calls it asks for, over standard input and output; it opens no network connection itself, and what the app does with them, such as sending them to its own provider, is up to the app ([Local MCP server](../specs/mcp.md)). A voice print is voice-derived data, not a verified identity or an anonymity guarantee ([Voice prints](../specs/voice-prints.md)). The log holds none of them (Logging below).

## Logging

The Windows app writes `delia.log` ([Storage](storage.md)) only through `delia_core::log`: a fixed event text and safe fields, that is error codes, warning kinds, counts and durations. Call content, note titles and text, My notes, note ids, paths, device names, URLs, secrets and the text of an error never reach it:

- A field takes only a number, a duration, a text written in the source (a code or a kind), or an I/O error, logged as its kind and its OS error code. A string made at run time is not a field, so a path or a name cannot be passed.
- A device that does not open is logged with its source and a code (`no-device`, `no-answer`, `format`, `device`), and a startup failure with the catalog key of its dialog (`error.data-folder`, `error.notes-folder`, `error.unexpected`); the dialog itself names the folder and what Windows said.
- An error whose only text is its own, such as a speech engine's or the window's, is logged by its event alone, since that text can name the model's files or the data folder.
- Any other write to the error output fails the workspace's `clippy::print_stderr` lint in `apps/windows/Cargo.toml`; only tests may print (`apps/windows/clippy.toml`).

`delia.log` is the process's error output, so a panic's message and whatever a native library such as sherpa-onnx or ONNX Runtime prints there land in it too, outside these fields.
