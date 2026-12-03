# A calmer, more automatic Delia on Windows

**Goal:** make Delia the best local call recorder to use day to day: one calm note page that opens on its summary, actions that need no questions, Ask that finds the right calls and shows where each answer came from, search from anywhere, and fewer decisions for the user (owner, 2026-11-26: "make Delia better … with all interface and ideas reimplemented"; standing rule: "as auto as nearly possible but without decision for user").

**Ground rules:**
- Every item is Delia's own design and wording, built from behaviour, never from another app's code. No other company's app is named in the repo or the UI.
- Delia keeps its name, mascot, coral accent, Segoe UI Variable and the WinUI metrics in `apps/windows/ui/src/app.css`. It keeps the system title bar, visible buttons and 14/20 body text.
- Each item changes its spec rules in the same pull request, and adds what the Mac needs to [the Mac hand-off](2026-11-26-mac-handoff.md). An item marked **Mac** needs the Mac too.
- Items are ticked when merged, and a slice's pull requests are named next to it.

## To do

### Next, in order (2026-12-03)

The owner, 2026-12-03: "rethink what we should do and how including ui and ux", "there was some ui improvements from mac", "including exporting and creating way of copy summary and send to chat - now that working with different buttons, not clear way". The Mac's [redesign](2026-12-03-mac-ui-redesign.md) and [On this Mac](2026-12-03-mac-on-this-mac.md) plans ask the same of Windows. One slice per pull request, in this order:

