# Local MCP server

What an AI app on the user's computer can read of Delia's saved calls through the Model Context Protocol, and how: the server in `apps/windows/crates/delia-mcp/` and its program `apps/windows/shell/src/bin/delia-mcp.rs`, the read-only reads in `apps/windows/crates/delia-store/`, the switch and the setup in Settings, the names, texts and limits in `shared/config/mcp.json` and the fixtures in `shared/fixtures/mcp/`.

Windows implements these rules, replayed against the fixtures. The Mac has none of it yet (`shared/fixtures/pending.json`).

## What the user sees

- Settings has an AI apps section with one switch, Let AI apps read my calls, off until the user turns it on.
- While it is on, the section says that an app the user connects, such as Claude Code, can send what it reads to its own AI provider, and gives what to paste into each kind of app: a command for Claude Code and a JSON entry for apps set up with an MCP settings file, each with Copy. Delia never edits another program's files.
- A connected app can list the calls, search them and read one as Markdown. While the switch is off, it gets no title or text, only a message saying where to turn the server on.

## Rules

- **R1** The switch is `mcpServer` in `settings.json`, false when the file lacks it, and saved as the other settings are ([Recording and transcription](recording.md) R28). Settings shows it as the server reads it (R2), also when the file could not be read at launch and so takes no change. Turning it on or off is a click in Settings; nothing else changes it. While it is on, Settings shows the sentence about the app's own provider and the two setup texts of `setup`: `claudeCode` and `json`, with the full path of `delia-mcp.exe` beside the running `delia.exe` in place of `{0}`, in `json` written as a JSON string. Each has Copy.
- **R2** `delia-mcp.exe` is a console program an AI app starts and talks to over its standard input and output. It only reads: `settings.json`, and each note's `note.json` and `summary.json` in the data folder of `%LOCALAPPDATA%` (note R5); without an absolute `LOCALAPPDATA` there is no data folder, and the switch reads as off, never a folder found another way. It creates, renames, moves, writes and deletes nothing, keeps no log, and writes to its standard output only protocol messages. A data folder or notes folder that is not there reads as no calls; a settings file that is not there, cannot be read, is not version 1 or lacks `mcpServer` reads as the switch off. It reads the switch again for every tool call, so turning it off stops the next call. It waits on its input without polling and exits when the input ends.
- **R3** Each line of input is one JSON-RPC 2.0 message, and each reply is one line. A line that is blank is skipped. A line that is not JSON is answered with error `-32700` (`errors.parse`) and a null `id`. A message that is not an object, has no `jsonrpc` `"2.0"`, has no text `method`, or has an `id` that is null or neither text nor an integer, is answered with `-32600` (`errors.invalidRequest`), with its `id` when that is text or an integer and null otherwise. A message without `id` is a notification and gets no reply. Replies carry the request's `id` as it came.
- **R4** A request whose `params._meta` has `io.modelcontextprotocol/protocolVersion` is a modern request of the 2026-07-28 revision, served on its own. Its version must be one of `versions.modern`, else the reply is error `-32022` (`errors.unsupportedVersion`) with `data` `{"supported": versions.modern, "requested": <the version>}`; it must have `io.modelcontextprotocol/clientCapabilities` as an object, else `-32602` (`errors.missingMeta`). Modern requests are server/discover, `ping`, tools/list and tools/call; another method is `-32601` (`errors.methodNotFound`). Every modern result has `"resultType": "complete"` and `_meta` `{"io.modelcontextprotocol/serverInfo": {"name", "title", "version"}}`, with `server.name`, `server.title` and the app's version. server/discover answers `supportedVersions` (`versions.modern`), `capabilities` `{"tools": {}}` and `instructions`.
- **R5** A request without that key is a legacy request. `initialize` answers `protocolVersion`, the one its `params.protocolVersion` asked for when that is in `versions.legacy` and else the first of them, `capabilities` `{"tools": {}}`, `serverInfo` `{"name", "title", "version"}` and `instructions`, and serves the process's later legacy requests: `ping`, tools/list, tools/call and `initialize` again; another method is `-32601`. A legacy request other than `initialize` before any `initialize` is `-32602` (`errors.missingMeta`). Legacy results have no `resultType` and no `_meta`. `ping` answers an empty result in both revisions.
- **R6** tools/list answers `tools`: the three tools of `tools`, in that order, each with its `name`, `title`, `description`, `inputSchema` and `annotations` `{"readOnlyHint": true}`. `list_calls` takes an optional integer `limit`; `search_calls` takes `query`, text, and an optional integer `limit`; `read_call` takes `id`, text, and an optional integer `part` from 1. Each schema is an object that takes no other property. tools/call with a `name` that is not one of them is `-32602` (`errors.unknownTool` with the name); with `params` or `name` missing or `arguments` not an object when it is there, `-32602` (`errors.invalidParams`). Every other outcome is a result whose `content` is one text item, with `isError` true for a refusal: the switch off (`messages.off`), arguments that do not match the tool's schema (`messages.badArguments`), a call not found (`messages.notFound`) and notes that cannot be read (`messages.unreadable` with why). `list_calls` and `search_calls` also give `structuredContent`, and their text is that value as JSON.
- **R7** A call is a note whose status is `ready`; a draft and a note that is recording, processing or failed is no call, as its file can lag what Delia holds (note R15). Calls come newest first, as the notes list sorts them (note R7). A call's `minutes` are its length as the export writes it (note R4), and its `summary` is whether its summary file holds a summary (summary R10); a summary file that is missing, broken or newer reads as none, and is left as it is.
- **R8** `list_calls` gives `{"calls": [{"id", "title", "start", "minutes", "summary"}]}`, with `start` the note's `startLocal`, for the first `limit` calls: `limits.listDefault` when it is not given, and from 1 to `limits.listMax`.
- **R9** `search_calls` finds calls by the rule of [Search](search.md) R1, with at most `limits.snippetsPerCall` snippets of at most `limits.snippetChars` characters each. It gives `{"calls": [{"id", "title", "start", "snippets": [{"in", "text"}]}]}` for the first `limit` matching calls: `limits.searchDefault` when not given, and from 1 to `limits.searchMax`; `in` is the field a snippet is in, `title`, `myNotes`, `summary` or `transcript`. A query that is blank or longer than `limits.queryMaxChars` characters does not match the schema.
- **R10** `read_call` gives the call as its Markdown export with its summary (note R4, [Summary](summary.md) R17), with the export's words in the language of Windows' display, as Export as Markdown writes them, in parts of at most `limits.readChars` characters, so a long call fits what an app takes in one result: as many whole lines of the export as fit, with the line breaks between them, a line longer than that cut into pieces of that many characters, each packed as a line. Its optional integer `part`, from 1, picks one, the first when it is not given. A call of more than one part gives the part without the line breaks it ends with, a blank line and `messages.part`, with the part's number, how many there are and the next part's number, or `messages.lastPart` on the last; a part past the last is refused with `messages.noPart`, with the part asked for and how many there are.

