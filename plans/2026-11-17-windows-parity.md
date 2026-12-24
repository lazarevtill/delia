# Paid notetaker features on Windows

**Goal:** everything the paid plans of call notetakers offer that a local, single-user notetaker can do, on Windows: the owner's ask of 2026-11-17, "all from paid should be in our delia app".

**The Mac:** these tasks build Windows; `plans/2026-11-17-mac-parity.md` is the Mac session's list of the same features.

**Status:** Tasks 1 to 15 are done; Task 16, video, is open in [its own plan](2026-11-17-video-recording.md).

**Specs:** each task extends the spec named in it, or adds one, in the same pull request as its code; new fixtures are listed in `shared/fixtures/pending.json` for the Mac until a Mac session builds them. The design is `plans/delia-design.md`; its §2 and §3 change with the first task that sends data somewhere new (Task 10).

## What those paid plans hold, and where it lands

| Paid plans | Delia |
|---|---|
| Unlimited meetings, unlimited storage, unlimited duration | Already: no cap on count, length or storage beyond the disk. |
| MCP integration | Already: the local MCP server ([Local MCP server](../docs/specs/mcp.md)). |
| AI chat across meetings; Generate AI email | Already: Ask anything and the follow-up email; Task 11 adds a question about one call, and times in answers that open the transcript there; Task 12 opens the email in the mail app. |
| Custom note templates, a default template | Task 1. |
| Delete a recording | Task 2 (the Mac's Move to Trash, note R17, on Windows). |
| Search by title or content, filters by person and date | Task 3. |
| Speaker Insights: talk ratio, longest monologue, talking speed, questions asked, a timeline per speaker | Task 4. |
| Playback at 1x to 2x, a line's time that seeks, a speaker's statements played in turn, clips | Task 5. |
| Comments and highlights on the transcript | Task 6: the user's own marks on lines, local. |
| Filler-word removal | Task 7. |
| Custom data retention | Task 8. |
| Audio and video imports | Task 9 (design phase 9, "Files", pulled forward). |
| Webhooks; Zapier, Make; Slack | Task 10: a webhook the user sets, sent only on a click, in JSON or as a Slack message. |
| Collections, auto-sort, a collection's template | Task 13. |
| Custom vocabulary | Task 14. |
| Email when the summary is ready; open a recording when it is ready | Task 15: Windows' own notification. |
| Video recording, screen recording | Task 16: its own plan, last. |

Not built, each for the owner to decide (the report of 2026-11-17 asks):
- **Sending without a click:** Paid notetakers send notes to a webhook, Slack, Notion and CRMs when a meeting is processed, and shares a recap with the participants. Delia acts only on a click, with one exception (AGENTS.md anti-goals).
- **Direct clients** for Notion, HubSpot, Salesforce, Pipedrive, Greenhouse and Workday, and the Zoom and Google Drive imports: each is an OAuth client of its own; the webhook (Task 10) reaches them through Zapier or Make.
- **A consent message in the meeting's chat:** Paid notetakers post it into Teams, Zoom or Meet; Delia would have to type into another program.

Not applicable to a local app with no account: the meeting bot (a design non-goal), SSO and SCIM, roles, workspaces, admin controls, org-wide MCP and webhooks, share links, password links, embeds, mobile and watch apps, the browser extension and phone calls.

## Global constraints

- **Only on a click,** except what the AGENTS.md anti-goals already allow. Nothing here adds a background task while idle.
- **What leaves the computer:** only Task 10's webhook, to the address the user typed, on a click, named before it. The AGENTS.md data list, `docs/architecture/privacy.md` and design §2 change in that commit.
- **Note files:** `note.json` keeps its schema, which the Mac reads; what a task adds lives in a side file in the note's folder, read and written as `summary.json` is (atomic, a newer version left alone, a broken one set aside), or in `settings.json`.
- **Limits, word lists and formats** in `shared/config/`; strings in English and Russian through the catalog.
- **UI state** in `ui/src/lib/*.ts` with node tests before each component.
- **Pure rules** in `delia-core` against shared fixtures.
- **Task 2 of phase 4 stays blocked:** title edit, speaker rename and line edit wait for the owner's call on the edited mark.

## Tasks

1. **Custom note templates:** `summary.md`.
   - Settings › Summaries lists the built-in templates and the user's own; Add, Edit and Delete for the user's own, each a name and instructions (a prompt or a list of questions).
   - The default template is a setting; the note's picker starts at the saved summary's template, else the default.
   - The user's templates live in `templates.json` in the data folder, with ids `custom-<n>`; summary R10 takes digits in an id.
   - A summary whose template was deleted keeps its text and shows "a deleted template"; the picker starts at the default.
   - Limits (`maxTemplates`, `maxNameChars`, `maxInstructionsChars`) in `summary.json`.
2. **Move to Trash on Windows:** note R17 for Windows: the note's folder goes to the Recycle Bin after one question on the note page; refused while it records or transcribes; the summary, meeting and other side files go with it.
3. **Search and filters:** a search box over the Notes list matching the title, My notes, transcript and summary, case- and accent-insensitive; filters by person (the meeting file's people) and by date range. A pure match rule with fixtures; the shell reads the files, the list shows each hit's first matching snippet.
4. **Speaker Insights:** a pure rule over a ready note's lines and word times: each speaker's share of talk time, longest monologue (consecutive lines of one speaker, gaps under `monologueGapMs`), words per minute, questions asked (sentences ending in `?`), and the timeline. A panel under the transcript; thresholds of `insights.json` mark a fast pace.
5. **Playback:** while a note's audio is kept, a player under the title: play, pause, speed `1x` to `2x`, a line's time that seeks, the line being heard marked; a speaker's Play in Insights plays that speaker's lines in turn. The two tracks are mixed on the fly by a custom protocol that serves a WAV with byte ranges, so nothing is written. Save clip writes a selected range of lines as a WAV through Save As.
6. **Marks on the transcript:** a line can be highlighted, with an optional comment; `marks.json` in the note's folder; Highlights listed under the transcript with their times; the export gains them after the summary.
7. **Filler words:** a setting, on by default, that hides filler words (`fillers` per language in `transcript.json`) in the transcript shown and in the export; the saved lines stay as they were.
8. **Retention:** Settings › Storage: the audio budget (today `audioRetentionBytes`) as a setting, and keep audio for at most N days (off by default); the sweep runs when it runs today. The Mac's `retentionBytes` is listed pending.
9. **Import a file:** Import audio or video… and a file dropped on the window become a note, decoded by Media Foundation's source reader into the pipeline's format, transcribed as a recording is, with the file's name as the title and its creation time as the start.
10. **Webhook:** Settings › Webhook: an address (summary R7's rules), a format (JSON or Slack), Test; a ready note's Send to webhook names the host and what goes before the click. JSON carries the title, start, length, people, agenda, My notes, summary and transcript lines; Slack carries the title and summary as a message. A hook's address is its secret (Slack, Zapier and Make put the key in the path), so it lives only in Credential Manager with its host as the user name; `settings.json` keeps the format.
11. **Ask about this call; times that open the transcript:** the note page's Ask sends only this call; the summary's and answers' `(m:ss)` times become buttons that scroll to and mark that line, and seek the player.
12. **Follow-up email in the mail app:** Open in mail opens a `mailto:` with the subject and body of the follow-up email and the people's addresses the calendar gave.
13. **Collections:** the user's collections in `collections.json`; a note belongs to at most one; the list filters by collection; rules (title contains, a person's email domain or address) put a new note in a collection, first match wins; a collection may name its template.
14. **Custom vocabulary:** terms the user adds, as replacements applied to the final transcript (heard → written), [Vocabulary](../docs/specs/vocabulary.md). The spike found that the decoder takes sherpa-onnx's hotwords only with `modified_beam_search` for every call and a `bpe.vocab` derived from the model's tokens, and that a spelling the model does not hear needs a score that changes correctly heard words; switching every transcription to beam search is the owner's decision.
15. **Ready notification:** a Windows notification when a note is ready, opening it on a click; a setting.
16. **Video:** its own plan, `plans/2026-11-17-video-recording.md`: screen or window capture with Windows.Graphics.Capture, encoding with Media Foundation, kept under the retention budget, shown beside the transcript.

## Review focus

- **A template deleted while its summary is shown:** the summary stays, labelled as a deleted template, and Write again uses the default.
- **Search while a note records:** the live note is matched on what is saved, and the list never jumps.
- **A note with one speaker or no word times:** Insights shows what it can and never divides by zero.
- **Playback of a note whose audio was swept meanwhile:** the player says the audio is gone; nothing crashes.
- **A webhook address that redirects:** never followed; the page says it redirected.
