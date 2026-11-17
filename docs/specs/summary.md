# Summary and follow-ups

What a summary or a follow-up of a note asks the engine the user chose, and what its answer means: the request builder in `apps/windows/crates/delia-core/src/summary.rs`, the wire rules in `apps/windows/crates/delia-net/src/summary.rs`, a note's summary file in `apps/windows/crates/delia-store/src/summary_file.rs` and `apps/windows/crates/delia-store/src/notes.rs`, the engines, prompt and limits in `shared/config/summary.json` and the fixtures in `shared/fixtures/summary/`.

Windows implements these rules, replayed against the fixtures, and keeps a note's summary file; no part of the app sends a request yet. The [phase 3 plan](../../plans/2026-11-17-phase-3-windows-summary.md) adds the client, the key, the runner and the pages. The Mac has none of it yet (`shared/fixtures/pending.json`).

## What the user sees

Nothing yet: the rules below are the contract the app's summary and follow-ups will be built on.

## Rules

- **R1** A request carries, in this order and separated by a blank line: the note's title as `Title: <title>`; My notes, as `My notes:` and on the next line the user's text from the start of its first line with text to its last text, as the Markdown export takes it ([Note file](note.md) R4), left out when it holds no text; for a follow-up, the note's summary, as `Summary:` and its trimmed text, left out when there is none or it is blank; and the transcript, as `Transcript:` and one line per transcript line, `<speaker's name> (<m:ss>): <text>`, its start written as the export writes it, left out when the note has no line. A note with neither a transcript line nor My notes gives no request (`nothing`). The labels are `prompt.labels` of `shared/config/summary.json`.
- **R2** The request's system text is `prompt.system`, a blank line, then the instructions of the chosen template (`prompt.templates`) for a summary, or of the chosen follow-up (`prompt.followUps`). The shared text asks for the language most of the transcript is in, Markdown, and no fact beyond what the request holds; the templates build their key points on the user's own notes and write action items as a task list.
- **R3** When the user's text of R1 is longer than the engine's `maxRequestChars`, counted in Unicode characters, and the note has transcript lines, the transcript is read in parts first. The lines are taken in order into parts whose text, the lines joined by line breaks, is at most `partShare` of `maxRequestChars`; a line longer than that is a part of its own and is never cut. Part `i` of `n` is a request of its own, with the system text `prompt.partSystem` and the user's text `Title: <title>`, a blank line, `Transcript, part i of n:` and its lines. The last request is R1's without the transcript: in its place, `Notes on the transcript, part by part:`, a blank line, and each part's trimmed answer under `Part i of n:`, separated by blank lines, with R2's system text. When that request is still longer than `maxRequestChars`, there is no request (`tooLong`).
- **R4** An engine of the `anthropic` protocol gets a POST of R2's system text and R1's user text to its base URL plus `anthropic.path`, with the headers `content-type: application/json`, `anthropic-version` (`anthropic.version`) and, when the engine has a key, `x-api-key`. The body names the model, `max_tokens` (`anthropic.maxTokens`), the system text, one user message, and `output_config.effort` (`anthropic.effort`) unless that is empty. For a model `anthropic.fallback.models` lists, the body also asks for the server-side fallback (`fallbacks`, `anthropic.fallback.value`) with its beta header (`anthropic-beta`).
- **R5** An engine of the `openai` protocol gets a POST to its base URL plus `openai.path`, with `content-type: application/json` and, when the engine has a key, `authorization: Bearer <key>`. The body names the model and two messages, the system text as `system` and R1's text as `user`.
- **R6** An answer with a 2xx status is the summary: the `text` blocks of `content`, joined, for `anthropic`, and `choices[0].message.content` for `openai`, trimmed. It is no summary when the engine refused (`stop_reason` `refusal`, a nonblank `message.refusal`, or `finish_reason` `content_filter`: `refused`), when it stopped at its length limit (`max_tokens` or `length`: `cut`), when no text is left (`empty`), or when the body is not that shape (`invalid`). Any other status is a failure: 3xx `redirect`, 401 and 403 `unauthorized`, 404 `notFound`, 429 `rateLimited`, 500 and above `server`, any other `rejected`. A failure keeps the engine's own message, `error.message` of a JSON body, trimmed, with every copy of the request's key replaced by `***`, then cut to `detailChars` characters, so the page can show it and an echoed key never stays in it; nothing else of the body is kept.
- **R7** An engine's base URL is used trimmed, with its scheme in lower case and no slash at the end. It is refused when it is not a URL with a host (`invalid`), when its scheme is neither `https` nor `http` (`scheme`), when it holds a user name or password (`userinfo`) or a query or fragment (`query`), and when it is `http` to a host other than `localhost`, a loopback, private or link-local IPv4 address, or a loopback, unique-local or link-local IPv6 address (`insecure`), so a key and a transcript cross a network in the clear only inside the user's own.
- **R10** A note's summary and the latest answer of each follow-up are kept in `summary.json` in the note's folder, beside the note file, whose schema stays as it is: `{"version": 1, "summary": {"text", "template", "preset", "model", "createdMs"} | null, "followUps": {"<follow-up id>": {"text", "preset", "model", "createdMs"}}}`, indented JSON with a final newline, written whole as the note file is ([Storage](../architecture/storage.md)). Every text holds more than white space, every id is lower-case letters and hyphens, no time is negative; the model may be empty, as a local server needs none. A file of another shape is not valid, and a save that would write one is refused, leaving the earlier file as it was. The file goes with the note's folder.
- **R11** A note with no `summary.json` has no summary. One this version cannot read is renamed to `summary.json.bad`, replacing an earlier one, and the note has no summary until the next save. One whose `version` is higher than 1, written by a newer Delia, is left as it is: the note shows no summary, and a save that would replace it is refused.

## Settings and defaults

`shared/config/summary.json`:

| Key | Default | Meaning |
|---|---|---|
| `presets` | `anthropic`, `openai`, `litellm`, `llamacpp`, `ollama`, `lmstudio`, `custom` | Each engine's `protocol` (R4, R5), default `baseUrl` (R7) and `model`, whether it needs a `key`, and `maxRequestChars` (R3): 400,000 for the two cloud engines, 24,000 for the local servers and a custom one. |
| `anthropic.path`, `anthropic.version`, `anthropic.maxTokens`, `anthropic.effort` | `/v1/messages`, `2026-10-21`, 16000, `medium` | The Messages API request (R4). |
| `anthropic.fallback` | beta `server-side-fallback-2026-07-01`, value `default`, five models | The server-side fallback a refused request takes on the models that offer it (R4). |
| `openai.path` | `/chat/completions` | The chat completions request (R5). |
| `partShare` | 0.8 | The share of `maxRequestChars` a part's transcript may take (R3). |
| `detailChars` | 500 | How much of an engine's error message is kept (R6). |
| `prompt` | | The system texts, the labels, the templates `general`, `one-on-one` and `standup`, and the follow-ups `actions` and `email` (R1 to R3). |

## Fixtures

`shared/fixtures/summary/`, replayed by the Windows tests; the Mac has them pending:

- `request.json` (R1 to R3): `{"rules", "prompt": {"system", "partSystem", "labels"}, "cases": [{"name", "rules", "instructions", "maxRequestChars", "partShare", "note": {"title", "myNotes", "lines": [{"speaker", "startMs", "text"}], "summary"}, "answers"?, "expected"}]}`, with its own short prompt so a change of the shipped prompt changes no case. `expected` is `{"single": {"system", "user"}}`, `{"parts": [...], "final": {"system", "user"} | {"error": "tooLong"}}`, with `answers` the parts' answers, or `{"error": "nothing"}`.
- `protocol.json`: `requests` (R4, R5), each a protocol, base URL, model, key or null, system and user text, the `anthropic` config or the `openaiPath`, and the expected `url`, `headers` and `body`; `responses` (R6), each a protocol, status, the request's key or null, body, a JSON value or, as a string, the raw text a server sent, `detailChars`, and the expected `{"text"}` or `{"error", "detail"}`. The key is the placeholder `test-key`.
- `url.json` (R7): `{"rules", "cases": [{"text", "expected": {"base"} | {"error"}}]}`.
- `file/` (R10, R11): `valid/` files in their canonical form, each read and written back byte for byte; `invalid/` files, one fault each, each set aside; and `newer.json`, version 2, left alone.

## Code

- Windows: the summary file (R10, R11) in `apps/windows/crates/delia-store/src/summary_file.rs`, read and written by `NoteStore::load_summary` and `NoteStore::save_summary` in `apps/windows/crates/delia-store/src/notes.rs`, with its fixture test in `apps/windows/crates/delia-store/tests/summary_file_fixtures.rs`.
- Windows: the request builder (R1 to R3) in `apps/windows/crates/delia-core/src/summary.rs`, with My notes trimmed by the export's `trimmed_notes` in `apps/windows/crates/delia-core/src/markdown.rs`, and its fixture test in `apps/windows/crates/delia-core/tests/summary_fixtures.rs`; the wire rules (R4 to R7) in `apps/windows/crates/delia-net/src/summary.rs`, with their fixture tests in `apps/windows/crates/delia-net/tests/summary_fixtures.rs`.