## Settings and defaults

`shared/config/mcp.json`:

| Key | Default | Meaning |
|---|---|---|
| `server.name`, `server.title` | `delia`, `Delia` | How the server names itself (R4, R5). |
| `versions.modern` | `2026-07-28` | The per-request revisions served (R4). |
| `versions.legacy` | `2025-11-25`, `2025-06-18`, `2025-03-26`, `2024-11-05` | The `initialize` revisions served, the first the one answered to any other (R5). |
| `instructions` | | What the server tells an app about its tools (R4, R5). |
| `limits.listDefault`, `limits.listMax` | 20, 100 | How many calls `list_calls` gives (R8). |
| `limits.searchDefault`, `limits.searchMax` | 10, 50 | How many calls `search_calls` gives (R9). |
| `limits.queryMaxChars` | 200 | The longest query (R9). |
| `limits.snippetsPerCall`, `limits.snippetChars` | 3, 160 | A call's snippets and their length (R9). |
| `limits.readChars` | 40000 | The longest part of a call `read_call` gives, under the 50,000 characters past which Claude Code puts a result in a file and its 25,000 tokens a result (R10). |
| `tools` | `list_calls`, `search_calls`, `read_call` | Each tool's name, title and description (R6). |
| `messages`, `errors` | | The texts of refusals and protocol errors (R3 to R6). |
| `setup.exe`, `setup.claudeCode`, `setup.json` | | The program's name and the setup texts (R1). |

## Fixtures

`shared/fixtures/mcp/`, replayed by the Windows tests; the Mac has them pending:

- `protocol.json` (R3 to R10): `{"rules", "serverVersion", "labels", "notes": [<note file>], "summaries": {"<id>": "<summary text>"}, "cases": [{"name", "rules", "switch", "messages": [<line>], "replies": [<reply> | null]}]}`. The notes, named relative to `shared/fixtures/`, and the summaries make a data folder; each case sends its lines to a new server, in order, with the switch as given, and gets one reply per line, null where there is none. A reply whose `result` has `structuredContent` and no `content` expects one text item holding that value as JSON.
- `parts.json` (R10): `{"rules", "cases": [{"name", "text", "maxChars", "parts"}]}`, a text cut into parts.

## Code

- Windows: the server (R2 to R10) in `apps/windows/crates/delia-mcp/src/lib.rs`, with its fixture test in `apps/windows/crates/delia-mcp/tests/protocol_fixtures.rs`, and its program in `apps/windows/shell/src/bin/delia-mcp.rs`; the read-only reads in `NoteStore::existing` and `NoteStore::read_summary` of `apps/windows/crates/delia-store/src/notes.rs`, `DataDir::system_path` of `apps/windows/crates/delia-store/src/data_dir.rs` and `mcp_server_on` of `apps/windows/crates/delia-store/src/settings.rs`; the switch and the setup texts (R1) in `apps/windows/shell/src/mcp.rs` and `apps/windows/ui/src/components/McpServer.svelte`.
