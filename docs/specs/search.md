# Search

Finding calls by their words and narrowing the Notes list by person and day: the match, the snippets and the filters in `apps/windows/crates/delia-core/src/search.rs`, the Notes page's commands in `apps/windows/shell/src/search.rs`, its search box and filters in `apps/windows/ui/src/pages/Notes.svelte` with their state in `apps/windows/ui/src/lib/search.ts`, the local MCP server's `search_calls` ([Local MCP server](mcp.md) R9), the Mac's match, snippets and filters in `apps/mac/Packages/DeliaCore/Sources/DeliaCore/Search.swift`, the timings and limits in `shared/config/notes.json` and the fixtures in `shared/fixtures/search/`.

## What the user sees

- On Windows, the Notes page has a search box above the list, a person to pick from everyone in the calls' people, and the first and last day. While any of them is set, the list shows only the notes that match, newest first, each with the first line where a word was found, and Clear sets them all back; when none matches, the list says so.

## Rules

- **R1** A search reads a call's title, the lines of its My notes, of its summary and its transcript lines, each read as `<speaker's name>: <text>`, in that order. Text is compared in lower case, the whole text lowered at once, with ё read as е, and the query's words are its parts between white space. A call matches when each word is somewhere in what it reads; a query with no word matches every call. Its snippets are the first lines, in that order, that hold a word, each without its leading and trailing white space; a line longer than the limit is cut to that many characters, starting half of them before its first word that matches, never before the line's start or so late that it ends past its end, with `…` before it when it does not start the line and after it when it does not end it.
- **R2** On Windows, the Notes page's filters keep a call when its local start's day (`startLocal`'s first ten characters, `YYYY-MM-DD`) is on or after the first day and on or before the last day, each when set, and when one of its people ([People and the meeting](people.md) R1) is the person picked, compared trimmed as R1 compares text; a call whose meeting file cannot be read has no people. The person list is everyone in the calls' people once, compared as the filter compares them, sorted by name. The search runs `search.delayMs` after the last change of the box or a filter, and again when a note is added or goes, is renamed or changes status, when a summary run starts or ends (`summary-changed`) and when a call's people are saved or it takes a calendar event (`meeting-changed`), reading every note's files; a live line or a keystroke in My notes does not run it again. Only the newest search shows. The person list is read again when a note is added or goes, is renamed or changes status, and when it gets the focus; only its newest read shows, and the person picked becomes the list's spelling of the same person, compared as the filter compares, or none when they are in no call. The list shows each match's first snippet of `search.snippetChars` characters. A query longer than `search.queryMaxChars` characters is not run, and the page says so.

## Settings and defaults

`shared/config/notes.json`:

| Key | Default | Meaning |
|---|---|---|
| `search.delayMs` | 250 | How long after the last change the Notes page searches (R2). |
| `search.snippetChars` | 160 | The longest snippet the list shows (R1, R2). |
| `search.queryMaxChars` | 200 | The longest query the page runs (R2). |

## Fixtures

`shared/fixtures/search/search.json`, replayed by the Windows tests and by the Mac's DeliaCore tests: `{"rules", "found": [{"name", "fields": [[<field>, <line>]], "query", "maxChars", "perCall", "expected": [[<field>, <snippet>]] | null}], "filters": [{"name", "startLocal", "people", "filter": {"person"?, "from"?, "to"?}, "passes"}]}`.

## Code

- Windows: the match and the snippets (R1) in `found`, `words` and `fields` of `apps/windows/crates/delia-core/src/search.rs`, the filters (R2) in `passes`, both tested against the fixture in `apps/windows/crates/delia-core/tests/search_fixtures.rs`; the commands `notes_search` and `notes_people` in `apps/windows/shell/src/search.rs`; the page's state in `apps/windows/ui/src/lib/search.ts`, tested in `apps/windows/ui/tests/search.test.ts`.
- Mac: the match and the snippets (R1) in `Search.fold`, `words`, `fields` and `found` of `apps/mac/Packages/DeliaCore/Sources/DeliaCore/Search.swift`, the filters (R2) in `Search.passes`, both tested against the fixture in `apps/mac/Packages/DeliaCore/Tests/DeliaCoreTests/SearchTests.swift`. The Mac lowers text with Foundation's `lowercased(with:)`, which follows a letter's place as R1 asks, and cuts a snippet in characters as a person sees them.