1. [ ] **Share.** One Share button in the command bar (Windows' Share icon) replaces Copy's split button, the Copy under the summary and Send to webhook at the Summary tab's foot. Its menu: Copy summary, Copy My notes, Copy transcript, each while its part has text; Send to webhook, while an address is saved and the note is ready, which first names what goes and to which host under the bar, with Send and Cancel, as the Mac asks; Export as Markdown, Ctrl+E. One line under the bar says Copied, Sent or Saved to, or why not, until another note shows. A follow-up's answer keeps its own Copy and Open in mail app (note R23, R27; webhook R4).
2. [ ] **The summary's commands on top.** The Summary tab opens with one row: Rewrite summary as a split button whose menu holds Template and Language, then the follow-ups and Suggest speaker names, with the line saying where the call goes under it; then the summary and the answers. So a long summary never hides Rewrite. The choices are kept per note while the window lives, as on the Mac; "Rewriting replaces this summary and its ticks." shows while a task is ticked; "Writing part 2 of 3…" while a long call is read in parts (summary R3, R14, R16).
3. [ ] **Every time in the summary opens the transcript.** A list in one pair of parentheses, "(3:17, 4:12)", "(3:17 and 4:12)", and a range, as the Mac already reads them (summary R22).
4. [ ] **One sentence and one button when something fails.** A summary that could not be written says why in one sentence that names the engine, with Open Settings when a setting fixes it, never "The engine said: …"; a note's error never shows a code (summary's and note's "What the user sees").
5. [ ] **A calmer header.** The people as one button, "Anna Petrova, Boris Lee +2" or Add person, that opens their flyout; Move to collection in More; warnings and progress one line each, only when they apply (note R23, people R3, collections R5).
6. [ ] **Rows that say what a call holds.** Notes' and Home's rows add the people and the summary's first sentence, or what Delia is doing ("Writing the summary…", "Transcript ready"); a recorded meeting's whole row on Home opens its call on Summary (note R7, R22; calendar R16).
7. [ ] **Nothing of On this PC during a call.** As the owner ruled for both apps ("without anything while call running"): a call that starts ends the program whoever's run holds it; a clicked summary, follow-up, question or brief waits, saying it runs once the call ends, with Cancel; the file's download already waits (summary R28, R30; recording R45; ask R5, R6). R30's start, after the speech sets once setup completes, is already what the Mac's ruling asks.
8. [ ] **Cancel while Ask answers or a brief is written** (ask R5, R6).
9. [ ] **A title Delia wrote follows a Rewrite.** A title from an automatic summary is marked as Delia's, so a Rewrite, in another language say, writes the title again; a title the user typed never changes (summary R27). **Mac**
10. [ ] **The transcript's reading place kept** per note while the window lives, and by time when the final transcript replaces the live lines (recording R34).

Then the rest of this list, from Ask on a note.


### 1. The note page (UI)

- [x] Three tabs: Summary, My notes, Transcript. A ready note opens on Summary, a recording on Transcript, and a draft on My notes alone (note R23; #211).
- [x] Summary tab: the summary first and alone. Template, Rewrite, the follow-ups and Suggest speaker names sit in a quiet row under it (#211).
- [ ] Header: a large title; People and Collection as compact buttons that open flyouts (people R3, collections R5); a date button once a note can be linked to an event. *(Next, 5.)*
- [ ] Command bar: Share, and a "…" menu with Re-transcribe and Delete *(#232; Share is Next, 1)*.
- [x] Copy My notes and Copy transcript, as plain and as formatted text (note R27; #232). **Mac**
- [ ] A quiet footer line: where the note is kept, where its summary was written ("Written on this PC" or the host), its length, and the Ask button. A remote engine's "sends to" line stays where a click sends.
- [x] A reading column of about 860 px. Under 900 px one pane at a time, with Back, instead of stacking (note R7; #234).
- [x] Empty states: Notes with no note shows the mascot, one line and Record. A note with no summary yet says what will happen and when. *(Notes with no note, and Clear filters when none match: #206; a waiting automatic summary: #231.)*
- [x] A recording elsewhere: a small "Recording 12:04" button at the sidebar's foot on every page; a click opens the note (recording R46; #229).

### 2. Quiet actions

- [x] Delete with an Undo notice for a few seconds instead of a question. The move to the Recycle Bin happens when the notice ends; a quit during it deletes nothing (note R17; #207). The notice slides up with the motion tokens of `app.css`. **Mac**
- [x] Find in the transcript, Ctrl+F: next, previous and a counter (note R26, shortcuts R7; #173). **Mac**
- [x] The notes list grouped by day (Today, Yesterday, the weekday, then dates), with people and the collection in each row; a right-click menu with Move to collection and Delete (note R7, R21; #182).
- [x] Motion: three duration tokens and one curve in `app.css` with Windows' own values (83, 167 and 250 ms). Tab panels, flyouts and menus fade; the tab indicator and the pane's indicator slide. All of it is off under reduced motion (`docs/brand/motion.md`; #206).
- [x] A skeleton for the summary while it is written; everything else keeps the progress bars (summary R14; #231).
- [ ] A "Let everyone know you are recording" line on the pill, once per new recording, on by default with a switch (recording R40). **Mac**
- [x] Delete only a note's audio, from the player's "…", and keep the note (recording R31; #238). **Mac**

### 3. Ask

- [x] Ask chooses calls by the question, not by age. It matches words against title, people, collection, notes, summary and transcript, a word in the title, people or collection counting twice, puts the calls on a day the question names first, then the newest among equal scores (ask R7; #169). **Mac**
- [x] Sources: each sentence that relies on a call links to that call, and to the time when the sentence gives one (ask R8, summary R22; #169). **Mac**
- [ ] Ask as a flyout on a note (Ctrl+J), scoped to that call, and an Ask page in the sidebar for all calls or one collection (ask R3, R6). **Mac**
- [ ] Follow-up questions in one conversation, kept while the window lives. AGENTS.md's data list names that earlier turns go with a follow-up (ask R1). **Mac**
- [ ] Three starter questions for each scope. **Mac**
- [ ] Saved conversations: rename, delete. *Later.*
- [ ] Ask during a recording ("what did I miss?") over the live transcript, with the built-in engine only. **Mac**
- [ ] Meaning-based search with a small embedding model, built only when a note is saved ready. *Only if word search is found wanting.*

### 4. Automatic by default

- [x] The built-in engine "On this PC": its download, its default, the language line (summary R2, R28 to R30; #174; see [its plan](2026-11-25-windows-local-engine.md)).
- [ ] The summary streams as it is written; the old summary stays until the first word (summary R4 to R6, R16). **Mac**
- [x] With the built-in engine, a note a quit left without a summary gets one at the next launch. With a remote engine, R24 stays: a launch never sends old calls (summary R24; #241).
- [ ] A summary and a question never start while the live transcript of a recording is behind (summary R24).
- [ ] A one-off instruction on Rewrite ("shorter", "in Spanish") (summary R14). **Mac**
- [ ] "Part 2 of 5" while a long call is summarised in parts (summary R3). *(Next, 2.)*
- [ ] The bullets that came from the user's own notes are marked in the summary. **Mac**
- [ ] A hand-edited summary: edit in place, kept until the user asks for another (summary R18). **Mac**
- [ ] Built-in engine: when the graphics card runs out of memory, half the layers, again, then the processor, remembered. *(A start that fails on the graphics chip goes straight to the processor for the rest of the launch: summary R28, #174.)*
- [ ] Built-in engine: a larger model on a PC with much more memory. *Later, after the first model has been lived with.*
- [ ] Minutes left on the model download only.

### 5. Recording and detection

- [x] Stop by itself at the call's end and cut the note back to it; adopt hand-started calls when corroborated (detection R5, note R25; #170). **Mac**
- [x] Pause what no one clicked while a call is on, recorded or not: the final transcription, automatic summaries and titles, and the downloads of the file On this PC writes with and of the speech set that replaces an installed one, each going on once the call ends (recording R45; summary R24, R28, R30; speech R12; note R24; #214). **Mac**
- [x] Stop after long quiet: only audio the live transcript examined and found empty counts; no cut (recording R34). **Mac** *(recording R34; #247)*
- [x] Continue into a new note when another call starts while recording (detection R5; #243). **Mac** *Decided 2026-11-30: at R5's stop, with another app's episode held `sustainSeconds`, a new note starts at once, with no offer ([hand-off](2026-11-26-mac-handoff.md) section 4).*
- [ ] A switch between two calls of the same app during one recording: while a recording runs, and only then, follow the name changes of that app's windows (`SetWinEventHook`, `EVENT_OBJECT_NAMECHANGE`, out of context, no polling and no repeating timer, so it adds no idle CPU); when a window's Meet code or title names another calendar event under way and still does `sustainSeconds` later, looked at once at that moment as the detector's next moment is (detection R7), stop the note there, uncut, and record on in a new note that takes that event. A title naming no event, or a flicker, changes nothing (calendar R2, R10; detection R3, R5). **Mac**
- [ ] The call's window gone as a second end signal for Zoom and Teams. It is checked only while a recording runs, and it fails towards not stopping (detection R5, R7). **Mac**
- [x] A microphone release counts as a call's end only after the computer's sound was also quiet for `callEndQuietSeconds` (60), so a muted call is not stopped; without live lines the stop stays at the let-go, and the Mac's R5 stays as it is (detection R2, R5; #256).
- [ ] Browser calls are offered only when the window title names a call service or the calendar event under way has a meeting link. The title is read once per episode, never polled or logged (detection R1, R3). **Mac**
- [x] More meeting apps in `shared/config/detection.json`: WhatsApp, Opera, Opera GX, Vivaldi, and Webex's `webexhost` and `atmgr` (detection R1; #205). *Arc is left out: its maker ends it on 2026-12-22.* **Mac**
- [ ] Resume recording into a ready note, as the undo for a wrong automatic stop (recording R1 to R12, R36; a note schema step). **Mac**
- [x] A microphone picker on Windows: Automatic plus each device, kept across launches, and a line when the chosen one is missing (recording R15, R16, R41). *(#215)*
- [x] Live lines on the pill: hovering the recording pill shows the last lines (recording R40).
- [ ] Next meeting and the five recent notes in the tray menu (recording R37). **Mac**
- [ ] Faster live lines: partial words while a stretch is still open (recording R34). *Measure first.*
- [ ] Compact kept audio (Opus) once a note is ready (recording R13, R31, R32; playback R1). *Only on measured need.*
- [ ] Echo cancelling on the microphone before speech, for people without headphones (recording R20). *Only on measured need.*

### 6. Speakers and words

- [ ] Names from the call app: while recording, read who Zoom or Teams marks as talking through UI Automation, read only. A voice whose lines mostly fall under one name gets that name as a one-click suggestion, "Ana Ruiz?", never as a verified label (summary R23, note R19). **Mac**
- [ ] Vocabulary: the meeting's attendees' names are used as spellings without being typed (vocabulary R1 to R3). **Mac**

### 7. Sidebar, search and organising

- [x] Collections in the sidebar with counts, and Add collection there (collections R5; #183). **Mac**
- [x] One search box at the top of the sidebar, Ctrl+K, with results from any page; a question in it offers Ask, first when marked as one (search R3, shortcuts R7; #183). **Mac**
- [ ] Ranked results: title, then people and collection, then notes, then transcript; one typo allowed in long title words; the local MCP search uses the same rule (search R1, mcp R9). **Mac** *(The sidebar's flyout ranks title, then people and collection, then the rest: search R3, #183.)*
- [ ] Dates and people typed in plain words become filters, in English, Russian and Spanish (search R2). **Mac**
- [ ] Commands in the search box: go to a page, a collection, a day, a switch.
- [ ] Segoe Fluent Icons on commands. *(The sidebar's pages have them: #183.)*
- [x] Select several notes (Ctrl-click, Shift-click) to move or delete (note R7, R17; #207). **Mac**
- [ ] Shortcuts: Ask, Back, listed in Settings (shortcuts R7). **Mac** *(Ctrl+F for find, #173, and Ctrl+K for search, #183, are done.)*

### 8. Calendar and people

- [x] Connect a calendar by pasting its private iCalendar link, for Google, Outlook or any other. It is kept in Credential Manager only and read on the existing refresh (calendar R13 to R15; #181).
- [ ] Join a meeting from its row, from the event's link (calendar R11). **Mac**
- [ ] Link a note to an event, or unlink it, after the recording (calendar R10, people R4). **Mac**
- [ ] Suggestions when adding a person: the event's invitees, then the people of recent calls (people R3). **Mac**
- [ ] Today's meetings with the rest of the week (calendar R11). **Mac**
- [ ] *(in progress: `windows/calendar-overlap`)* Overlapping meetings: a recording takes its own call's meeting, by its window's Meet code or title, then its app's link host; Home marks the meetings that overlap; one heads-up names the meetings starting together (calendar R1, R2, R10 to R12; detection R5). **Mac**

### 9. Settings and the app

- [x] Theme (follow Windows, light, dark) and the app's language in Settings, defaulting to Windows' own (setup R24; #185). **Mac**
- [ ] Updates: check daily, download in the background, "Restart to update" (after the update flow is read). **Mac**

## Not taken

Delia already does these better and keeps them:
- detection from audio notifications, never by polling;
- telling voices apart, voice prints and room recordings;
- templates, follow-ups, task lists, the pre-meeting brief;
- the webhook and its Slack message;
- collections that file by themselves, a template per collection;
- highlights, insights, filler words, clips, a time in the summary that opens the transcript;
- a read-only local MCP server;
- a setup that asks nothing; launch at login;
- a size budget and days for kept audio;
- three app languages;
- one measured local model instead of a picker.

Also left out on purpose:
- an in-app mute of the microphone;
- chat bubbles, a floating player that hides itself, a hidden title bar, controls shown only on hover;
- backup as a zip (the data folder is plain files);
- a phone app.
