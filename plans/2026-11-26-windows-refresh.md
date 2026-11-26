# A calmer, more automatic Delia on Windows

**Goal:** make Delia the best local call recorder to use day to day: one calm note page that opens on its summary, actions that need no questions, Ask that finds the right calls and shows where each answer came from, search from anywhere, and fewer decisions for the user (owner, 2026-11-26: "make Delia better … with all interface and ideas reimplemented"; standing rule: "as auto as nearly possible but without decision for user").

**Ground rules:** every item is Delia's own design and wording, built from behaviour, never from another app's code; no other company's app is named in the repo or the UI. Delia keeps its name, mascot, coral accent, Segoe UI Variable and the WinUI metrics in `apps/windows/ui/src/app.css`; it keeps the system title bar, visible buttons and 14/20 body text. Each slice changes its spec rules in the same pull request, and lists what the Mac needs in [the Mac hand-off](2026-11-26-mac-handoff.md).

## Slices, in order

1. **The note page** (UI only):
   - three tabs, Summary, My notes and Transcript; a ready note opens on Summary, a recording on Transcript, a draft on My notes alone;
   - People and Collection become compact header buttons that open flyouts;
   - a Copy split button (summary, My notes, transcript, Export as Markdown) and a "…" menu (Re-transcribe, Send to webhook, Delete);
   - a quiet footer line naming where the note is kept and where its summary was written;
   - a reading column of about 860 px;
   - one pane at a time with Back under 900 px.
2. **Quiet actions:**
   - Delete with an Undo notice instead of a question;
   - Ctrl+F find in the transcript with a counter;
   - the notes list grouped by day, with people and collection in each row;
   - motion tokens with Windows' own durations, all off under reduced motion;
   - empty states with the mascot and one action.
3. **Ask with sources** (two pull requests):
   - Ask chooses calls by the question, not by age;
   - each cited sentence links to its call and time;
   - Ask opens as a flyout on a note (Ctrl+J) and as a page for all calls or a collection, with follow-up questions in one conversation and three starter questions. What a question sends is still named before the click.
4. **Automatic by default** (after automatic summaries, the built-in engine and automatic stop land):
   - the summary streams as it is written;
   - with the built-in engine, a note a quit left without a summary gets one at the next launch;
   - a one-off instruction on Rewrite;
   - a call's window closing as a second end signal;
   - browser offers only when the window title names a call service or the calendar event has a meeting link;
   - more meeting apps.
5. **Sidebar and search:**
   - collections in the sidebar with counts;
   - one search box (Ctrl+K) with results from any page, ranked by title, people and collection, notes, transcript;
   - plain-word dates and people as filters;
   - Segoe Fluent icons;
   - selecting several notes to move or delete.
6. **Calendar by private link:** connect Google or Outlook by pasting the calendar's private iCalendar link, kept in Credential Manager only, read on the existing refresh.
7. **Recording:**
   - a microphone picker on Windows, kept across launches;
   - Resume recording into a ready note, the undo for a wrong automatic stop.
8. **Names from the call app:** while a recording runs, read who the call app marks as talking (UI Automation, read only) and offer that name on Delia's voice as a one-click suggestion, as speaker suggestions are offered today (an automatic label is never shown as verified).

Later, only on measured need: compact kept audio, echo cancelling, meaning-based search.

## Not taken

Delia already does these better and keeps them:
- detection without polling;
- voice separation;
- templates and follow-ups;
- the webhook;
- collections that file by themselves;
- a read-only local MCP server;
- a setup that asks nothing;
- three app languages;
- one measured local model instead of a picker.
