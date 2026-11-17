# Ask anything

A question about the saved calls, sent on a click to the engine the user chose for summaries, with the newest calls that fit: the request builder in `apps/windows/crates/delia-core/src/ask.rs`, the commands in `apps/windows/shell/src/ask.rs`, the page in `apps/windows/ui/src/components/Ask.svelte`, the prompt and limits in `shared/config/ask.json` and the fixtures in `shared/fixtures/ask/`.

Windows implements these rules, replayed against the fixtures and a fake engine on `127.0.0.1`. The Mac has none of it yet (`shared/fixtures/pending.json`).

## What the user sees

- Home has Ask about your calls: a question field and Ask. Before the click it names how many of the newest calls go with the question and the host they go to, and how many older ones stay out; with no engine chosen it says to choose one in Settings, and nothing can be sent.
- The answer shows under it, from the safe Markdown subset of the summary page, with the calls it was asked with and Copy. It is not saved.

## Rules

- **R1** The request's system text is `system` of `shared/config/ask.json`. Its user text is the question without its leading and trailing whitespace, as `Question: <question>`, then, each after a blank line, one block per call it carries, numbered from 1: `Call <n>: <title> (<startLocal>, <minutes> min)`, the minutes as the export counts them ([Note file](note.md) R4); then, each on its own line, the call's people as `People: ` and their names joined by `, ` when it has any, its agenda as `Agenda:` and its text without leading and trailing whitespace when it is not blank ([People and the meeting](people.md) R1), My notes as `My notes:` and the text the export takes when they hold text, and its summary as `Summary:` and its text without leading and trailing whitespace, or, when it has none, its transcript as `Transcript:` and one line per transcript line, `<speaker's name> (<m:ss>): <text>`. A call with neither a summary, My notes nor a transcript line has nothing to say and is not carried. The labels are `labels`.
- **R2** The calls are the ready notes, newest first ([Note file](note.md) R7), each read as it is saved, with its summary file and meeting file, only when it is offered to the request, so no more calls are held than it carries; one that cannot be read now is left out, and so is one whose summary file cannot be read, is broken or a newer version wrote, read without setting it aside, so a call never goes with its transcript in place of a summary it has. A request carries the newest calls whose blocks fit, with what comes before them, within `share` of the chosen engine's `maxRequestChars` ([Summary and follow-ups](summary.md) R3), stopping at the first that does not fit, so no call is cut; the calls left out are that one and every call after it. A question that is blank, longer than `maxQuestionChars` characters, or longer alone than the engine takes is refused (`ask.error.blank`, `ask.error.too-long`).
- **R3** Home shows Ask about your calls (`ask.heading`). Before the click, for the question as typed, it names how many calls the request would carry and the host of the engine they go to (`ask.sends`), and how many are left out when any are (`ask.left`); with no call to carry it says so (`ask.none`) and Ask sends nothing; it reads the plan again `planDelayMs` after the last change, once for changes close together, when a call becomes ready or goes or a summary changes, and not for the changes of a recording, and a question that failed stays said until the next is asked. A click sends only the plan read for the question shown, and the shell sends only when the request carries exactly the calls the page named, by id, and at least one; when they changed meanwhile, as when a call finished transcribing, nothing is sent, the page says so (`ask.error.changed`) and names the calls again; with no engine chosen it says to choose one (`ask.choose-engine`). A click sends the request by the chosen engine's protocol, with its key bound to its host, as a summary is sent ([Summary and follow-ups](summary.md) R4 to R9, R12); one question is asked at a time (`ask.error.running`). The answer is shown from the safe Markdown subset (summary R16), with the calls it was asked with (`ask.from`) and Copy, until the page is left; nothing is saved. A failure is shown in the words of summary R6 to R8 and R12. A question answered is logged by its duration, one that failed by its code alone; neither the question, the answer nor any call content is logged.
- **R4** Only a click sends a question, and only to the engine the user chose; the request holds the question and, of the calls the page named, what R1 lists. Nothing else leaves the computer.

## Settings and defaults

`shared/config/ask.json`:

| Key | Default | Meaning |
|---|---|---|
| `system` | | The request's system text (R1). |
| `share` | 0.9 | The share of the engine's `maxRequestChars` a question and its calls may take (R2). |
| `maxQuestionChars` | 2000 | The longest question (R2). |
| `planDelayMs` | 300 | How long after the last change the page reads the plan again (R3). |
| `labels` | | The words of the request (R1). |

## Fixtures

`shared/fixtures/ask/`, replayed by the Windows tests; the Mac has them pending:

- `request.json` (R1, R2): `{"rules", "labels", "cases": [{"name", "question", "calls": [{"title", "start", "minutes", "people", "agenda", "myNotes", "summary", "lines"}], "maxChars", "expected": {"user", "taken", "left"} | {"error": "tooLong"}}]}`, with its own labels so a change of the shipped config changes no case.

## Code

- Windows: the request (R1, R2) in `ask` of `apps/windows/crates/delia-core/src/ask.rs`, with its fixture test in `apps/windows/crates/delia-core/tests/ask_fixtures.rs`; the calls read and the commands `ask_plan` and `ask_send` (R2 to R4) in `apps/windows/shell/src/ask.rs`, tested there; the page (R3) in `apps/windows/ui/src/components/Ask.svelte` on `apps/windows/ui/src/pages/Home.svelte`, tested against a fake engine on `127.0.0.1`.
