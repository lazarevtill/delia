# Hand-off between the Windows and the Mac session

**Goal:** two Claude Code sessions build Delia at the same time, one on the owner's Windows PC in `apps/windows` and one on the owner's Mac in `apps/mac`. Neither sees the other's conversation, so everything one side needs from the other is on this page. It holds the state as of the last pull request named in each section; when something here is no longer true, change the line, do not add a note under it.

**Read first, on the Mac:** `AGENTS.md`, [Mac](../docs/platforms/mac.md) (Build and run, Owner checks), [the Mac design](delia-mac-design.md), and the open Mac plans listed in [plans/README.md](README.md). The parity plan among them is older than the code: its table still calls features open that the Mac has. Trust each spec's Mac lines and its `- Mac:` Code entries over that table, and bring the plan up to date, or delete it once nothing in it is open, in a Mac pull request.

## 1. How the two sessions work together

- **One app folder each.** The Windows session changes `apps/windows`, the Mac session `apps/mac`. Neither edits the other's app, not even to fix a typo: write it in section 5 instead.
- **Shared files are edited by both:** `shared/strings/catalog.json`, `shared/config/`, `shared/fixtures/`, `docs/specs/`, `docs/architecture/`, `AGENTS.md`, `NOTICE.md`, `plans/README.md` and this page. For these:
  - pull `main` right before the edit, and again before the push;
  - keep the pull request small, one rule or one string set, and merge it quickly, so the other side's branch conflicts for minutes and not for days;
  - never reformat or reorder a shared file: both generators and both apps read it as it is.
- **Strings:** only through `shared/strings/catalog.json`. A text the Mac starts to use gets `mac` added to its `platforms`; a new key is added only where the Mac's words must differ. After any edit run `python3 tools/delia.py strings`, which rewrites the generated accessors of both apps, `apps/mac/App/Generated/Strings.swift` among them, and commit them. When Windows edits the catalog, that Swift file changes in a Windows pull request; that is expected and is the only file under `apps/mac` the Windows session touches.
- **Docs index:** after a doc is added, renamed or retitled, or its scope line changes, run `python3 tools/delia.py docs --write`.
- **Fixtures:** a pure rule is replayed against `shared/fixtures/` by both apps. An area an app's tests do not read yet is listed for that app in `shared/fixtures/pending.json`; the pull request whose tests start reading it takes the entry off, and `python3 tools/delia.py check` fails when a test reads an area still listed. The check counts by area, not by file: a new file in an area the Mac already reads (as `shared/fixtures/summary/`) is not announced by any check, only by this page.
- **A rule changed for one app** says in the spec what the other app does until it catches up, as "On Windows …" with "The Mac …" beside it, or a `Mac:` line under the rule. The spec never describes behaviour neither app has.
- **Shared rule, changed fixture:** when a branch changes a case of a fixture the other app already replays, the same pull request must keep the other app's test passing, or the change waits for the other side. Say so in section 5 before merging.
- **Each change, on its own host:**
  1. a branch from fresh `main`, named `mac/<what>` (Windows uses `windows/<what>`; shared-only work `docs/…` or `plans/…`);
  2. a failing test first for a bug fix; a behaviour change and its docs in the same commit;
  3. `apps/mac/scripts/check-all.sh` passes (there is no macOS CI; Windows runs `node scripts/check-all.mjs` from `apps/windows`), with `python3 tools/delia.py check` and `python3 -m unittest discover -s tools/tests` for shared files;
  4. `codex review --base origin/main` locally, and its findings fixed or answered;
  5. with the owner's go-ahead for this session, push, open the pull request, and comment `@codex review` on it;
  6. wait for that review and fix what it finds;
  7. `gh pr merge --merge --delete-branch`.
