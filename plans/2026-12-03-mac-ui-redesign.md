# Mac UI redesign: from any call to its summary in one click

The Mac's redesign of its pages: `apps/mac/App/Pages`, `apps/mac/App/MainWindow.swift`; open.

Design, 2026-12-03, for `main` at 2e779a61 plus the in-flight branches.

Read: the Mac's local UX audit, the note-tabs, window-size and disclosure-label briefs and note-tabs' work in
progress on its own branch, [the On this Mac design](2026-12-03-mac-on-this-mac.md) (ruling 6, Owner ruling), `AGENTS.md`, `docs/platforms/mac.md` (main
window, note page, island, menu-bar icon, UI check), the Mac lines of note, summary, calendar, search, ask, people,
collections, setup, import and recording, [`delia-mac-design.md`](delia-mac-design.md) §6, the Mac sources named in the brief, the brand
tokens and `docs/brand/colours.md`, and Windows' Home, Notes, Meetings, NoteDetail, SummaryPanel and Settings for flows.

No UI-check picture exists in any checkout or worktree yet (the UI check's reports are absent everywhere),
so every judgement here is from the code. Section 7 lists what needs eyes.

**Foundations, kept as they are:** note-tabs (Summary, My notes, Transcript; the opening rule; panels fill; no inspector),
window-size (a smallest window, 735 by 560, half a 13-inch laptop's screen, with the sidebar 197 to 260 points and the page at least 538; Meetings grows; Home stays a narrow launcher), disclosure-label (whole-title
folds), and On this Mac (summaries and titles written by themselves; its download during setup; its lines wherever this
design says "waiting"). The island keeps its design: it is already the right shape.

## 1. Principles

1. **The summary first.** Owner: "if user want to open mn of meeting - that really hard to understand." Every way into a
   ready call lands on its Summary; every list that shows a call shows its summary's first sentence; a recorded meeting is
   one click from its call.
2. **One call, one page, three tabs.** "I want to see transcript, summary and etc instead only notes - check how on win."
   The header says which call this is; everything else is in Summary, My notes or Transcript.
3. **The list stays beside what you opened.** Journeys 1, 2 and 4 (audit): read a call, then the next. Notes and Meetings
   keep their list beside the call, arrows move through it, and so nothing needs a way back.
4. **Fill the window, never need more than it has.** "The note page does not scale"; Home went blank in a tiny window. A
   smallest size, panels that fill, two panes that fold to one when narrow, and on a wide window a side column, never
   longer lines.
5. **Delia does the work; choices wait in menus.** "Summaries must be written by themselves as on Windows"; no decisions
   asked. Nothing on the way to a summary asks a question: template, language, collection and Transcribe Again live in
   menus, and a choice the user makes wins and stays.
6. **Plain words, one word per thing.** Non-technical users. Summary, My notes, Transcript, Recorded, Transcribing; "Ready"
   never means half ready; each message is one sentence with at most one button.
7. **Click where you look.** "Folds open only from their arrow." Whole rows, whole titles and whole meeting rows are the
   targets, each a real button with a label that Tab reaches and VoiceOver reads.

## 2. Information architecture

```
+-- toolbar -------------------------------------------------------------------------------------+
| sidebar             | detail                                                                    |
| [Search or ask] cmdK| Home ............ one centred column, the launcher                        |
| Home          cmd1  | Meetings ........ meetings list  |  the meeting's call, or the meeting   |
| Meetings      cmd2  | Notes ........... calls list     |  the call                             |
| Notes         cmd3  | a collection .... its calls list |  the call                             |
| Collections         |                                                                           |
|   Sales           4 |                                                                           |
|   + Add collection  |                                                                           |
| (spinner) Transcribing: 1 more                                                                  |
| Settings            |                                                                           |
+---------------------+---------------------------------------------------------------------------+
```

- **The split view** stays two columns (sidebar, detail), the system's own, with its toggle. Settings stays its own window
  (setup R23).
- **List pages are two panes** inside the detail (`HSplitView`): the list 240 to 400 points wide (300 at first), the call at
  least 380. While the detail is narrower than 620 points, one pane shows: the list, or the call with a back button at the
  toolbar's start, "All notes" (`home.all-notes`, exists, mac) or "Meetings" (`page.meetings`, exists), also ⌘[. At the
  smallest window with the sidebar shown, it folds; with the sidebar hidden, both panes show.
- **The sidebar tells the truth:** Notes (or the collection) stays selected while a call from it shows; a click on it shows
  the list with that call, never nothing. Meetings stays selected while a meeting's call shows beside it.
- **Opening a call from anywhere** (a Home row, a search result, the island, the ready notification, Open last note, an
  answer's source) shows it in Notes with its row selected and in view, on the tab note-tabs' rule opens: Summary when ready.
- **Notes opens on the newest call** (`NotesLibrary.lastCallID`), a collection on its newest; with none, the empty page.
- **Toolbar:** over the list, New note as a pull-down whose menu holds Import audio or video… (`note.new`, `notes.import`,
  exist), Filter, and the search field; over the call, Export and More. Notes' Collection menu goes: the sidebar's
  collections do the same.
- **The island and the menu-bar item** keep their roles (section 3).

**From anywhere to a call's summary:**

| From | Clicks | Lands on |
|---|---|---|
| The island's "Notes ready", or the ready notification | 1 | the call, Summary |
| Home's Recent notes | 1 | the call beside Notes, Summary |
| Notes | 0 to 1 | the newest call is already open; any other is one row |
| Meetings | 1 (2 from another page) | the meeting's call beside Meetings, Summary |
| The menu-bar item | 2 | Open last note |
| Anywhere, by keyboard | ⌘K, a word, Return | the call |

**What goes away:** the page swap from the Notes list to a call, and the dead click on Notes; the inspector and Show
Transcript's toggle (note-tabs); the Summary heading and its two pop-ups above the summary; the call page's Collection
pop-up, Transcribe Again button, Language pop-up and People block; "Open note" on Meetings' rows; "Ready" on rows and
"Writing your notes…" for transcribing; the level bars and the repeated newest line on Home and the call page while both
sources are fine, and the bars in the menu-bar menu; the calendar icon as the filter's button; Notes' toolbar Collection
menu and its separate Import button; Settings' single long scroll.

## 3. Screens

Labels are English. **(exists)** is a catalog key already on the Mac, **(add mac)** a key that exists for Windows only and
gets `mac`, **(new)** a new key with platforms `["mac"]` and the `-mac` suffix, English, Russian and Spanish together, each
one plain sentence (`tools/tests/test_mac_plain_language.py`). Wireframes are at the first window size, 1156 by 700.

### The call row (one view, used everywhere a call is listed)

```
Weekly sync                                        11:00      line 1: title, start (trailing)
42 min · Anna Petrova, Boris Lee +2                           line 2: length, people
We agreed to ship the new pricing page on Friday, and Boris   line 3: summary's first sentence,
will send the numbers by Thursday.                                    or what the call is at
```

- Line 1: the title, one line; the start trailing: "11:00" under a Notes day header, "Today at 11:00" on Home (`startShown`).
- Line 2, secondary: the length (`notes.length.*`, exists) and the first two people and how many more
  (`notes.row.people-two`, `notes.row.people-more`, add mac). A draft: "Not recorded yet" (`notes.status.draft`, exists).
- Line 3, secondary, up to two lines: the summary's first sentence once saved (first block that is not a heading, as plain
  text). Until then one of: "Recording" (`notes.status.recording`, exists); the stage over the thin bar, as today
  (`notes.stage.*`, exist); "Paused during the call" (`notes.stage.paused`, exists); "Transcribing"
  (`notes.status.processing`, exists; replaces `notes.status.writing`); "Writing the summary…"
  (`notes.status.summary-mac`, new) while a run goes or an automatic one waits; "Transcript ready"
  (`notes.status.transcript-mac`, new) when no summary is coming; "Failed" (`notes.status.failed`, exists). While a search
  is set, its snippet takes line 3.
- Data: `CallDetails`, a small cache of each shown row's people and summary sentence, read off the main actor only for rows
  on screen and again only when `SummaryRunner.saved[id]` or `NotePeople.saved[id]` changes. No timer, no scan.

### Welcome and setup

```
                              (mascot, 128 pt)

              Delia writes down your calls, right on your Mac.          welcome.title (exists)
                   Your recordings never leave this Mac.                 welcome.private (exists)

                             [  Get started  ]                           welcome.start (exists)
```

Unchanged. Get started's two macOS dialogs, each after its line (`welcome.microphone`, `welcome.call-sound`, exist), then
Home. Smallest window: the column is 560 at most and centred; nothing is cut at 735 by 560.

### Home: idle, getting ready, recording

```
                +----------------------------------------------------------+
                | (!) Delia needs your microphone to hear you.             |  only with a problem
                |                                [Open System Settings]    |  home.problem.*, capture.open-settings
                +----------------------------------------------------------+
                                     (mascot)
                                 [ (o) Record ]                              record.start; accent pill
                                    ctrl opt cmd R
                        Microphone: MacBook microphone  >                    microphone line (exists)
              Getting ready to write notes; you can already record.         home.getting-ready (exists)
                                 [=========-----]

   Today's meetings                                                          calendar.meetings (exists)
   14:00-14:30  Now  Video call                              [Brief] [Record]
   Pricing review
   Anna Petrova, Boris Lee
   ---------------------------------------------------------------------
   Recent notes                                               All notes      home.recent, home.all-notes
   (five call rows)
   Ask about your calls                                                      ask.heading (exists)
   [ A question about your calls                                  ] [Ask]
```

- **Getting ready:** one quiet line at a time: the speech step's (above), then, by the Owner ruling, the summary file's
  download, "Delia is downloading what it needs to write summaries on this Mac: 1.2 GB of 5.2 GB."
  (`summary.local.downloading-mac`, On this Mac PR 3) with the same bar; "Ready" once, fading.
- **Recording:**

```
                              (mascot, listening)
                         [ (#) Stop ]    [ Pause ]                           record.stop, record.pause
                               Recording · 12:03
                           [ Open live transcript ]                          home.open-live-mac (new)
                        Microphone: MacBook microphone  >
                   Computer sound: Not connected                             only with a problem
```

  Open live transcript shows the recording call (Transcript tab). A source's line shows only with a warning or while it is
  not connected (`sourceWarnings`, `record.source.off`, exist). The levels are still read while on screen, for the
  mascot's wave only.
- **Smallest window:** the column keeps its 520 at most; titles in rows cut with an ellipsis; nothing is blank.

### Meetings: the list beside the meeting

```
+--------------------------------+--------------------------------------------------------+
| Today                          |  Pricing review                              [^] [...] |
|                                |  Today at 14:00 · 42 min                               |
| 14:00-14:30  Now               |  Anna Petrova, Boris Lee +2                            |
| Pricing review              >  |  [>] ----------------------  31:12 left   1x           |
| Recorded · 42 min              |          [ Summary | My notes | Transcript ]           |
| We agreed to ship the new...   |  (the call page)                                       |
| 16:00-16:30          [Record]  |                                                        |
| Design review                  |                                                        |
| Yesterday                      |                                                        |
| 10:00-10:30   Standup          |  (grey: past, not recorded)                            |
+--------------------------------+--------------------------------------------------------+
```

- **A row:** its time, Now, Video call, its title and people, as today. A recorded one adds the call row's lines 2 and 3 as
  "Recorded · 42 min" (`meetings.recorded`, exists, now on screen) and the summary's first sentence, with a
  `chevron.forward`. Several recordings: one sub-row each, "Recorded · 14:02 · 12 min", each opening its own call. A past
  meeting with no recording is in the tertiary colour. Only Record stays on the row (today's, while Home lists it); Brief
  moves to the detail. The whole row is one button that selects it; arrows move.
- **The detail:** a recorded meeting shows its call page. Any other shows the meeting:

```
   Design review
   Today, 16:00-16:30 · Video call
   Anna Petrova, Boris Lee, Chen Wu
   [ (o) Record ]                                       only while Home lists it
   Brief                                                brief.button (exists)
   Delia writes this on this Mac from this meeting and your earlier calls with its people: 3.   [Send]
   (the brief's answer)
```

  A past meeting with no recording says "Delia didn't record this meeting." (`meetings.not-recorded-mac`, new). With nothing
  chosen: "Choose a meeting to see its summary or a brief." (`meetings.choose-mac`, new). The page opens at today as now,
  with nothing chosen.
- Before macOS allows the calendar: the one sentence and its button, full width, as now.
- **Smallest window:** folded: the list alone; a choice shows the detail with "Meetings" to go back.

### Notes: the list beside a call

```
+---------------------+--------------------------------+------------------------------------------------+
| [Search or ask]     | [New note v] [filter] [Search notes  ]                        [^]  [...]         |
| Home                | Today                          |  Weekly sync                                   |
| Meetings            | > Weekly sync           11:00  |  Today at 11:00 · 42 min                       |
| Notes          (sel)|   42 min · Anna Petrova, +2    |  Anna Petrova, Boris Lee +2                    |
|                     |   We agreed to ship the new... |  [>] ------------------------  31:12 left  1x  |
| Collections         |   Call with Chen        09:30  |        [ Summary | My notes | Transcript ]    |
|   Sales           4 |   30 min · Chen Wu             |  +------------------------------------------+  |
|                     |   Writing the summary...       |  | (the summary)                     [Copy] |  |
|                     | Yesterday                      |  +------------------------------------------+  |
| Transcribing        |   Standup               10:00  |  [Rewrite summary v]  Written on this Mac... |
| Settings            |   15 min · Anna Petrova        |                                                |
+---------------------+--------------------------------+------------------------------------------------+
```

- The list keeps day headers, ⌘-click, ⇧-click and ⌘A, the choice bar at its foot, the Trash notice, imports at its top
  and the empty page (mascot, "Your calls will show up here.", Record, New note), all as now.
- A plain click or an arrow shows the call beside it; the row stays selected.
- **Smallest window:** folded: the list alone, a row shows the call with "All notes" at the toolbar's start.

### The call page

```
  Weekly sync                                                   title, edited in place (title2, bold)
  Today at 11:00 · 42 min                                       meta line; while not ready, its status
  Anna Petrova, Boris Lee +2                                    a borderless button: the People popover
  [>] ---------------------------  31:12 left   1x  Save clip…  player, while the audio is kept (playback.clip-as)
  (warnings, a stop's line, progress or a failure with Retry: one line each, only when there is one)
                 [ Summary | My notes | Transcript ]            note-tabs' segmented control
  +----------------------------------------------------------+
  |  (the tab's panel, filling the rest)                     |
  +----------------------------------------------------------+
```

- **Header:** the people button reads "Anna Petrova, Boris Lee +2" (`notes.row.people-*`), or "Add person" (`people.add`,
  exists) with none; its popover is today's `PeopleView` under "People" (`people.heading`, exists), with Remove and Add
  person. The stage and progress lines, the failure and Retry, the waiting for setup and the audio copy's line stay as
  they are, each shown only when it applies.
- **Toolbar More** (`note.more`, exists), in this order: Copy the summary, Copy My notes, Copy transcript
  (`summary.copy.summary-mac`, `note.copy.notes`, `note.copy.transcript`, exist); Send to the webhook (as now); a divider;
  Move to collection with None and each collection (`notes.menu.move`, `notes.collection-none`, exist); Transcribe Again
  with Detect automatically and Russian (`note.retranscribe`, `note.language.auto`, `note.language.ru`, exist); for a
  recording or failed call Language with the same two (`notes.language`, exists); a divider; Delete audio
  (`playback.delete-audio`, exists); Move to Trash (`note.trash`, exists). Export stays its own button (`note.export`).
- **Summary tab**, top to bottom:

```
  +-----------------------------------------------------------------+
  | Decisions                                                [Copy] |   the summary first, in its card
  | - Ship the new pricing page on Friday.                          |
  | Tasks                                                           |
  | [ ] Boris sends the numbers by Thursday (12:41)                 |   a time selects Transcript
  +-----------------------------------------------------------------+
  [Rewrite summary v]                                                  summary.rewrite (exists): a click
  Written on this Mac, and nothing is sent.                            rewrites; its menu: Template, Language
  [Write a task list]  [Write an email after the call]  [Suggest speaker names]
  (each answer in its own card, with Copy)
  > Ask about this call                                                ask.call-heading (exists), folded
```

  | State | Shows, at the tab's top |
  |---|---|
  | Summary saved | the card, then the row above |
  | A run goes, none saved | spinner, "Writing…" (`summary.writing`), Cancel (`summary.cancel`) |
  | An automatic run waits | its sentence: `summary.waiting.call`, `summary.waiting.queue`, or On this Mac's `summary.local.preparing-mac` / `summary.local.downloading-mac`, `summary.local.call-wait-mac` |
  | None, none coming | Write summary (`summary.write-mac`), prominent, the same pull-down, the where-it-goes line under it |
  | The last run failed | one card, one sentence, at most one button, as now |
  | A newer Delia wrote it | `summary.error.newer-mac`, as now |

  Template and Language (`summary.template`, `summary.language`, exist) are inline pickers in Rewrite's menu, kept per call
  while the window lives, as now. When a summary lands while the tab shows, VoiceOver hears "The summary is ready."
  (`summary.ready-mac`, new).
- **My notes tab:** the editor fills the panel, "Write your notes…" (`note.my-notes.placeholder`, exists), the save line.
- **Transcript tab:** at its top edge, Find in transcript (`note.find`, exists, magnifier) and Speaker insights
  (`insights.heading`, exists, folded); the lines; Highlights (`notes.highlights`, exists) at its foot; while recording,
  Jump to live (`notes.jump-to-live`, exists).
- **Recording:** the header shows the dot and "Recording · 12:03" in the `recording` colour, Pause and Stop, the microphone
  line, and a source's line only with a problem; tabs My notes and Transcript (Transcript first, note-tabs). No level bars,
  no newest line: the Transcript tab has the lines.
- **Draft:** no tabs; title, "Not recorded yet", Record into this draft with the microphone line, and the editor with the
  cursor in it.
- **Smallest window (about 380 wide):** the title wraps to two lines, the people button cuts with "+n", the tabs keep their
  fixed width, the panel scrolls.

### Search and Ask

- **The sidebar's field**, "Search or ask" (`search.sidebar`, exists), ⌘K: typing lists, in place of the sidebar, compact
  call rows (line 1, then the line with the word or the summary's first sentence), calls whose people hold the words, Ask
  about this (`search.ask`, exists), and last "Show all in Notes" (`search.show-all-mac`, new), which opens Notes with the
  words in its field. Up, Down, Return and Escape as now.
- **Notes' field**, "Search notes" (`notes.search`, exists), over the list: typing a name suggests the person as a token
  ("Anna Petrova"), which sets the person filter. The filter button is `line.3.horizontal.decrease.circle`, "Filter by
  person or day" (`notes.search.filter-mac`, exists); its popover keeps Person, From, To and Clear. "No notes match." with
  Clear (exist).
- **Ask:** Home's Ask about your calls at Home's foot; Ask about this call at the Summary tab's foot; a meeting's brief in
  Meetings' detail and, on Home, under its row as now. An answer's source opens its call beside Notes.

### Settings: one window, seven tabs

```
+---------------------------------------------------------------------------------+
| General  Recording  Transcripts  Summaries  Calendar  Collections  Sharing       |  toolbar tabs, icons over words
+---------------------------------------------------------------------------------+
| Microphone                                 [ MacBook microphone  v ]            |
| [x] Also record the call's sound                                                |
| [x] Detect meetings                                                             |
|     (its detail line)                                                           |
| [ ] Record meetings automatically                                               |
| Recordings' audio  ...                                                          |
+---------------------------------------------------------------------------------+
```

| Tab (key) | Symbol | Holds |
|---|---|---|
| General (`settings.general`, exists) | `gearshape` | Start Delia when you sign in; Show a notification when notes are ready; Shortcut; Troubleshooting, folded unless a step failed |
| Recording (`settings.recording`, exists) | `record.circle` | microphone, call's sound, Detect meetings, Record meetings automatically, Recordings' audio and its copies |
| Transcripts (`settings.transcripts-mac`, new) | `text.quote` | Hide filler words in transcripts; Vocabulary |
| Summaries (`summary.settings.heading-mac`, exists) | `text.alignleft` | who writes, On this Mac's line and buttons, the automatic switch, Templates |
| Calendar (`calendar.heading`, exists) | `calendar` | what macOS allows, its button |
| Collections (`settings.collections`, exists) | `folder` | as now |
| Sharing (`settings.sharing`, add mac) | `square.and.arrow.up` | Webhook; AI apps |

560 points wide, each tab as tall as its content, scrolling only when taller than the screen. A failed setup step opens
General at Troubleshooting. Smallest: the window is fixed in width; a tall tab scrolls.

### The island and the menu-bar item

- **The island:** unchanged (rest peek with Record one hover away; recording with time, card with Stop, Pause, Open note;
  prompt and heads-up; Notes ready; a stop's line). Its Open note and Notes ready open the call beside Notes, on Transcript
  while recording and Summary once ready.
- **The menu-bar menu:**

```
At rest                                   While recording
  Record                ctrl opt cmd R      Recording · 12:03          (text)
  Microphone                       >        Pause
  ---                                       Stop                       ctrl opt cmd R
  Open Delia                                Microphone                       >
  Open last note                            Computer sound: Not connected   (only with a problem)
  Settings…                     cmd ,       ---
  ---                                       Open Delia
  Quit Delia                    cmd Q       Open last note             (the recording)
                                            Settings…  /  Quit Delia
```

  Every label exists (`record.*`, `tray.*`, `page.settings`, `capture.source-state`). Goes: the level bars and the newest
  live line in the menu (`CaptureControls`' menu form).

## 4. Visual system

Native first, brand in one place: the mascot and her coral live on Home, Welcome and the island; everything else is quiet
system type on the brand's `bg` and `surface`.

**Type ramp** (system text styles; no fixed sizes outside the mascot and the island):

| Use | Style |
|---|---|
| Welcome's line | `.largeTitle` semibold |
| The call's title | `.title2` bold |
| Section and day headers (Home, Meetings, Settings groups) | `.headline` |
| Row line 1, summary, My notes, transcript words, buttons | `.body` |
| Row lines 2 and 3, meta line, where-it-goes lines, every message | `.callout`, secondary |
| Times and counters | the line's style, `.monospacedDigit()` |
| Shortcut under Record, badges | `.caption`, secondary |
| Record and Get started | `.title3` semibold (as now) |

`.caption` never carries a sentence the user must read; Notes' rows move from `.caption` to `.callout`.

**Spacing:** 4, 8, 12, 16, 24, 32. Pages pad 24 (Home 32); Home's sections are 32 apart; a row pads 8 above and below; a
card pads 16 inside; header gaps: title to meta 4, meta to people 6, header to tabs 12, tabs to panel 12.

**Corners:** 8 for fields, the editor and inner cards; 12 for cards and panels (problem card, summary, answers, the meeting
card, the transcript panel; note-tabs' 8 becomes 12 when next touched); capsules for Record, Get started and the floating
notices; 20 for the island's card (`presence.json`).

**Colours** (from `shared/brand/tokens/delia-colours.json`, through `BrandColours`):

| Token | Light / dark | Role |
|---|---|---|
| `bg` | `#F8F5F0` / `#14141A` | every page behind the content, up under the toolbar |
| `surface` | `#FFFFFF` / `#1E1E26` | cards and panels: summary, answers, editor, problem card, meeting card |
| `text` | `#252530` / `#F7F3EE` | outlines of cards and pills under Increase Contrast; system label colours do the rest |
| `muted` | `#696377` / `#A6A1B8` | the mascot's still parts; text uses the system's secondary |
| `accent` | `#6B627D` / `#A6A1B8` | the app tint: Record, Get started, selection, links, segmented control |
| `recording` | `#BF263B` / `#FF4D5E` | the recording dot, "Recording · 12:03", Stop, the problem card's symbol |
| `success` | `#23734F` / `#7ED6AD` | the island's check; nothing else |
| `coral`, `peach` | brand | the mascot and her glow, find's current match and matches; never text (2.18:1 and 1.42:1 on light `bg`) |

Increase Contrast: cards and the editor take a 1-point `text` edge, pills an ink edge (as now), secondary text goes primary
in the island (as now). Nothing is told by colour alone: Recorded has a word and a symbol, recording a dot and a word.

**Materials:** the sidebar and toolbar take the system's Liquid Glass; content takes `bg`; cards take `surface` with no
shadow; the choice bar and the Trash notice take `.bar` and `.regularMaterial`; the island is black with no material.

**Symbols (SF Symbols):** Home `house`, Meetings `calendar`, Notes `doc.text`, a collection `folder`, Settings `gearshape`,
Record `circle.fill`, Stop `stop.fill`, a recorded meeting `waveform`, open `chevron.forward`, back `chevron.backward`, New
note `square.and.pencil`, Import `square.and.arrow.down`, Export `square.and.arrow.up`, More `ellipsis.circle`, Filter
`line.3.horizontal.decrease.circle`, Find `magnifyingglass`, people `person.2`, Copy `doc.on.doc`, a problem
`exclamationmark.circle`, waiting `hourglass`, Ask `bubble.left.and.text.bubble.right`, highlight `star` / `star.fill`. No
`sparkles`: writing a summary is a plain button.

**Motion:** the system's own for selection, popovers, folds and the sidebar; a tab change is instant; a summary that lands
fades in over 0.2 s; the mascot, the "Ready" fade and the island as now. Under Reduce Motion nothing moves but a plain fade
where the island already uses one. No hover effects on rows.

**Every list and panel has its three states:**

| Place | Empty | Loading | Failed |
|---|---|---|---|
| Notes list | mascot, "Your calls will show up here.", Record, New note | nothing until the first read (R7) | "Delia couldn't show your notes, but their files are safe." + Retry |
| Notes list, searched | "No notes match." + Clear | — | "The search is too long…" |
| Call pane | (the list's empty state) | clear while the bounded read runs | "This note is no longer there." |
| Summary tab | Write summary | Writing… + Cancel, or the waiting sentence | one card, one button |
| Transcript tab | the waiting-for-setup sentence | the progress line in the header | the failure + Retry in the header |
| Home's Recent notes | "Your notes will show up here." | — | the list's failure sentence |
| Meetings | `meetings.none`, or the calendar's sentence + button | nothing until the first read | "Delia couldn't read your calendar just now." |
| Meetings' detail | "Choose a meeting to see its summary or a brief." (new) | — | — |
| Sidebar search | "No notes match." | — | "The search is too long…" |

## 5. Accessibility

**VoiceOver.**
- Order: the sidebar (search, pages, collections, the transcribing line, Settings), the list (its search and filter, then
  rows by day, each day header a heading), the call (title, meta, people, player, status lines, the tabs, the panel), then
  the toolbar.
- A call row is one element: "Weekly sync, Today at 11:00, 42 min, Anna Petrova, Boris Lee +2, We agreed to ship…", with
  Rename, Move to Trash and Choose as actions (as now).
- A meeting row: `meetingRowLabel` (time, title, Recorded), a button, the summary sentence as its value; the chevron hidden.
- The people button: label "People", value the names; the popover's Remove buttons name the person (as now).
- The tabs: one segmented control, each segment its tab's name; Rewrite summary: a menu button whose primary action is
  named "Rewrite summary".
- Announcements, once each: a summary that lands while shown (`summary.ready-mac`), the Trash notice and its Undo, the
  sidebar search's count (as now).

**Keyboard.**

| Keys | Does |
|---|---|
| ⌘1, ⌘2, ⌘3 | Home, Meetings, Notes (View menu, titled by the page names) |
| ⌥⌘1, ⌥⌘2, ⌥⌘3 | Summary, My notes, Transcript of the shown call (View menu); ⌥⌘T stays as Transcript |
| ⌘[ | back from a folded call to its list |
| Up, Down | in a list, the next call, shown beside |
| Tab, ⇧Tab | sidebar, list, call header, tabs, panel; all controls with Full Keyboard Access |
| Return | in a meeting row, opens its detail; in a search, opens the active result |
| ⌘K, ⌘F, ⌘G, ⇧⌘G, ⌘R, ⌘N, ⌘E, ⌘⌫, ⌘Z, ⌘, | as now |
| Esc | closes a popover, clears the choice, leaves the search field |
| ⌘+, ⌘−, ⌘0 | the call's reading text bigger, smaller, as it was (PR 13) |

**Text size on macOS.** macOS has no system-wide Dynamic Type for apps; it scales only the sidebar (System Settings ›
Appearance › Sidebar icon size), which the system sidebar follows. So: text styles everywhere, no fixed sizes, and View ›
Bigger Text and Smaller Text for the call's reading text (summary, answers, My notes, transcript), four steps up and one
down (about 12 to 20 points), saved in `settings.json`. Every layout is checked at the largest step for cut text.

Also: Increase Contrast and Reduce Transparency through the system's materials and the `text` edges; Reduce Motion as
above; every hit target at least 24 by 24 points (rows and folds are whole-row targets).

## 6. Pull requests

Each lands after its foundations, is small, carries its docs (Mac lines only; current state), names its rules in tests
(`spec: <spec> R<n>`), adds any new App or AppTests file to `apps/mac/scripts/check-capture-controller.py`, runs
`python3 tools/delia.py strings` after a catalog change, and passes `check-all.sh` and the UI check with its pictures
looked at. An audit PR named "kept" keeps its scope from the audit; this section gives only what changes.

**Foundations:** F1 window-size (done, #272), F2 note-tabs (open), F3 disclosure-label (done, #274); F4 On this Mac PRs 1 to 4
(1 to 3 done, #264, #273 and #275). F4's PR 3 and this plan's PRs 2 and 10 change `SummaryView.swift`, `SummarySettings.swift` and the
catalog: whichever starts second rebases.

**PR 1. Call rows on Home and Notes** (audit PR 1, kept). After F1, F2.
- Also: "Transcribing" (`notes.status.processing`) replaces `notes.status.writing` in rows, the sidebar's line and the page
  line; row lines 2 and 3 in `.callout`.
- Files: new `App/CallDetails.swift`; `Pages/Sidebar.swift` (`NoteRow`, `rowLine`, `rowStatus`, `statusText`),
  `Pages/HomePage.swift` (`RecentNotes`), `Pages/NotesPage.swift`; `summaryPreview` in `DeliaCore/SummaryText.swift`.
- Strings: add mac to `notes.row.people-two`, `notes.row.people-more`; new `notes.status.summary-mac`,
  `notes.status.transcript-mac`.
- Specs: note.md R7 Mac paragraph (rows show people and the summary's first sentence), R24 Mac line (row words); summary.md
  R16 (a Mac line); mac.md Home and Notes bullets.
- Tests: `summaryPreview` (headings skipped, runs plain, empty), `spec: summary R16`; row line 3 per state and people "two"
  and "+n", `spec: note R7 R24`; a summary save re-reads one row only.
- UI check: `home.png` and a new `notes.png` show a row with people and a sentence and one with "Writing the summary…".

**PR 2. Summary first** (audit PR 3, kept). After F2 and F4 PR 3.
- Also: VoiceOver hears `summary.ready-mac` (new) when a summary lands while Summary shows.
- Files: `Pages/SummaryView.swift`; `UIRunCheck.swift` summary steps.
- Specs: summary.md R16's Mac line and "What the user sees on the Mac"; mac.md note page Summary bullet.
- Tests (`SummaryViewTests.swift`): the summary's first block sits above Rewrite; Rewrite's primary action runs with the
  picked template and language; with no summary, Write summary and the where-it-goes line show; the announcement,
  `spec: summary R14 R16`.
- UI check: `note-summary.png` shows the summary at the tab's top.

**PR 3. Meetings: a recorded meeting opens its call** (audit PR 2, kept; PR 8 later moves where it opens). After PR 1.
- Also: a past meeting with no recording is tertiary; `waveform` and "Recorded · 42 min" on screen.
- Files: `Pages/MeetingsView.swift`; `UIRunCheck.swift` meetings step.
- Specs: calendar.md R16 Mac line (no Open note; the row opens the call; Recorded and the sentence shown); mac.md Meetings.
- Tests: pressing a recorded row's action selects its call; an unrecorded past row is no button, `spec: calendar R16`.
- UI check: no `island.open` on Meetings; one row button whose label ends in Recorded; `meetings.png` shows it.

**PR 4. A lighter call header** (audit PR 4, kept). After F2.
- Files: `Pages/NotePage.swift`, `Pages/PeopleView.swift`.
- Specs: note.md R23 Mac line (header), R7 Mac line (status only while not ready); collections.md R5 Mac line (Move to
  collection in More); people.md R3 Mac line (popover); recording.md R32 Mac line (Transcribe Again in More); mac.md note page.
- Tests (`NotePageTests.swift`, `NotePeopleTests.swift`): More holds its items per state in order, `spec: note R23`,
  `spec: collections R5`, `spec: recording R32`; the people button opens the popover and Add person there adds,
  `spec: people R3`.
- UI check: the people step reaches Add person through the popover; `note-people.png` shows it; `note-summary.png` shows
  title, one line, people, player, tabs.

**PR 5. Find in transcript button** (audit PR 6, kept). After F2.
- Files: `Pages/NotePage.swift` (the Transcript panel's top bar). Specs: note.md R26 Mac line; mac.md find bar.
- Tests (`TranscriptFindTests.swift`): the button opens the bar for the shown call, `spec: note R26`.
- UI check: the find step opens the bar by the button; `find.png`.

**PR 6. During a call, and the menu-bar menu** (audit PR 5, kept and extended). After F2.
- Also: the recording call's header (dot, "Recording · 12:03", Pause, Stop, microphone line, problems only); the menu loses
  its bars and newest line.
- Files: `Pages/HomePage.swift` (`Recorder`), `CaptureControls.swift` (its menu and page forms), `Pages/NotePage.swift`.
- Strings: new `home.open-live-mac`.
- Specs: recording.md R36, R37 and R41 Mac lines where they list what Home, the page and the menu show; mac.md capture
  controls, menu-bar icon, Home.
- Tests (`HomeTests.swift`): Open live transcript selects the recording call on Transcript; a source's line only with a
  warning, `spec: recording R36 R41`.
- UI check: the call step's Home picture shows Stop, Pause, time, Open live transcript and no bars.

**PR 7. The list beside the call** (audit PR 8, kept and extended). After F1, F2, PR 1. Land alone.
- Also: Notes opens on the newest call; the sidebar stays truthful; the fold at 620 points with "All notes" and ⌘[; New
  note as a pull-down holding Import; Notes' Collection menu goes; ⌘1 to ⌘3 and ⌥⌘1 to ⌥⌘3 in the View menu.
- Files: `MainWindow.swift`, `Selection.swift`, `Pages/NotesPage.swift`, `Pages/NotePage.swift` (back button),
  `Pages/Sidebar.swift` (`sidebarItem`, `chooseInSidebar`), `AppCommands.swift`, `DeliaApp.swift` (Open last note).
- Specs: note.md R7 Mac paragraph; import.md Mac line (Import in New note's menu); search.md Mac line (the toolbar);
  collections.md R5 Mac line (no toolbar menu); shortcuts.md R7 Mac line; mac.md main window, Notes, keyboard.
- Tests (`NotesLibraryTests.swift`, `NotePageTests.swift`, new `ListBesideTests.swift`): opening a call keeps the list with
  its row selected; a click on Notes while a call shows keeps both; Notes opens on `lastCallID`; below 620 points one pane,
  and All notes goes back; ⌘1 to ⌘3 select the pages, `spec: note R7`.
- UI check: the select, close and reopen steps pass with the list in the window; new `notes-call.png` and
  `notes-call-small.png` (folded, All notes) at the smallest size.

**PR 8. Meetings beside the meeting** (new; supersedes where PR 3 opens a call). After PR 3, PR 7.
- Does: the list and detail of section 3; Brief moves from Meetings' rows to the detail (Home keeps its own); the row keeps
  Record only.
- Files: `Pages/MeetingsView.swift`, `Selection.swift`, the container PR 7 made, `Pages/AskView.swift` (brief in the detail).
- Strings: new `meetings.not-recorded-mac`, `meetings.choose-mac`.
- Specs: calendar.md R16 Mac line; ask.md R5 Mac line (where Brief is on Meetings); mac.md Meetings.
- Tests: a recorded row shows its call beside the list with Meetings still selected; an unrecorded one shows the meeting with
  Brief, and Record only while Home lists it; a past one says it was not recorded, `spec: calendar R16`, `spec: ask R5`.
- UI check: `meetings.png` (a recorded meeting's call beside), `meetings-brief.png`, `meetings-small.png` (folded).

**PR 9. Search: people as tokens, one way to Notes** (audit PR 7, kept). After PR 1 and PR 7.
- Files: `Pages/NotesPage.swift`, `NoteSearch.swift`, `Pages/Sidebar.swift` (results as compact call rows).
- Strings: new `search.show-all-mac`.
- Specs: search.md R2 and R3 Mac lines.
- Tests (`NoteSearchTests.swift`): a token sets `person`; a people-only match is listed; Show all hands the words to Notes,
  `spec: search R2 R3`.
- UI check: the search step picks a token; `sidebar-search.png` ends with Show all in Notes.

**PR 10. Settings in tabs** (new). After F4 PR 4.
- Files: `Pages/SettingsPage.swift`, `DeliaApp.swift` (the Settings scene's size), `UIRunCheck.swift` settings steps.
- Strings: new `settings.transcripts-mac`; add mac to `settings.sharing`.
- Specs: setup.md R14 and R23 Mac lines (tabs; a failed step opens General at Troubleshooting); mac.md Settings.
- Tests: a failed step selects General with Troubleshooting open, `spec: setup R14`; each section sits in its tab,
  `spec: setup R23`.
- UI check: `settings.png` becomes `settings-general.png`, and each `settings-*.png` shows its tab.

**PR 11. Other calls on Meetings** (audit PR 9, kept, optional). After PR 8.
- Strings: new `meetings.other-calls-mac`. Specs: calendar.md R16 Mac line. Tests and UI check as the audit says.

**PR 12. Wide windows** (new, optional). After PR 2 and PR 7.
- Does: a Summary panel 1000 points or wider puts the follow-ups and Ask about this call in a side column (300 to 360) beside
  the summary; a Transcript panel as wide puts Speaker insights and Highlights beside the lines. Reading lines stop at
  about 80 characters.
- Files: `Pages/SummaryView.swift`, `Pages/NotePage.swift`. Specs: note.md R23 Mac line; mac.md note page.
- Tests: at 1800 points the side column shows and the summary's lines stay under the measure, `spec: note R23`.
- UI check: `note-wide.png` (note-tabs') shows the side column.

**PR 13. Bigger and smaller text** (new, optional). After PR 2.
- Files: `AppCommands.swift`, `AppSettings.swift`, the three panels. Strings: new `view.text-bigger-mac`,
  `view.text-smaller-mac`, `view.text-actual-mac`. Specs: mac.md keyboard; `docs/architecture/configuration.md`.
- Tests: the steps' limits and the save, `spec:` naming `docs/platforms/mac.md`.
- UI check: `note-summary-large.png` at the largest step, nothing cut.

**Audit map:** audit PRs 1, 3, 4, 5, 6, 7 and 9 are kept as PRs 1, 2, 4, 6, 5, 9 and 11; audit PR 2 is PR 3, whose
destination PR 8 supersedes; audit PR 8 is PR 7. New: PRs 8, 10, 12, 13.

**New strings, all `-mac`:** `notes.status.summary-mac` "Writing the summary…", `notes.status.transcript-mac` "Transcript
ready", `summary.ready-mac` "The summary is ready.", `home.open-live-mac` "Open live transcript", `meetings.not-recorded-mac`
"Delia didn't record this meeting.", `meetings.choose-mac` "Choose a meeting to see its summary or a brief.",
`search.show-all-mac` "Show all in Notes", `settings.transcripts-mac` "Transcripts", `meetings.other-calls-mac` "Other
calls", and PR 13's three. Add mac: `notes.row.people-two`, `notes.row.people-more`, `settings.sharing`. No longer shown on
the Mac: `notes.status.writing`, `notes.status.ready` on rows, `island.open` on Meetings, `note.transcript.show`.

## 7. Risks, and what only the owner can judge

**Risks.**
- PR 7 and PR 8 change the navigation every UI-check note step uses, and the `Selection` model (a call shown from Notes or
  from Meetings). Land each alone, after the PRs before it, and keep the opening rule pure and tested.
- `HSplitView` inside the split view's detail: the window's toolbar takes both panes' items; check that its overflow keeps
  Export and More reachable at the smallest size, and that the list's width survives a relaunch (or is simply 300 again).
- `CallDetails` must stay lazy (rows on screen, change-driven); a read of every summary at launch would be the background
  work the idle-CPU anti-goal forbids.
- The fold point (620) and the column widths are reasoned, not measured: window-size's measured minimum may move them.
- `.searchable` tokens on macOS 26: check that a token reads well to VoiceOver and clears with Clear.
- Settings in tabs changes setup R23's scroll to Troubleshooting; F4's Summaries section must land first.
- Found while reading, outside this design: `settings.webhook.keychain` names three outside services in the Mac's UI, which
  the standing rule forbids; a one-string fix of its own.

**Only the owner can judge, by eye:**
1. Whether line 3 of a row (the summary's first sentence) reads as the call's point, or the first sentence of most summaries
   is a heading-like line that needs a better pick.
2. The list's width and the fold point at the owner's usual window sizes.
3. Recorded against not recorded on Meetings: is the tertiary grey too faint in light and dark?
4. Home while recording: Open live transcript, or should Record in the window open the call itself (fewer screens, one
   surprise)? This design keeps Home.
5. "Notes" or "Calls" for the list: "Notes" stays here (Windows' word, 55 Mac strings say note), since the fixes above remove
   the collisions; "Calls" would be a wording PR of its own across those strings.
6. Settings' seven tabs and their names, and whether Transcripts deserves its own tab.
7. PRs 12 and 13: whether the wide side column and the text-size steps are worth their code.
8. Every new picture in light, dark and Increase Contrast.