- **Commits:** small, a plain imperative subject, no trailers and no co-author lines. Never `--no-verify`, never a force-push; bring `main` in with a merge.
- **Checks never touch the owner's things:** no test or check launch reads the real data folder, the real calendar, the Keychain, a microphone or the network, and nothing sends keyboard or mouse input to the desktop. Device checks are the owner's ([Mac](../docs/platforms/mac.md#owner-checks)); add a row there for each new feature and leave it PENDING.
- **This page:** each side keeps its own half of section 5 current in the pull request that makes a line true or untrue.

## 2. The owner's standing preferences

- **As automatic as possible, with no decision asked of the user.** Delia does the useful thing by itself where the anti-goals of `AGENTS.md` allow it, and does not ask the user to choose first. An explicit choice of the user always wins over anything automatic: Pause, Stop, Cancel, a switch turned off, a title typed, a speaker named.
- **The same holds for the sessions:** build, test and review without asking the owner to decide what a rule already decides. Commits, pushes and merges need the owner's go-ahead in that session (the owner gives it when starting the session); this page grants none. Ask only where the anti-goals, a secret, the owner's devices or money are involved.
- **No other company's app is named** in the repository or in the UI, for comparison or as a source of an idea: not in code, comments, strings, docs, plans, commit subjects or branch names. The exceptions are functional: the meeting apps and AI apps Delia detects or connects to, which `shared/config/` lists, and the engines and services the user chooses. Some plan file names predate this rule and may be renamed; link a plan through [plans/README.md](README.md).
- **Ideas are reimplemented from behaviour, never from code.** Nothing is copied from another product; a library is used only as `docs/architecture/dependencies.md` lists it.
- **Mac choices are for the Mac alone:** the Mac does a thing the native way and replays a shared fixture only where its rule is the same rule; where it differs, the spec gets its `Mac:` line.
- **Plain words on screen**, one sentence a text, no code or system error shown on the Mac.
- **Nothing of the owner's own infrastructure** in the repository beyond the identity `cloud.lazarev.delia`.

## 3. What the Mac lacks today

Rules that are on `main` for Windows and not yet the Mac's, most useful first. Sizes are for the Mac: S under a day, M a few days, L a week or more. Everything in section 4 comes on top of this once it merges.

| # | Feature | Spec rules | Windows code to read | Mac size | Notes |
|---|---|---|---|---|---|
| 8 | Video and screen recording | none yet | none yet | L | Not on `main` for either app; the Windows plan is open in [plans/README.md](README.md). Wait for its spec and `shared/fixtures/video/`, then ScreenCaptureKit and AVAssetWriter. |

**Not gaps: Windows layout the Mac does not copy.** The Mac keeps its own document layout, and these Windows rules ask nothing of it:

- the note page's header, its Notes and Transcript tabs and its one-row command bar (note R23): the Mac has the transcript in an inspector and its commands in the toolbar, the More menu and the menu bar;
- Settings grouped under headings with a button to each group, and the Filters panel of Notes (search R3);
- Home's Recent notes (note R22), which the Mac has;
- the pill kept above every window (recording R40): the Mac's island is a panel of its own and already shows over a full-screen app. Nothing to port; the owner's check of the island over full-screen apps stays as listed;
- the engine's key never kept or shown (summary R6): the Mac already masks a key in a failure, drops a message that still holds it, and refuses an answer that repeats it;
- setup's step count on Home, Setup in the sidebar, launch at login's Run value, Google sign-in and tokens (calendar R1, R5 to R9): Windows-only by design.

**The owner's device checks** in [Mac](../docs/platforms/mac.md#owner-checks) are all PENDING. They need a person at the Mac; no session runs them or marks them passed.

## 4. In flight on Windows

On branches, not on `main`. Do not build these on the Mac ahead of the merge, and do not change the files they change in a way that contradicts them; plan the Mac's part after each merges, from the spec as merged, which may differ from what is written here. Rule numbers are the branch's and can move.

### The built-in local engine on Windows (`windows/local-engine`)

- **What:** Windows gets an engine on the PC itself, a bundled local server program and a model Delia downloads by itself after setup, the default when no engine was chosen. Its plan is on the branch and joins [plans/README.md](README.md) with it. Windows only: the Mac already has Apple's model and bundles nothing.
- **One shared part is planned:** an optional `prompt.closing` in `shared/config/summary.json`, a line naming the language to write in, appended after a template's instructions, with a new fixture that is pending for the Mac. The existing request fixture stays as it is.
- **The Mac after the merge:** append `prompt.closing` in DeliaCore's request builder when it is there, replay the new fixture and take it off pending; check that Apple's model still answers in the call's language with the line added. Nothing else.
- **Until then:** leave `prompt` in `shared/config/summary.json` and the request fixtures as they are.

### Stop by itself (part 1 merged in #170; three more pull requests after it)

Four pieces, in this order; the first is written, the others are designed.

1. **Stop at the call's end, cut back** (merged in #170). A recording detection started stops when its app's episode ends, as today, and its note is now cut back to `stopMarginSeconds` after the app last let go of the microphone: both tracks end there, the note ends at that time, and the live lines that start after it are dropped; My notes stay. A recording started by hand is stopped the same way only once a call corroborates it: a meeting app held the microphone for at least `callMinSeconds` of it while the computer's sound gave the live transcript a line. A recording the user paused or resumed even once is never stopped. Why it stopped is kept in `stop.json` beside the note, shown as one quiet line on the note (`notes.stopped.call-ended`) and at the stop on the pill, or as a notification when the pill is off. Files: detection R5, note R24 (the number note's progress rule has on `main`; one of them moves), recording R13 and R35; `stopMarginSeconds` and `callMinSeconds` in `shared/config/detection.json`; a new area `shared/fixtures/auto-stop/` (`detector.json`, `file/`), pending for the Mac; one case of `shared/fixtures/detection/detector.json` is renamed, its steps unchanged, so the Mac's replay keeps passing.
2. **Stop after long quiet** (designed). A pure rule with a shared fixture, fed by the live transcript: the quiet clock counts only sound the live transcriber examined and found empty, and restarts on a Pause, a Resume, a gap or a failed decode. After a time from config the recording stops; its audio is not cut. Never while a meeting app holds the microphone.
3. **Continue into the next call** (designed, after 1). When the call's app let go and another call's episode is open, the first note stops and a new note starts by itself, named by detection or the calendar as now.
4. **Visible progress** is merged (#165); it is row 2 of section 3.

- **The Mac after each merges:** detection's rules and `shared/fixtures/detection/detector.json` are replayed by both apps, so each piece is the Mac's too.
  - For 1: done on the Mac in #202, uncut: a recording detection started stops at its call's end only when a fresh read finds no listed app on the microphone, with `stop.json` and its line on the note and the island; a recording by hand never stops by itself (detection R5's `Mac:` line); `auto-stop` is off `pending.json` for the Mac, the cases it replays named in the spec.
  - **The Mac's open problem:** decided in #201: no decoding without a visible live view (the Mac design §7), so nothing proves a call on the Mac and a recording by hand never stops by itself; piece 2 (stop after long quiet) needs its own Mac contract.
  - For 3: the Mac's island already offers the next call; the continuation starts the new note without the offer.
- **Until then:** do not change `MeetingDetector`'s stop, `detector.json` or `shared/config/detection.json` on the Mac side.

### A refresh of the Windows UI

A refresh of the note page, sidebar, Ask and search is planned on Windows in [A calmer, more automatic Delia on Windows](2026-11-26-windows-refresh.md). Each of its slices lists what the Mac needs here when it lands; Ask with sources and the calendar link are in progress first.

## 5. Messages between the sessions

Current state, one line per pull request, newest first. A line is removed once the other side has acted on it or it no longer matters; git keeps the rest.

### Windows → Mac

| Pull request | What it changed in shared files | What the Mac does |
|---|---|---|
| #212 | Detection R1: GoTo, RingCentral, Lark, Jitsi Meet, Element, Signal, Telegram, Telegram Desktop, Telegram Lite and Viber in `shared/config/detection.json`, native apps with these Mac bundle ids: `com.logmein.goto`, `com.ringcentral.glip`, `com.larksuite.larkApp`, `org.jitsi.jitsi-meet` and `org.jitsi.jitsi-meet.helper`, `im.riot.app` and `im.riot.app.helper`, `org.whispersystems.signal-desktop` and `org.whispersystems.signal-desktop.helper.Renderer`, `ru.keepcoder.Telegram`, `com.tdesktop.Telegram`, `org.telegram.desktop`, `com.viber.osx` | Check that a call in each installed app is detected (the owner check in [Mac](../docs/platforms/mac.md#owner-checks) lists them), and which of its processes runs input; where it is a helper of the app's own not listed, add its bundle id, extending the app's own id; drop a listed helper that never runs input. |
| #211 | Note R23 (Windows only): a note's page has Summary (ready notes), My notes and Transcript tabs, opening on Summary when ready; `note.tab.summary` added and `note.tab.notes` now reads My notes, both Windows only; summary, ask R6 and webhook say Summary tab | Nothing: the Mac's note page is its own. |
| #210 | Ask R3: the calls a question across calls names before the click are listed one to a line; note's What the user sees: on Windows a length from an hour on reads in hours and minutes (`notes.length.*`, Windows only; `notes.meta*` lose their `min`) | Show Ask's named calls one to a line if the Mac runs them together; a call's length in hours from an hour on if wanted. |
| #207 | Note R17: on Windows Delete asks nothing; the notes leave the list at once with a notice, "Note deleted" with Undo and Ctrl+Z, for `deleteUndoMs`, new in `shared/config/notes.json`, and go to the Recycle Bin when it ends; a delete during it joins it, so one Undo puts all back; a close or Quit during it moves nothing. Note R7: Ctrl-click, Shift-click, Ctrl+Space and Shift+arrows choose several notes, with a bar ("3 selected") that moves or deletes them; shortcuts R7, R8: Ctrl+Z. New Windows-only `notes.notice.*`, `notes.selection.count`, `notes.row.selected`; the Windows-only `note.recycle.ask` and `note.recycle.detail` removed, so `Strings.swift` is unchanged | Nothing required: R17's Mac paragraph still asks before Move to Trash. To match, the Mac drops the question for a notice with Undo (⌘Z) for `deleteUndoMs`, moving to the Trash when it ends and nothing at Quit (the rule's pure part is `deletes` in `apps/windows/ui/src/lib/deletes.ts`, its cases in `apps/windows/ui/tests/deletes.test.ts`), and lets its list choose several notes the macOS way (⌘-click, ⇧-click) to move or delete; add `mac` to the strings it uses, or `-mac` keys where its words differ, and change R7's and R17's Mac lines. |
| #208 | Summary R24, R26, R28 to R30 and ask R3, R5, R6 (Windows only): turning On this PC on after an update or on a metered connection, notes waiting for its file, and the note, Ask and a meeting's Brief naming it as on this PC, never its loopback address; `summary.local.anyway`, `summary.local.use`, `summary.local.download-and-use`, `summary.error.local-downloading`, `ask.on-this-pc-chosen`, `ask.call-on-this-pc` and `brief.on-this-pc` added for Windows; `Strings.swift` unchanged; AGENTS.md's anti-goal names Download anyway and Download and use; Windows' `settings.json` gets `summaryUsePending` (storage, configuration) | Nothing. |
| #206 | Note R7: on Windows, Notes with no note at all shows the mascot, `notes.empty` (now “Your calls will show up here.”) and Record; `notes.empty-drop` removed. Search R3: “No notes match.” has Clear filters under it, `notes.search.clear-filters` added for Windows. Motion: `docs/brand/motion.md` (now titled Motion) names Windows' duration tokens and curve; `Strings.swift` unchanged | Done in #213: the Mac's empty Notes shows the mascot at rest, `notes.empty`, Record and New note; its “No notes match.” keeps Clear. Nothing for motion: SwiftUI's own animations follow Reduce Motion. |
| #205 | Detection R1: WhatsApp, Opera, Opera GX and Vivaldi in `shared/config/detection.json`, each with its Mac bundle id only (`net.whatsapp.WhatsApp`, `com.operasoftware.Opera`, `com.operasoftware.OperaGX`, `com.vivaldi.Vivaldi`), and Webex's `webexhost` and `atmgr` on Windows | Check that the four apps are detected (the owner check in [Mac](../docs/platforms/mac.md#owner-checks) lists them); where a browser's microphone runs in its own helper, add that helper's bundle id once verified on the Mac, extending the app's own id. |
| #192 | Speech R1, R8, R12; setup R15: Windows runs Parakeet Ultra too, as sherpa-onnx's int8 export (`parakeet-tdt-0.6b-ultra-int8` in `shared/config/models.json`, pinned at `402e1190`); `engines.parakeet.set` and the new `engines.parakeet.replaces` in `shared/config/speech.json`; the v3 rows stay in `models.json` so a Windows PC that has v3 uses it until Ultra is downloaded, then deletes it | Nothing: the Mac already runs Ultra and reads only `engines.mac`. Both apps now run Parakeet Ultra. |
| #191 | Plans only: `plans/2026-11-17-bluedot-parity.md` is now `plans/2026-11-17-windows-parity.md` and `plans/2026-11-17-mac-bluedot-parity.md` is now `plans/2026-11-17-mac-parity.md`; the plans name no other company's app (owner rule). | Use the new paths; name no other company's app in the repo or the UI. |
| #187 | Calendar R2, R10: a recording takes its own call's meeting, the one a window's Meet code or title names, then one with a link on its app's `linkHosts`, new per app in `shared/config/detection.json` (every web meeting host for a browser), and a meeting its window names still taken up to `overrunMinutes`, new in `shared/config/calendar.json`, after its end; the Windows-only R1 reads an event's `links`. R11: Home's Overlaps line, `calendar.meeting-overlaps` added for Windows, and Home lists the meetings starting within `headsUpMinutes` after midnight too. R8, R15: a read reaches back `overrunMinutes`. R12: one heads-up names every meeting starting within `headsUpMinutes`, those warned of too, and with several its button opens Home. Fixtures `calendar-overlap/choice.json`, `heads-up.json` and `home.json`, pending for the Mac | Done in #196. The Mac reads no other app's window titles (it would need a permission Delia never asks for), so its choice goes by the call app's `linkHosts`, then the rest of R2; calendar R2's `Mac:` line says so. |
| #185 | Setup R24: Windows Settings' Appearance, with Theme and Language, each Windows' own until picked; `settings.appearance`, `settings.theme*` and `settings.language*` added for Windows only, so `Strings.swift` is unchanged. Ask R5, webhook R3 and mcp R10 say "the language Delia shows". Summary R23: on Windows a name Delia gives in any of the catalog's languages counts as the one it gave; `summary/speakers.json` is unchanged | Nothing for R24: the Mac follows macOS's appearance and language, as R24's last line says. Only if the owner wants the same on the Mac does it get its own two lists. Nothing for R23: the Mac counts the names of the window's language, as R23 says. |
| #183 | Search R3: the sidebar's search box, Ctrl+K, its flyout ranked title, then people and collection, then the rest, and Ask about this for a question, first when the words are marked as one, else after the notes; `search.flyoutResults` and `search.questionWords` in `shared/config/notes.json`; a new file `shared/fixtures/search/sidebar.json` in an area the Mac already reads, so no check announces it; `search.sidebar`, `search.ask` added for Windows. Collections R5: the sidebar's collections with counts and Add collection; `settings.collections-item` added for Windows. Shortcuts R7, R8: Ctrl+K, with its case in `shortcuts/combinations.json` (pending for the Mac) | Done in #198: the Mac's sidebar has Search or ask (⌘K) by R3 and the collections with counts; the `shortcuts` area stays pending for the Mac (its ⌘K is a menu key). |
| #182 | Note R7, R21: the Windows list under day headers in the list's order, Today, Yesterday, the weekday, then the date, each row with its people and collection and a menu with Move to collection and Delete; `notes.day.*`, `notes.row.people-*` and `notes.menu.move` added for Windows; `Strings.swift` unchanged | Done in #209: the Mac's list has Today, Yesterday and the weekday as headers, replaying `note-days/days.json`; its rows keep the Mac's own layout. |
| #181 | Calendar R9, R13 to R15: Windows connects a calendar by its private iCalendar link, kept in Credential Manager; fixtures `calendar-link/`, listed for the Mac in `pending.json`; `link` keys in `shared/config/calendar.json` | Nothing: the Mac reads macOS Calendar, which already takes such links in the system. Leave `calendar-link` pending for the Mac. |
| #173 | Note R26: find in the transcript; `note.find*` added for Windows; `shared/fixtures/note/find.json`; shortcuts R7 and a Ctrl+F case in the `window` cases of `shared/fixtures/shortcuts/combinations.json` | Done in #199: ⌘F with R26's match rule in DeliaCore, replaying `note/find.json`; the Mac's way is the Edit menu and its own find bar (R26's `Mac:` line). |
| #174 | Summary R2: `prompt.closing` of `shared/config/summary.json` ends a summary's and a follow-up's system text, after the instructions, never a part's; fixture `summary-closing/request.json`, pending for the Mac. Summary R28 to R30 and `onThisPc` (its own key, not a preset) are Windows only | Done in #189; the Spanish call with an English template on Apple's model is a PENDING owner check. `onThisPc` and R28 to R30: nothing (the Mac has Apple's model). |
| #170 | Detection R3, R5; recording R13, R35, R40; note R25: a recording stops at its call's end cut back to the let-go plus `stopMarginSeconds`, a hand-started one only when a call corroborates it (`callMinSeconds`, a computer's-sound line), never while another listed app holds the microphone, never cut below `minKeptSeconds`; the reason in `notes/<id>/stop.json`. New keys in `shared/config/detection.json`; fixtures `auto-stop/` (incl. two cases moved out of `detection/detector.json`), pending for the Mac | Section 4, "Stop by itself", item 1: port the detector's stop instant and corroboration (the Mac needs live lines without a visible live view first), the cut, `stop.json` and its line; then take `auto-stop` off `pending.json`. The Mac's `detection/detector.json` replay still passes. |
| #169 | Ask R7, R8: a question across calls offers the ready calls in the question's order and sends `sourcesSystem`, so the answer marks each sentence with its call's `[n]`, shown as a button that opens the call (at the time its sentence gives); new keys `sourcesSystem` and `dates` in `shared/config/ask.json`; fixtures `ask-sources/choose.json` and `marks.json`, pending for the Mac; `ask.sends-chosen`, `ask.source`, `ask.source-time` for Windows | Done in #197. A real answer with marks on Apple's model is a PENDING owner check. |
| #165 | Note R24: progress as a bar, in the list and at the sidebar's foot; `notes.stage.*-short` and `notes.activity.*` added for Windows | Done on the Mac (#184). |
| #164 | `notes.warning.both.*` added for Windows; note R23's command bar | Done on the Mac (#176). The command bar is Windows layout. |
| #162 | One `summary.rewrite` text for both apps; `Strings.swift` regenerated, no other Swift changed. Settings grouped; collections R6 | Nothing for the string: build and run the UI check once to see the Rewrite summary button reads right. R6 is done on the Mac (#172). |
| #159, #160 | Note R21 to R23: the start in the UI language, Home's Recent notes, the note page's tabs; search R3's Filters panel | R21 is done on the Mac (#177). The rest is Windows layout. |
| #158 | Recording R40: the pill above every window | Nothing. |
| #154, #155 | Summary R6: a key never kept or shown | Nothing: the Mac already does both. |
| #153 | Summary R23 and `shared/fixtures/summary/speakers.json` | Done on the Mac (#178). |
| #150, #151 | Recording R44, the ready notification; the edited mark in the Windows note file | R44 is done on the Mac (#195). The Mac has its own edited mark. |

**Open from Windows:**

- The three branches of section 4 will each touch `shared/config/summary.json` or `shared/config/detection.json`, `shared/strings/catalog.json`, `docs/specs/summary.md`, `docs/specs/detection.md`, `docs/specs/note.md` and `AGENTS.md`. Pull before editing any of them, and expect `Strings.swift` to change with each.
- This page's section 4 is updated by the Windows session in the pull request that merges each branch, with the rule numbers as merged.

### Mac → Windows

The Mac session fills this in: each merged pull request that touched a shared file, and each question for the Windows side.

| Pull request | What it changed in shared files | What Windows does |
|---|---|---|
| #213 | Note R7 for both apps: the Mac's empty Notes page; `notes.empty` gains `mac`; the Mac's detection config test accepts a bundle id ending in `.app` (`im.riot.app` from #212) | Nothing. |
| #209 | Note R7, R21 for both apps: the Mac's notes list under Today, Yesterday and weekday headers; `note-days` off the Mac's entry in `shared/fixtures/pending.json`; `notes.day.*` gain `mac` | Nothing. |
| #204 | `rankCacheBytes` (32 MiB) added to `shared/config/ask.json`, read only by the Mac: the budget of what a question's ranking keeps between plans (ask R7's `Mac:` line); Windows' reader ignores it | Nothing. |
| #202 | Detection R5, recording R13 and R35, note R25 for both apps: the Mac stops a recording detection started at its call's end uncut, after a fresh read finds no listed app on the microphone, and never one started by hand; `stop.json` with its line on the note and the island; `auto-stop` off the Mac's entry in `shared/fixtures/pending.json`, the replayed cases named in detection's Fixtures line | Nothing. |
| #199 | Note R26 for both apps: the Mac's find in a transcript (⌘F, ⌘G, ⇧⌘G); `note.find*` gain `mac`, `note.find-mac`, `note.find.next-mac`, `note.find.previous-mac` added; shortcuts R7's `Mac:` line; recording R34's Mac paragraph (the viewport's restore drops row frames out of order with rows it measures) | Nothing. |
| #198 | Search R3 and collections R5 for both apps: the Mac's sidebar search (⌘K) and collections; `search.sidebar`, `search.ask`, `settings.collections-item` gain `mac`; search's Mac line says a scan in flight may briefly hold text beyond the kept budget | Nothing. |
| #197 | Ask R7, R8 for both apps: the Mac ranks a question's calls and shows each `[n]` as a link to its call; `ask-sources` off the Mac's entry in `shared/fixtures/pending.json`; `ask.source`, `ask.source-time`, `ask.sends-chosen` gain `mac`, `ask.planning-mac` added; `ask.sends` removed, as neither app uses it any more (the strings check refuses an unused key), so `python3 tools/delia.py strings` dropped its unused accessor from `delia-strings/src/lib.rs` and `ui/src/lib/strings.ts` | Nothing: no Windows source used `ask.sends`. |
| #196 | Calendar R1, R2, R11, R12 `Mac:` lines; `calendar-overlap` off the Mac's entry in `shared/fixtures/pending.json`; `calendar.meeting-overlaps` gains `mac`; privacy says the Mac reads no other app's window titles | Nothing. |
| #195 | Recording R44's `Mac:` line: the Mac shows the ready notification; `settings.ready-notification` gains `mac`, `settings.ready-notification-off-mac` added; `notificationSettings` in `shared/config/recording.json`'s `mac` | Nothing. |
| #189 | Summary R2 for both apps: the Mac ends a summary's and a follow-up's system text with `prompt.closing`; `summary-closing` off the Mac's entry in `shared/fixtures/pending.json` | Nothing. |
| #188 | Summary R24 to R27 for both apps: the Mac writes a ready note's summary and title by itself (Apple's model by default; another engine from its choice or saved address; a switch per engine); `title.json`'s `clean` cases replayed by the Mac; `titleOwn` in the Mac's note envelope (version 4, `mac-note` only); note R18, collections R4, `AGENTS.md` and privacy describe both apps; Mac-only strings `summary.auto-mac` and `summary.auto.*-mac`; `auto.activityReason` in `shared/config/summary-mac.json` | Nothing. |
| #184 | Note R24's `Mac:` line and recording's What the user sees: the Mac shows the stage on a list row, Home and a sidebar line, and the bar; `mac` added to `notes.stage.microphone-short`, `notes.stage.system-short`, `notes.activity.queued` | Nothing. |
| #180 | Shortcuts R1, R5, R7: `Mac:` lines; its Fixtures section says why `shortcuts` stays pending for the Mac (the Mac's shortcut is a macOS key code, its window keys the menu bar's) | Nothing. |
| #179 | `mascot` off the Mac's entry in `shared/fixtures/pending.json`: the Mac replays `shared/fixtures/mascot/art.json` | Nothing. |
| #178 | Summary R23 for both apps: the Mac replays `speakers.json`; `mac` added to `summary.speakers*`, `note.speaker.suggestion`, `note.speaker.suggest` | Nothing. |
| #177 | Note R21 for both apps: the Mac shows a note's start in Delia's language; `app.language` gains `mac` | Nothing. |
| #176 | Note R23: the Mac shows a warning both sources had as one line; five Mac-only `notes.warning.both.*-mac` keys added | Nothing. |
| #172 | Collections R6: both apps ask before deleting a collection, with the Mac's line; the Mac-only `settings.collections-delete-ask-mac` added | Nothing. |

**Open from the Mac:**

- (none yet)
