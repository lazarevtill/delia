# Mac

The Mac app's identity, data folder, menu-bar icon, main window, notch island, meeting detection, setup steps, note-store, audio capture and transcription modules and signing, how to build, run and check it, and the measured speech reference accuracy, meeting WER, bench observations the battery energy baseline with its validation limits, capture acceptance with store-scale and quiet-CPU evidence, the selected sherpa-onnx diarizer and its acceptance state, the measured rejection of FluidAudio's diarizer, the live transcript's latency, WER, CPU and energy estimates on meeting files, the system transcription bench's measurements, the memory a long run holds and the system-stage decision with its evidence check. Code: `apps/mac/project.yml`, `apps/mac/App`, `apps/mac/App/SingleInstance.swift`, `apps/mac/App/StartupChecks.swift`, `apps/mac/Tests/StartupTests.swift`, `apps/mac/scripts/instance-check.py`, `apps/mac/Packages/DeliaCore`, `apps/mac/Packages/DeliaKit`, `apps/mac/scripts/check-all.sh`, `apps/mac/scripts/build-sherpa-diarizer.py`, `apps/mac/scripts/speech-energy.sh`, `apps/mac/scripts/ui-check.sh`, `tools/delialib/transcription_evidence.py`.

## Identity

- The bundle identifier is `cloud.lazarev.delia` and the product name `Delia`, from `shared/config/app.json`. `apps/mac/project.yml` repeats the identifier as `PRODUCT_BUNDLE_IDENTIFIER`, and `python3 tools/delia.py check` compares them.
- The app is `Delia.app`, built for Apple Silicon only (`ARCHS = arm64`) and for macOS 26.0 or later. The `os-version` setup step checks the running macOS against `minVersions.macos` in `shared/config/setup.json`.
- The app icon is `shared/brand/icons/macos/Delia.icns`, bundled by `project.yml` straight from `shared/` and named by `CFBundleIconFile`.
- Delia is not sandboxed, so its data folder is in the user's own Application Support folder.

## Data folder

- The data folder is `~/Library/Application Support/cloud.lazarev.delia/`, created after acquiring the instance lease, with the identifier from the bundled `app.json`.
- Ordinary startup failures show one plain alert, “Delia couldn't start; open it again to try once more.” (`error.start-failed`), never the error's description, then Delia exits with code 1. A note launch recovery cannot load, save or bound is reported with the recovery notice instead, and the other notes are recovered. Test-launch failures, invalid test-data paths, Release test-data arguments and unacknowledged secondary launches log a public error code and exit 1 without an alert. A requested run-check file receives `error <code>`.
- Debug test launches may use `-DeliaCheckData <folder>` only for an absolute path strictly inside `_prive/` of the checkout that built the executable. Before opening or creating application data, Delia rejects a symlinked `_prive` anchor and symlinks in the original path, including every ancestor between the anchor and the requested folder, resolves the path and checks component-wise containment. Someone with write access to the developer's checkout could still replace a folder between validation and opening during startup; this limit is accepted for the Debug-only option. Release rejects the argument before acquiring a lease or opening application data; it never falls back to Application Support.
- The app writes `setup-state.json` and instantiates NoteStore after the instance lease for `notes/<id>/note.json` and per-source WAV paths. Launch recovery reconciles interrupted recordings, queues each processing note for transcription, and sweeps only ready-note audio ([Storage](../architecture/storage.md)). The model steps install their sets in `models/<set>/`.
- Errors go to the unified log as error codes only, with the bundle identifier as the subsystem: `/usr/bin/log show --last 1h --predicate 'subsystem == "cloud.lazarev.delia"'`. Delia writes no log file of its own.

## Single instance

Before opening the data folder, Delia takes a process-lifetime flock on its own file in the per-user temporary directory. The inode is never unlinked while another launcher may have it open. A losing process posts a distributed show request to the primary, activates its NSRunningApplication and waits for the primary to acknowledge showing its window, up to recording.mac.instanceWaitMs. Only an acknowledgement permits exit 0. A timeout logs the public code `instance-timeout` and exits 1. Neither result reads, cleans or creates application data. The primary recreates a closed window and restores a minimized one. No polling remains in the running primary.

The isolated check is `python3 apps/mac/scripts/instance-check.py`, after Debug and Release builds, with no other Delia running. It launches real processes, proves the secondary did not create its requested data folder, and checks the primary's own window report. It also suspends its own primary to verify timeout failure, checks Release refusal with and without an argument value, and rejects a Debug symlink escape. Artifacts are under `_prive/capture/instance/`. The primary retains its lease during refusal checks so a regression cannot open the owner's data. It never changes the owner's setup file.

`apps/mac/Tests/StartupTests.swift` exercises the same startup helpers without launching the app: symlink and containment rejection, Release refusal, a lease holder that never acknowledges, and configuration, sleep and cancellation errors. `check-all.sh` builds and runs this test bundle in Debug and Release with a nonzero-test guard, then builds the Release app.

## The menu-bar icon

- At rest Delia is only its menu-bar icon and its resting island at the notch ([The notch island](#the-notch-island)): `LSUIElement` keeps it out of the Dock and the app switcher.
- The icon is the brand's solid tray art at rest and its recording art from Record to Stop, paused or not: `shared/brand/tray/delia-tray-solid-18.png` and `delia-tray-recording-18.png`, each with its `@2x.png`, bundled straight from `shared/`. Xcode joins each pair into one image with both resolutions, which `NSImage(named:)` loads at 18 points as a template, so macOS tints it for the menu bar. VoiceOver names it “Delia”, or “Delia is recording” while it shows the recording art.
- Its menu holds the shared capture controls (below), then the Microphone submenu ([Recording and transcription](../specs/recording.md) R41), Open Delia, Open last note, Settings and Quit Delia. Open last note opens the window on the newest note that is not a draft, which while recording is the note being recorded, and is disabled when there is none ([Recording and transcription](../specs/recording.md) R37). Settings brings the Settings window to the front, also with no window open: Delia first becomes a regular app, as it does for its window (`showSettings` in `apps/mac/App/DeliaApp.swift`), and goes back to the menu bar when Settings closes ([Guided setup](../specs/setup.md) R23). Quit waits for an active recording to stop and for the settings changes still being saved and applied (the microphone, the call's sound, launch at login, the shortcut), then saves My notes ([The note page](#the-note-page)).

## Keyboard

- The app's commands (`apps/mac/App/AppCommands.swift`), in the menu bar while the window is open: ⌘N New note (File), ⌘R Record or Stop (File), ⌘E Export as Text… (File, for the shown note when it can be exported), ⌘⌫ Move to Trash (File, for the shown note unless it records, is being written or its Stop did not finish; while text has the cursor the item is off and has no ⌘⌫, so the key deletes to the start of the line), ⌥⌘T Show Transcript (View), the system's own Settings… ⌘, which opens the Settings window, and About Delia, which shows the horizontal wordmark for the current appearance, `shared/brand/wordmarks/delia-horizontal-dark.png` or `delia-horizontal-light.png`, bundled straight from `shared/`.
- One global shortcut is Record or Stop, as the capture controls' button is, from any app, with the window open or closed: ⌃⌥⌘R by default (`recordStop.mac` in `shared/config/shortcuts.json`; not ⇧⌘R, which is Safari's Reader), or the one saved in Settings (`recordShortcut` in `settings.json`, [Configuration](../architecture/configuration.md)). Delia registers it at launch with `RegisterEventHotKey`, which needs no permission, as an exclusive hot key, so a combination another app holds is refused rather than shared.
- Settings shows it in a field: a click, then the new keys, change it. The keys need ⌘, ⌥ or ⌃, so ordinary typing is never taken; any other key beeps, Escape leaves the field unchanged and Tab moves on. A menu's shortcut, such as ⌘Q, is recorded too, not run, as the focused field takes it before the menu does. While the field has the focus, the registered shortcut does nothing, so pressing it records it; leaving the field, the window or the app ends that. The new shortcut is registered first, so no other app takes it, but does nothing while it is saved; only once it is saved does it work and the old one is released; one another app holds says “Another app already uses ⌃⌥⇧⌘E, so choose another shortcut.” and one that cannot be saved says “Delia couldn't save the shortcut; try again.” Either way the old shortcut and setting stay.
- A shortcut that could not be registered at launch is tried again each time Settings shows; while it stays refused, Settings says so in the same words, and the buttons and the menu still work.

## The main window

- There is one delegate-owned `NSWindow`, recreated on demand after it closes, 1100 by 700 points, wide enough for the transcript inspector beside a note (`makeMainWindow` in `apps/mac/App/MainWindow.swift`). Its content is full size under a clear title bar, so every page starts right under the toolbar, and its title is “Delia”, or the note's title on a note. At launch it opens until Get started was clicked, and while setup is not complete; otherwise only the menu-bar icon shows, and Open Delia opens the window. A window open at quit is not restored at the next launch.
- While the window or Settings is open, Delia is a regular app with a Dock icon and a menu bar. Closing the window releases its views; once neither is open, Delia hides, which makes the app in line before it active, and leaves the Dock. The island stays.
- Until Get started is clicked (`welcomed` in `settings.json`), the window is the welcome screen alone, centred, with no sidebar (`apps/mac/App/Pages/WelcomePage.swift`): the mascot at rest, “Delia writes down your calls, right on your Mac.”, “Nothing leaves this computer.” and one Get started button. Get started shows “First, Delia asks for your microphone, so it can hear you.” while macOS asks for the microphone, then “Next, Delia asks for the call's sound, so it can hear the others.” while it asks for the call's sound ([Setup on the Mac](#setup-on-the-mac)), then Home. A second click while it asks starts nothing. Setup's automatic steps and the downloads run from the first launch on, unseen.
- After that, the window is a `NavigationSplitView` with the system's own sidebar toggle in one place. The sidebar holds Home and Notes, and at its bottom, below a divider, Settings with a gear, which opens the Settings window ([Guided setup](../specs/setup.md) R23); a note shows Notes as selected. Every page works during setup.
  - Home (`apps/mac/App/Pages/HomePage.swift`) is the app, at most 520 points wide and centred: at most one problem card at the top, the mascot, one large Record button in the brand's `accent` token with the Record/Stop shortcut small under it, the microphone line, “Microphone: MacBook microphone” with a chevron, which opens the microphone picker ([Recording and transcription](../specs/recording.md) R41), one quiet getting-ready line, and Recent notes: the five newest notes as plain rows of title, local start time and status, with All notes, which opens Notes. While recording, Record is Stop in the `recording` token, with Pause or Resume beside it, the elapsed time, and each source's lines together, its level meter with its plain name, then its warnings, each naming that source (`sourceWarnings`; none for the computer's sound while it is turned off), and the mascot listens: her wave follows the louder source, its levels read every `levelIntervalMs` only while recording and the window is on screen. After Stop, the note stays first in Recent notes as “Writing your notes…”, and “Recording saved; the transcript comes next.” shows under the button until it is ready or failed.
  - The card says one sentence with at most one button: the microphone turned off, “Delia needs your microphone to hear you.”, or the call's sound, “Delia needs the call's sound to hear the others.”, with Open System Settings; the Mac's sound system not responding, from the permission check or from Record, “Your Mac's sound system isn't responding; restarting your Mac usually fixes this.”, with no button; a failed setup step, with Try again ([Guided setup](../specs/setup.md) R13, R20). The getting-ready line is “Getting ready to write notes; you can already record.” with a thin bar while an automatic setup step runs, then “Ready” once, which fades ([Guided setup](../specs/setup.md) R13). Neither ever shows a step list or a count.
  - Notes (`apps/mac/App/Pages/NotesPage.swift`) lists every note, one section per local day, the `YYYY-MM-DD` prefix of each note's `startLocal`, newest first; each row shows the title, the local start time and the status, with “Not recorded yet” for a draft, “Writing your notes…” while it is transcribed, and “Waiting to be finished” for a note saved recording that is not the recording in progress, as one a failed launch recovery left for the next launch ([Recording and transcription](../specs/recording.md) R22); Home's Recent notes and the note page say the same. A row's right-click menu, and VoiceOver's actions on it, offer Rename, which opens the note with its title being edited, and Move to Trash, which asks first ([Note file](../specs/note.md) R17, R18); Home's Recent notes rows offer the same. When some notes could not be opened, a line below them says how many (“Delia couldn't open 2 notes, so it left their files as they are.”). When the listing itself fails, the page says “Delia couldn't show your notes, but their files are safe.” instead of showing an empty library, with one Retry that lists them again; Home's Recent notes says the same. Its toolbar's New note makes a draft, puts it first in the list, opens it and marks it for the cursor; when the draft cannot be saved, the page says “A new note could not be made.” until a New note succeeds.
  - A note is shown as a document ([The note page](#the-note-page)).
- Settings is the standard Settings window (`Settings` scene, `apps/mac/App/Pages/SettingsPage.swift`), 480 points wide, opened by the sidebar's Settings, ⌘,, the app menu's Settings… and the menu-bar menu's Settings: Recording, the microphone picker and “Also record the call's sound” (R41), then “Detect meetings”, on by default, and “Record meetings automatically”, off by default, shown off and disabled while detection is off, each with its line below it ([Meeting detection](../specs/detection.md) R6); Shortcut, the Record/Stop shortcut ([Keyboard](#keyboard)); General, “Start Delia when you sign in” with its status line ([Setup on the Mac](#setup-on-the-mac)); and Troubleshooting, closed by default, holding the setup steps: each step's state and reason, Retry and Skip on a failed step, and Run again on a done or skipped one. Troubleshooting opens by itself when a step fails, with “Something didn't work; the step below says what to do.”
- The sidebar and toolbar use the system's materials, which follow Reduce Transparency and Increase Contrast; the content area uses the brand's `bg` token of the current appearance up to the window's top, and the controls take the `accent` token ([Brand colours](../brand/colours.md)), with the system's fonts and text colours. The Record and Get started buttons draw an edge with Increase Contrast; the card's outline turns to the text colour. The getting-ready line's fade follows Reduce Motion. Texts are in the system UI language ([Strings](../development/strings.md)).

`NotesLibrary` (`apps/mac/App/NotesLibrary.swift`) holds the list as headers only: it lists the store once at launch, after launch recovery, and then changes one row at a time from the notes the recording controller and the transcription publish, so a level tick, a live line or a saved note never lists the folder again. The changes published while the listing runs are applied again, in order, over its result, so a newer status, a new note or a removal is not undone by a listing that read the folder before it. A row whose start changed is sorted again; a new note goes first; a removed note loses its row; the grouping by day is computed once per change. The full note is read only when it is selected. Every navigation invalidates a read still running, so a late read never replaces the page; a change to the selected note published while its read still runs is shown at once and drops that read, so a My notes save made meanwhile is never undone by the older text the read took, and a read that fails, for a missing, unreadable or quarantined note, shows “This note is no longer there.” instead of waiting. A note removed while it is shown or still being read shows the same, and its read is invalidated, so it never brings the note back. The note the page shows is handed to the transcription's selected transcript, which restores the note's waiting state and its current run's progress.

The capture controls are one view, `CaptureControls`, in the menu and in the note: Record or Stop, with the microphone line beside it in the window (the menu has its submenu instead); while the chosen microphone is missing, the line naming the one standing in, and in the window the headphones tip (R41); while recording, Pause or Resume (Pause while running or resuming, Resume while paused, so a Pause wins over a Resume still reopening), the elapsed time as “Recording · 1:01” or “Paused · 1:01”, and the newest live line by start time; then each source's lines together, so none sits under the other source's row: its status and a level meter labelled with it while recording (none for the computer's sound while it is turned off), then its warnings in plain words of the Mac's own, each naming that source, the microphone or the computer's sound, never the other, the permission check's “Delia couldn't open the microphone, so it wasn't recorded.” among them unless the recording says it already (`capture.warning.*`, `sourceWarnings`; a microphone that sends only silence points to System Settings → Sound; when the Mac's sound system refuses to run a source, `kAudioHardwareNotRunningError` or 'stop', one sentence for both sources says “Your Mac's sound system isn't responding; restarting your Mac usually fixes this.” (`capture.sound-system`), once, and its status goes only to the log as `source-open-failed`), “Recording saved; the transcript comes next.” after a successful Stop, until the recorded note is ready or failed, and the permission Settings cards. Record goes into the last note the user opened while it is a draft, whichever page shows now, and otherwise into a new note. The elapsed time ticks once a second only while its surface is on screen: the menu while it is open, a page while the window is visible and not miniaturized. `RecordingFeed` keeps what the menu and the island show of the recording, keyed by its note id, from the same publications; it ends with the recording. Record saves the note before opening WAVs or devices. Stop captures its continuous-clock tick synchronously, including during opening, and persists the exact sample boundary before teardown; a save error still closes devices. A note saved processing is transcribed once its engine is ready, whether or not it was ready at Stop; Record never waits for a model ([Transcription module](#transcription-module)). The island shows the recording too ([The notch island](#the-notch-island)).

### The note page

`apps/mac/App/Pages/NotePage.swift` shows the selected note as a document, at most 720 points wide:

- its title, edited in place: a click, then Return or clicking away saves and Esc puts it back ([Note file](../specs/note.md) R18), and its local start and status;
- capture: for a draft or the note being recorded, the capture controls; for another note, its sources' warnings; while the recording note's live transcript stopped on a failure, “The live transcript stopped, but the recording is safe.”, until a newer live publication is saved (a higher `liveSequence`), even one that repeats the same words;
- transcription, shown apart from capture: “The transcript will appear once Delia finishes setting up.” while its engine is not ready, or, when a setup step it waits for failed, “Delia couldn't finish getting ready, so the transcript is waiting; click Retry.” with Retry; the progress, naming the source being transcribed among the ones the note recorded, so a recording of the computer's sound alone never says the microphone; for a failed run, “Delia couldn't finish this transcript, but the recording is safe; click Retry.” with Retry, or, for a recording that could not be read or finished whole, “Delia couldn't read all of this call's recording; click Retry to transcribe what was saved.” with Retry, or “The recording of this call is gone.”; Transcribe Again, detecting the language or in Russian, while a ready note keeps its audio; and the language while the note records or failed. A failed Retry, Transcribe Again or language change says “Delia couldn't do that just now; try again in a moment.”, or, when the note's state no longer allows it (`invalidState` or `stale`), as for a Transcribe Again of a note already queued or being transcribed again, “This note changed in the meantime; try again.” (`note.changed`); the log keeps the code.
- My notes, a plain text editor on the brand's `surface` token, outlined with Increase Contrast, with a placeholder; `NoteSaver` saves it `uiAutosaveMs` after the last change, publishes each save to the notes list, and says below the editor when a save failed ([Note file](../specs/note.md) R12);
- the transcript, in a resizable right-hand `.inspector` 260 to 340 points wide, or below My notes when the page is under 700 points wide; each line has its time, its speaker in the note's colour index over the brand's `accent`, `success`, `recording`, `muted` and `text` tokens (all `text` with Increase Contrast), and its text, read by VoiceOver as one element that says the time, the speaker and the words; `TranscriptViewport` keeps the reader's place, and `TranscriptView` scrolls the AppKit scroll view SwiftUI hosts it in directly, as a SwiftUI scroll position asked for while the rows move can be dropped ([Recording and transcription](../specs/recording.md) R34). The words are always selectable and copyable. In a ready note that was recorded, a click on a speaker's name opens Rename speaker, a small popover with one field, and Edit text in a line's right-click menu, or the pencil shown at the line's end while the pointer is on it, edits its words in place; VoiceOver's actions on a line offer both. Each line is its own row view, so an edit or the pointer evaluates that row alone, and the reader stays on the same line, by its id, at the same offset ([Note file](../specs/note.md) R19, R20).

Every message on the page is one plain sentence with at most one button, and every control has a plain VoiceOver label; no code or technical word is shown. The toolbar has Show Transcript, Export as Text…, which saves the note as Markdown and is enabled for a ready note that was recorded, and More (`ellipsis.circle`) with Move to Trash, disabled with its reason while the note records or is being written ([Note file](../specs/note.md) R17). Move to Trash asks once, in a sheet on the window, whichever list, page or menu started it. Transcribe Again saves a correction still open, waits for the transcript changes already asked for, then asks first while the saved note holds them; it is off while one request for the note is deciding (R20). Export saves My notes first and stops if that fails, then asks where to save with a sheet and says where it saved or why it could not ([Note file](../specs/note.md) R9, R11). The page saves My notes not saved yet when another note or page is shown and when it goes away; the window's close saves them too, and Quit, after a recording has stopped, saves them and asks Retry or Quit Anyway while a save still fails. Quit first ends a title, a line's words or a speaker's name still being typed, as Return would, and waits for those saves too. Nothing on the page animates, so Reduce Motion changes nothing; the inspector uses the system's materials.

The recording note's transcript on screen is live demand: `LiveVisibility` sends the transcription the OR of that transcript shown while the window is visible and not miniaturized, and the island's hover card ([Recording and transcription](../specs/recording.md) R34).

## The notch island

`apps/mac/App/Island/` shows the recording at the top of a screen, around the notch, then that its notes are ready, and between recordings rests at the notch with Record one hover away ([Recording and transcription](../specs/recording.md) R42).

- **The panel:** `IslandPanel` is a borderless, non-activating `NSPanel` that never becomes key or main, at the `.statusBar` level, kept when Delia is not active and when it hides as its window closes (`canHide` off), on every Space and beside full-screen apps (`canJoinAllSpaces`, `canJoinAllApplications`, `fullScreenAuxiliary`, `stationary`, `ignoresCycle`), with no shadow. It is not opaque and leaves `ignoresMouseEvents` unset, so the window server sends a click on a clear pixel to the window below: only what the island draws takes the pointer. As it is never key, a first click acts instead of activating it; only clicks act, and nothing starts without one ([Recording and transcription](../specs/recording.md) R26).
- **Which screen:** each time a recording or notes-ready appears, the screen under the pointer, else the built-in display, else the first screen, which has the menu bar; a new recording chooses again. It keeps that display, by its id, and is placed again when the screens change; when that display is gone it chooses again. At rest it is on the built-in display while it is there, else the first screen, whatever the pointer, and only when that screen has a notch; it is placed again, or comes and goes, when the screens change.
- **The shape:** on a screen with a notch, what the two auxiliary top areas leave between them, the island extends the notch by 76 points on each side, at its height. On a screen without one it is a pill of the same width and 24 points high at the top centre, whatever the menu bar's height. Its bottom corners are rounded, and the hover card grows it 132 points downward and to at least `hoverCardMinWidthPoints` (280) wide, about the same centre, so a pill has room for its buttons; beside a top row narrower than the card, the row is clear.
- **At rest:** once Get started was clicked, the panel stays between recordings as the notch itself, drawn black inside the hardware's outline (2 points in from each side, bottom corners rounded by 14), so there is nothing to see; only its tracking area waits for the pointer. A screen without a notch has no resting island, as an unseen zone there would take the menu bar's clicks. Hovering the notch opens the resting card: nothing is drawn in the menu-bar row beside the notch, so the menu bar shows and takes its clicks there; below the menu bar, the mascot at rest, 40 points, beside one large Record in the brand's `accent` token (dark mode's, as the island is always dark), the microphone line as on Home (“Microphone: MacBook microphone”, without its picker) and Open Delia, which shows the window. Record is Home's own call, `RecordingController.record(into:)` with the same draft, so it never waits; hover alone starts nothing. A start that fails, back to idle with its notice (no source, the sound system, a save), shows the window once on Home (`recordFromIsland`), whatever page it last showed, where Home shows that notice. The card has no Settings. At rest no level is read and no hide, timer or animation is pending; the mascot is not drawn and does not blink until the card opens, and the microphone list is read only when the card shows: `MicrophoneList.refresh` runs one read at a time, shared by every view that asks meanwhile, and when the card closes before it ends the read is cancelled, stops between devices and shows nothing, so coming and going leaves no read behind. When a recording ends, and when notes-ready's time is up, the island goes back to rest instead of going away. Before Get started, and at a check launch, there is no resting island ([The UI check](#the-ui-check) turns it on itself); without rest, hiding the island removes its panel, view tree, observers and tasks.
- **Recording:** from the recording's first publication until it ends, paused or not, the mascot with her light (grey while paused) shows left of the notch and the elapsed time right of it, each in a slot of its own, kept even when empty, so she never slides behind the notch. The listening wave at her bottom edge follows the louder source's level.
- **The hover card:** while the pointer is over the island of a recording, a card below it shows the newest live line, or “The live transcript stopped, but the recording is safe.” while live work is stopped by a failure. It shows each source's state (“Recording”, “Not connected” or “Paused”), its level and its warnings, then Stop, Pause or Resume (Pause while running or resuming, Resume while paused) and Open note, which opens the recording's note in the window. While open, the card is live demand ([Recording and transcription](../specs/recording.md) R34). The newest line comes from `RecordingFeed`, which the transcription's live saves of the recording note feed; the island never lists notes or reads the selected transcript.
- **Notes ready:** a publication that moves a note from processing to ready shows it, unless a recording shows. The status before is the note's last published one, or processing for a note launch recovery queued, known before its run is scheduled, so its ready shows even while the first listing is still out. She turns, the check lands and “Notes ready” shows beside her. Clicking it opens the note and returns the island to rest; otherwise it returns to rest `readyHideMs` after it appeared.
- **Precedence:** recording, then notes-ready, then rest. A recording cancels a pending notes-ready hide, and notes-ready never replaces a recording. Each hide is a task the island owns, cancelled when something else shows, and it acts only on the note it was made for.
- **Levels:** `RecordingController.readLevels()` is read every `levelIntervalMs` only while the panel is visible, by its occlusion state, and the recording is not paused. A failed read clears every source's state and level, and the card says “Delia can't show the sound levels right now.” until a read works again; the log gets `island-levels-failed` once per run of failures, and a cancelled read changes nothing. While paused, the meters show no level. The elapsed time ticks once a second, only while the panel is visible. Covered or off screen, the island reads and schedules nothing.
- **Look:** always dark, on black like the notch. The card is the system's ultra-thin material; with Reduce Transparency or Increase Contrast it is opaque black. With Reduce Motion the card opens without animation and the mascot does not move ([Mascot motion](../brand/motion.md)).
- **Accessibility:** the mascot is one image, “Delia is recording”, “Delia is paused” or “Delia has your notes ready”, and “Delia” on the resting card. The time shows only the clock but reads as “Recording · 1:05”. “Notes ready”, Stop, Pause or Resume, Open note, Record and Open Delia are buttons with those names, and each level meter is labelled with its source. The resting card shows only on hover, so VoiceOver reaches Record through Home, the menu-bar menu and the shortcut.

## Meeting detection

`apps/mac/App/MeetingDetection.swift` follows [Meeting detection](../specs/detection.md) on the Mac, on the main actor, while “Detect meetings” (`detectMeetings` in `settings.json`) is on and the launch is not a check launch:

- **The watch:** `MicrophoneWatch` (`apps/mac/Packages/DeliaKit/Sources/DeliaAudio/MicrophoneWatch.swift`) listens to the audio server's process list (`kAudioHardwarePropertyProcessObjectList`) and, on each process with a bundle id other than Delia's own, to `kAudioProcessPropertyIsRunningInput`, on its own serial queue. At its start and at each change, it tells the sorted bundle ids of the processes running input; the runner matches them to `apps[].mac` in `shared/config/detection.json` (R1). That list names an app and only the helpers that belong to it alone; a helper the system or several apps share, as `com.apple.avconferenced` (FaceTime and calls relayed from an iPhone), `com.apple.WebKit.GPU` (Safari and every app that embeds WebKit) or Gecko's `org.mozilla.plugincontainer`, names no app, so an app that uses the microphone only through one is not detected. The listeners are the HAL's C function with the listener's address, so the same pair always removes them; a listener whose removal the server does not confirm is kept alive for good and logged as `meeting-detection-unlisten-failed` with the status, so a late call never reaches freed memory. A process that vanished (`kAudioHardwareBadObjectError`) holds nothing; any other failure to read the list or a process's input, or to listen to one, ends the watch as a refused one, never as the microphone let go. It also listens to `kAudioHardwarePropertyServiceRestarted`: after the audio server restarts, it removes every listener, the restart's own too, whether the restart kept it or not, and listens to the restart, the list and its processes again from nothing, so none is lost or doubled; a removal there that the server does not confirm, its listener maybe still registered, ends the watch as a refused one instead of listening twice. It opens no device and reads no audio.
- **The runner:** the watch, a change of the recording (its state, its id, which is the controller's generation, one per Record, and Pause) and the detector's next moment wake it, and nothing else. It steps `MeetingDetector` (`apps/mac/Packages/DeliaCore/Sources/DeliaCore/Detection.swift`) on the continuous clock, which runs on while the Mac sleeps, and keeps one timer, only while an episode waits for its offer or its end (R7); a timer cancelled or replaced does nothing, even if its sleep ends anyway.
- **The offer:** `offer`, the app's name or nil, with `record()` and `dismiss()`, is what the island's prompt shows; the prompt itself is still to come, so an offer shows nowhere yet. A recording that starts takes the offer away.
- **Recording:** the prompt's Record and the automatic start, with “Record meetings automatically” (`recordMeetings`) on, are the island's Record (`recordFromIsland`) in a new note titled “Zoom · 11-16 14:05” (`notes.title.app`); a start that fails shows the window on Home, which says why. The recording then belongs to the app, and the end of the app's episode stops it as Stop does, only while it is still that recording and not paused (R5).
- **Off:** each saved switch takes effect on the main actor before its save returns (`AppSettings.saved`), so a watch's report or a timer queued before it does nothing after it. Turning detection off stops the watch and the timer at once, drops the offer and a recording's belonging, and leaves the recording to the user; with “Record meetings automatically” saved off, the next offer is a prompt. A watch the audio server refuses is logged as `meeting-detection-watch-failed` with the status and rests until detection is turned on again or the next launch.

## Note store module

`apps/mac/Packages/DeliaKit/Sources/DeliaStore/NoteCodec.swift` validates a strict, independent Mac header/body envelope with required plain-text `myNotes` and omitted nil fields. A listed header line is parsed once: the strict reader, which refuses duplicate keys and non-integer numbers, builds its tree, and `TreeDecoder` decodes the header from that tree as JSONDecoder would, noting every key it read, so an unknown or null key is refused as the full reader's key check refuses it. A string without an escape is taken as its own UTF-8. `apps/mac/Packages/DeliaKit/Sources/DeliaStore/NoteStore.swift` serializes note mutations. `create` persists a recording before returning, `update` applies a change to the latest saved note, `beginCapture` sets its generation, `participate` durably enrolls a prepared source, and `captureStatus` rejects stale generations and sequences. `draftUnstarted` makes a recording with no enrolled source that Record made a draft, never removing it. `rename`, `renameSpeaker` and `editLine` change one field of the latest saved note, the last two only in a ready note, and `trash` moves a note that neither records nor is written to the Trash ([Note file](../specs/note.md) R17 to R20). A note is written in envelope version 2, or 3 when it holds the user's changes to its transcript. Its run operations (`beginRun`, `finishRun`, `failRun`, `recordProgress`, `setLanguage`, `replaceLive` and `sweepAvailability`) check the run generation, language revision or sequence before they save; DeliaNotes' `NoteRunner` calls them, and no app code does yet.

`list` returns headers and audio availability without decoding the body. `load` validates the full note and quarantines malformed current-version files only after reading them successfully; newer versions and I/O failures preserve the original. `recover(length:reconcile:)` preserves the enrolled sources, persists an exact stop target, reconciles all expected WAVs through caller-supplied functions, saves processing and returns resume candidates. A failed save, or checked time arithmetic that overflows before the boundary is saved or audio changes, is reported for its note with `save-failed` or `note-invalid`, and recovery goes on with the others. It starts no decoder. `audioKept` requires every enrolled source's regular, nonsymlink WAV of at least 44 bytes. `sweep` counts partial ready-note WAV leftovers and validates each selected note completely before deleting audio. It returns changed ids and per-note failure codes; failed validation preserves audio, and failed deletions are reported without stopping the sweep. [Storage](../architecture/storage.md#mac-notes) defines the result fields and codes.

AppRuntime initializes the store after the instance lease because initialization cleans per-note stale temp files. RecordingController uses it for launch recovery, save-before-open Record, Record into a draft and its revert when no source delivers sound or the capture fails before any source enrolls, a new note made a draft in the same cases, status persistence and Stop, and publishes each durable change of the recording's note (`noteChanged`) to the notes list and the recording feed. Only these publications start the feed, which the island and the capture controls follow; the transcription's and My notes' publications only update or end it, so a note saved recording that the controller is not recording, read again when it is opened, never shows as a recording or replaces the one in progress. Status updates are checked for matching recording id, generation and sequence before persistence and again after suspension. A status that changes none of the sources' saved infos (devices, received, peak and warnings) is not saved again: only its levels and the lookup notice are taken, so the monitor's tick does not rewrite `note.json` every `monitorIntervalMs`. Package tests in `apps/mac/Packages/DeliaKit/Tests/DeliaStoreTests/NoteTests.swift` exercise these APIs and the Mac fixtures. [Note file](../specs/note.md#mac-envelope) and [Storage](../architecture/storage.md#mac-notes) describe the contracts.

## Transcription module

`apps/mac/Packages/DeliaKit/Sources/DeliaNotes` turns a recorded note into its transcript, and `apps/mac/App/TranscriptionApp.swift` composes it in the app: one `DecoderPool` for the selected Parakeet set, with the chunk plan of the same `speech.json` settings its engine loads with, DeliaNet's `ModelCatalog` over `models/` in the data folder, the accepted sherpa-onnx diarizer and `TranscriptionCoordinator`. `TranscriptionSettings` composes a run only while `diarizerAccepted` is true, as it is ([Diarizer qualification](#diarizer-qualification)). `ModelWorkQueue` installs and then loads one model set at a time, the recording or waiting note's engine first, for the model steps ([Guided setup](../specs/setup.md) R21, R22). `TranscriptionQueue` runs one note at a time after Stop, launch recovery, Retry or re-transcription, once its engine is ready and, unless speaker separation is skipped, the diarizer too, before any decode, woken by the set's ready event; while a recording runs it runs none, and Record stops the one in progress after its current decode or diarization part ([Recording and transcription](../specs/recording.md) R30). `RecordingController` only tells the coordinator of capture's transitions, so Record and Stop never wait for a model. `NoteRunner` admits a run with the store's `beginRun`, then carries out the pipeline's effects in order on the recorded WAVs, the shared `DecoderPool` of `apps/mac/Packages/DeliaKit/Sources/DeliaSpeech/DecoderPool.swift` and an injected diarizer, inside a `ProcessInfo` activity that allows idle sleep and ends on every exit. It refuses a run whose chunk plan differs from the plan the pool holds for its engine before admission, so the note is unchanged; it loads the engine at the first chunk with sound, once per run, releases it before diarization and on every exit, and checks that the run is still current before and after every suspension, so a cancelled or stale run never saves over a newer one ([Recording and transcription](../specs/recording.md) R1 to R12, R33, R35). `runLive` decodes the live windows of `apps/mac/Packages/DeliaCore/Sources/DeliaCore/LiveRules.swift` on the same decoder while its inputs are current (R34). The coordinator runs it only while `setLiveViewVisible(true)` holds during an unpaused recording whose engine is ready; the input defaults to false and the app's `LiveVisibility` sets it ([The note page](#the-note-page)), so a hidden recording reads, loads and decodes nothing for live lines. Showing a live view decodes each source's newest unconsumed tail of at most 6 s at once, then the pause-cut windows; hiding it, Pause, sleep and Stop cancel the worker and drop late results, and a failed live save, buffer read or decode stops it with the logged code `live-save-failed`, `live-read-failed` or `live-decode-failed` (`live-failed` for any other error), which `TranscriptionApp.liveWarning` keeps and the recording feed shows on the note page and the island, while capture goes on. `ProgressModel` and `TranscriptModel` are the observable progress and selected transcript, and `TranscriptionCoordinator.observe` feeds the transcript each saved note with the stamp its work took before it started; the transcript model keeps the reader's place by time when the final transcript replaces the live lines and drops an update older than the last one it applied. `TranscriptionApp` keeps, for each note, whether it waits for its engine, and `ProgressModel` its latest run started in this session and that run's latest progress, so selecting the note restores them (a processing note with no run started in this session expects the run its saved header names), and publishes each note the transcription saves (`noteSaved`) and each change to whether a note keeps its audio (`availabilityChanged`) to the notes list. `TranscriptionSettings` decodes and checks `shared/config/transcription-mac.json` with `speech.json` and `models-mac.json` ([Shared configuration](../architecture/configuration.md#mac-transcription-defaults)). `apps/mac/Packages/DeliaKit/Tests/DeliaNotesTests` runs them with fake engines and no models.

## Audio capture module

The audio path uses preallocated per-generation C11-atomic SPSC rings in DeliaAudioRT. The target provides the plain C IOProc and property callbacks registered by HALDevice. Swift runs only on the control/writer side, and DeliaAudioControl creates/destroys the preallocated storage. check-audio-rt.py checks every dedicated real-time C object with nm -u -j in Debug and Release against an explicit copy/clock allowlist and proves rejection of malloc, external tail calls and Swift-export calls. Release/acquire publication transfers samples and their host/arrival timestamps to one writer. The writer explicitly averages channels, converts through a persistent AVAudioConverter, fills gaps, drops overlap and owns a 16 kHz mono PCM16 writer. The WAV header is flushed at creation, so an empty crash recording is readable; successful finalization flushes the header and exact requested length; a failed finalization is explicitly incomplete. The live tail holds at most recording.live.keepSeconds and never limits the saved WAV. Converter drain output is capped to the accepted input duration; it is not allowed to extend the note.

`PacketRing` takes slot/frame capacities and validated source buffer mappings. If C storage creation fails, its initializer throws `ENOMEM`; HALDevice checks cleanup of partially opened resources and retains any failed cleanup with the source lease. CaptureSession reports the source as unavailable and retries cleanup before opening again, without stopping the other source. It rejects a full ring or an oversized packet with an overflow flag, and rejects mismatched buffer counts, channel counts or byte sizes with a format flag. No callback allocates or calls Swift. The fixed buffers are owned by their source generation and passed through raw C pointers; there is no dynamically supplied callback function pointer in the real-time target.

`TimelineFile` consumes the configured 20 ms alignment tolerance and 30 s live capacity. Its `append` drops pre-origin/overlapping samples and fills timeline gaps; `advanceSilence` moves the saved and live timelines together; `end` pads or trims the physical WAV and rebuilds a shortened live tail from disk. `WavWriter` uses exclusive creation, limits PCM16 length to RIFF's size field and restores the previous whole-sample boundary after a failed write. A failed rollback blocks later appends until it succeeds. `recordedSampleCount` validates the writer format and counts physical samples, and `reconcileRecordedWav` trims/pads and flushes recovered WAVs. Writing and recovery share a full-flush helper: only `ENOTSUP`, `EINVAL` and `ENOTTY` from `F_FULLFSYNC` permit plain fsync; other full-flush errors and any fallback failure propagate to the caller.

The ring's slot/frame/channel settings are 256/4096/8 in shared configuration, and the writer polling setting is 10 ms. HALDevice sizes the ring from these settings, and CaptureWriter uses the polling interval only while recording. Package regressions are in `apps/mac/Packages/DeliaKit/Tests/DeliaAudioTests/CaptureTests.swift`. RecordingController connects the app to CaptureSession and the exact Stop boundary.

CaptureSession starts one writer per recording and independently opens microphone and system sources. HALDevice registers the C IOProc with AudioDeviceCreateIOProcID. A shared per-source control-side lease covers opening, active use and completed close; its probe leases share the same exclusion, including PermissionProbe and CaptureSession in the app. It is reserved synchronously before any open worker is spawned and survives timeouts until late cleanup ends. Core Audio callbacks are plain C, copy into fixed storage and atomically mark overflow; they do not allocate, convert, lock or dispatch. HALDevice checks every stop, IOProc/aggregate/tap destruction and listener removal. Failed operations retain callback storage, registrations and the source lease, even after the last Swift handle is released. Source snapshots and Stop results expose cleanupFailures with operation, object id and OSStatus codes; retries retain failed registrations and do not repeat successful destruction. CaptureSession bounds the caller's open wait, including suspended source enrollment. Enrollment releases the transition gate so its deadline and Stop remain responsive, and revalidates the generation after returning. An outstanding attempt retains its source lease; late results are rejected, and only one retry is scheduled after completion. Recording-scoped default listeners are installed before opens. Default-input and default-output flags are separate; only the affected source is invalidated or rebuilt. Device listeners watch the actual microphone input, or the capture aggregate and tap; bindings and formats are revalidated after IOProc registration. A FIFO transition gate keeps opening, attached and closing generations ordered; writer detach and cleanup require the same handle. Device and format changes close/rebuild the affected source. On invalidation, the writer immediately retires the converter generation, disables its producer and discards ambiguous queued packets and tentative output; a new converter only receives the replacement generation.

Pause removes property listeners, cancels recovery, closes both devices and parks the writer; it then ends both WAVs and live tails at the click's instant, so audio delivered after the click goes, and Stop given a Pause's instant does the same before padding to its own; a cut that fails is kept and thrown, and Resume and Stop retry it first, Resume refusing to reopen and Stop reporting the source incomplete while it fails; Resume installs listeners and opens current devices on the same note and continuous timeline before clearing the explicit pause. Installation errors propagate, and a false result means no source reopened, also when none is permitted; both preserve explicit pause for a later Resume retry. Reopening has its own state, so a later Pause invalidates that Resume and suspends pending opens; late handles are closed without starting capture. RecordingController's `pause()` and `resume()` drive these once each, through one serial command chain that keeps their order, and keep `pauseState` (running, paused, resuming), with Pause winning over a Resume still reopening; the capture controls call them ([Recording and transcription](../specs/recording.md) R36). The willSleep/didWake entry points use the same suspend/reopen path and never undo an explicit pause; the app forwards workspace sleep/wake notifications to the active recording. Pause remains a logical recording, so the userInitiated activity ends at Stop. monitorIntervalMs reports levels/status only while recording; it never polls devices and is cancelled at Pause/Stop. Stop ends the activity and writer and cancels retry/status tasks. Failed HAL cleanup and late opens keep their resources until cleanup succeeds, with cleanupPendingSources identifying the sources; they prevent isComplete from reporting success. CaptureResult.finalization is complete only when both WAVs and live tails reach the first Stop target. A failed padding, truncation, flush or tail rebuild returns incomplete with its sources after cleanup; samples still names the requested boundary. A failed or short tail read keeps the previous live tail intact; only a complete replacement read publishes the rebuilt tail. Stop does not cache an incomplete result, and another Stop retries against the retained first target without reopening devices. LiveSlice advances over confirmed silence while disconnected or paused and reaches the exact Stop boundary only after successful finalization; it is a sample offset plus at most live.keepSeconds samples; the transcription consumer owns its own cursor and chunk decisions.

PermissionProbe retains failed close and partial-open resources and retries their cleanup on the next probe before another open. It returns cleanup operation/status codes and logs only those codes; no idle cleanup timer runs. Activation probes distinguish a CaptureSession lease from unavailable hardware, preserving source health and completed setup steps while recording. The app rechecks pending sources when recording returns to idle and on source-lease release. If a timed-out open outlives Stop and the idle probe is still occupied, its late cleanup triggers another check without a timer. Launch retention failures appear as safe codes in the existing status message and code-only logs while recovered processing ids remain available.

## Capture acceptance

**Hardware acceptance is pending and remains an owner merge gate.** Deterministic checks, failed hardware attempts and provisional CPU observations do not close it.

The ordinary deterministic tests pass, including separate cleanup diagnostics that preserve the original failure, rejection of nonzero or truncated pause intervals on both sources, precreated silent WAVs, incomplete Stop results, wrong WAV format and incompatible scoring normalization. Four opt-in hardware checks live in the nonshipping DeliaCaptureHardwareTests target; an opt-in 10,000-note measurement lives in DeliaStoreTests. [Hardware tests](../development/hardware-tests.md#mac-capture-checks) lists prerequisites, commands and owner artifacts. Skipping these tests is not hardware acceptance.

On the Apple M3 Mac15,3 with 16 GB RAM, macOS 27.0.1 (26A434), a Debug store measurement listed **10,000 headers in 0.843022334 s** and loaded a **14,400-line, two-hour note in 0.495921542 s**, both within the unchanged one-second limit. Artifact: `_prive/capture/scale/A830B128-5F6D-46A9-92E1-A6EF677AFEE4/result.json`; command log: `_prive/capture/scale.txt`. Generation is outside both timings. Listing suspends its caller while the system worker pool reads and strictly validates independent bounded headers, then returns the complete sorted result. Recovery and retention keep synchronous listing within their serialized mutation operations; there is no index, full-note cache or idle listing worker. This measures the store; [the UI check](#the-ui-check) measures the window's list and note in Release. The listing result has about 157 ms of margin on this machine; host load can affect it.

The Stop and Pause/Resume hardware gates remain **pending**. The available attempts failed because the microphone supplied no packets while the system source supplied packets. `_prive/capture/tone-and-stop.txt` is diagnostic evidence of each source's connected/packet state, not an accepted hardware result. Neither failed run wrote a PASS artifact. Microphone authorization reported authorized for the probe process, which did not establish that its real input could open. This is a hardware acceptance gap, not a synthetic-test failure. Both source permissions and actual input availability must be resolved by the owner before rerunning.

External-tone alignment and captured-system-WAV/file WER remain **owner-required and unmeasured**. The configured Parakeet Ultra set was verified locally with the manifest's hash-checking models tool; `_prive/capture/models.txt` records matching files. Installed-app permission behavior, real app Record/Stop, unplug/reconnect, AirPods profile changes and sleep/wake are also unverified owner gates. Explicit Pause during sleep is unverified too. No result here establishes a saved transcript, live lines, diarization or Stop-to-ready latency.

Three complete 600-sample one-second CPU intervals used the same isolated Debug app PID (75012), after its startup window-close action finished. CPU-time deltas were **0.01 s, 0.00 s and 0.01 s**, with a **0.01 s median** at centisecond display resolution. The raw top `IDLEW` display stayed **13** in all three captures; this is not a claim of zero or attributed wakeups. These are **provisional AC-power observations**: microphone setup remained unresolved, and the first interval overlapped other automated checks/builds. They do not establish the battery quiet gate. The startup stack sample showed no capture-writer or HAL/probe work frames during its three-second observation, which is not complete task or wakeup attribution.

Artifacts: `_prive/capture/power/quiet-1-top.txt`, `quiet-2-top.txt`, `quiet-3-top.txt`, `measurements.json`, `summary.json` and `summary.md`. The summary retains OS/build/configuration, source fingerprints, the unchanged PID, before/after CPU times and per-run power checks. Top requires a whole-second `-s 1` argument on this host. Wakeup attribution remains owner-required through real powermetrics task samples and, if needed, Instruments; unknown attribution is incomplete evidence. No privileged helper is installed.

## Setup on the Mac

- Two automatic checks, `os-version` and `disk-space`, plus two external permission steps, `mic-test` and `system-audio-test`, all without dependencies, then four model steps from `shared/config/model-steps-mac.json`: `model-parakeet` and `model-diarizer` verify or download their set, showing the percent of its bytes, and `load-parakeet` and `load-diarizer` load it once ([Guided setup](../specs/setup.md) R21, R22). A failed model step says one plain sentence with Retry, such as “Some of what Delia needs is gone from this Mac; click Retry to download it again.”, never its code. The automatic checks start as soon as Delia does, whether the window is open or not, and run off the main thread. Permission steps use no automatic worker slot and become done only after their probe passes; Skip remains available. After every event, the main actor attempts to save the state synchronously. A save error is logged and does not roll back the runner.
- `os-version` compares `ProcessInfo.operatingSystemVersion`, as `major.minor.patch`, with `minVersions.macos`.
- `disk-space` reads the space available for important use on the data folder's volume, which counts what macOS frees on demand, and compares it with `minFreeDiskBytes`. A shortfall shows both sizes in gigabytes, rounded down to one decimal, in “Delia needs 2.0 GB free on your Mac and only 1.2 GB is free; make some space, then click Retry.”; a read that fails says “Delia couldn't check the space on your Mac; click Retry.” and logs only the error's code.
- A saved state that cannot be read is not written at that launch, so its done and skipped steps are still there at the next one.
- Once setup is complete, at launch or when its last step ends, Delia registers itself to open at login with `SMAppService.mainApp`, once: `launchAtLoginRegistered` in `settings.json` records it, and Delia never registers again, so a user who turns it off stays off ([Guided setup](../specs/setup.md) R18). A check launch with `-DeliaCheckData` never registers. Settings' switch shows macOS's status, read when Settings shows and when Delia becomes active, with one quiet line naming it: “Status: On”, “Off”, “Turned off in Login Items” or “Not set up”. When the user turned Delia off in Login Items, macOS waits for their approval there: the switch is off and disabled, and a card says so, with Open Login Items. A registration or a change that fails says “Delia couldn't change whether it starts when you sign in; try the switch again.” (R19).

Get started on the welcome screen asks in microphone-then-system order (`PermissionController.ask`), one source at a time; until it is clicked, a launch asks nothing, and every later launch checks both at once (`firstLaunch`). AVCaptureDevice requests microphone access before a bounded driver open. The system probe constructs and starts the real tap/aggregate. Probe sampling begins after opening and authorization completes, for the full configured `probeSeconds`. A timeout is unavailable, never proof of denial or authorization, and the outstanding source lease remains held through late cleanup. Unknown authorization cannot record; unavailable hardware preserves prior authorization. Record checks eligibility again and its open worker claims the same lease.

A muted microphone shows `setup.fail.mic-muted` and leaves setup unresolved, but remains eligible to Record. Only denial shows one Settings card per source. Returning to Delia rechecks on activation without a timer or Retry. The configured URLs are `x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone` and `x-apple.systempreferences:com.apple.preference.security?Privacy_AudioCapture`; the manual paths are System Settings → Privacy & Security → Microphone and → Screen & System Audio Recording. `NSMicrophoneUsageDescription` and `NSAudioCaptureUsageDescription`, including English, Russian and Spanish InfoPlist.strings, come from the string catalog.

The installed/signed app's denial and fresh-authorization behavior requires the owner [permission matrix](../development/hardware-tests.md#mac-permission-matrix). A silent successful system stream is not accepted as evidence of permission. That matrix remains unverified until its artifacts are recorded.

## Signing

`apps/mac/Base.xcconfig` signs the app to run on the Mac that built it. To sign it with your own Apple Development certificate, copy `apps/mac/Signing.example.xcconfig` to `Signing.xcconfig` next to it and put your team id in it; git ignores the copy, and `Base.xcconfig` includes it when it exists. Developer ID signing and notarization are not set up.

## Speech baseline

Measured on battery on the owner's Mac (Apple M3, 16 GiB, macOS 27.0.1) on **2026-11-05**, using the Release bench and `apps/mac/scripts/speech-energy.sh` from tested implementation `a9c9142f51da1e6a9c1385de783071ead3acadb6`. Battery power is owner-confirmed; these captures have no separate power-source snapshot. The English input is 3,603.5701875 s, SHA-256 `56ee4802e5839aff00a183152ea7716551ac952d25e84f02c8519f3b3b82afd6`. Each of the three runs per variant has its own preceding 60 s quiet-baseline command. Actual captured baseline durations are 61.0–61.7 s; integration uses every sample's printed elapsed time, including partial intervals, rather than assuming one second. The owner observed harmless `Second underflow occured.` messages on powermetrics stderr; typical sampling intervals are about 1.2 s.

**Parakeet Ultra through FluidAudio/Core ML is selected for English, Spanish and Russian. Its accepted median net energy is 195.8 J; v3's recorded median is 172.9 J.** All three Ultra pairs pass the current parser and reproduce the saved report byte for byte. v3 run 2 lacks terminal bench attribution, so its recorded median is not accepted; this does not affect selection because v3 loses by more than the 0.5-point WER tie threshold. The parser's real and synthetic validation fixtures are described in [Hardware tests](../development/hardware-tests.md).

Energy is powermetrics' whole-machine CPU + GPU + ANE estimate over the whole bench process, with the paired quiet baseline scaled to that run's duration and subtracted. The table shows net joules; negative GPU net values mean the measured GPU power was below the scaled baseline. Values are rounded independently, so displayed subsystem sums can differ from the total by 0.1 J.

| Variant / run | Net CPU J | Net GPU J | Net ANE J | Net total J | Validation |
|---|---:|---:|---:|---:|---|
| v3 / 1 | 128.3 | 4.3 | 66.1 | 198.7 | Pass |
| v3 / 2 | 104.9 | 2.0 | 66.0 | 172.9 | **Not accepted** |
| v3 / 3 | 92.2 | -0.3 | 66.0 | 157.9 | Pass |
| Ultra / 1 | 128.6 | -0.2 | 67.5 | 195.8 | Pass |
| Ultra / 2 | 95.6 | -1.7 | 67.4 | 161.3 | Pass |
| Ultra / 3 | 137.3 | 4.4 | 67.1 | 208.8 | Pass |

| Median of three net totals | Joules | Subsystem split of the run with the median total (CPU / GPU / ANE) |
|---|---:|---|
| v3, recorded only; not accepted | 172.9 | 104.9 / 2.0 / 66.0 J (run 2) |
| Ultra, accepted | 195.8 | 128.6 / -0.2 / 67.5 J (run 1) |

The subsystem splits above belong to the median-total runs; they are not independent subsystem medians. The normalized tasks CPU times for runs 1 / 2 / 3 are v3 **28.9 / 30.4 / 29.1 s** and Ultra **29.1 / 30.3 / 31.0 s**. All six associated bench JSONs report a **0-byte swap delta**, including each variant's maximum over three runs. Swap is system-wide `vm.swapusage` after minus before; a positive delta means system swap increased. Product Parakeet through sherpa-onnx and product GigaAM are not built or measured.

Accuracy favors Ultra: its three-language meeting WER is 13.26 %, against v3's 14.03 %, a 0.7713-point lead beyond the 0.5-point energy tie threshold. Ultra's Russian meeting WER is 15.92 %, below the GigaAM e2e reference's 19.40 % plus 2 points, and its FLEURS Russian WER is 0 %, below the 12 % guard. The repository retains only `ultra` in the Mac variant configuration and only `parakeet-ultra-coreml` in the Mac model manifest. The module and bench use that default; the app does not link the speech module. The selected engine passes English R7, Spanish R10, Russian R9 and word-time R11 on the indexed references. The meeting, bench and accepted Ultra energy artifacts are all indexed. No product sherpa comparison was required or run, because Russian stays on Parakeet.

The older accuracy, load, readiness, hour speed, CPU time, peak memory, swap and Core ML assignment observations retain their original tested SHAs. Accuracy is from `f6e26336f7fb2101cc9449c23d95ba4ae7645d5c`, the original meeting and bench observations from `8c2ed28d50016b2ee061e7607caad1c03169f57f`, and the updated meeting decoding measurements from `e432aa2028f1165ccdefa62aa74654dfab2a49ba`. Those load/hour measurements were on **AC Power** and are not replaced by these battery energy runs. Their whole-process CPU medians for English / Russian remain v3 **34.10 / 35.15 s** and Ultra **33.86 / 35.49 s**; their separate hour table reports decode CPU time. The two GigaAM meeting WERs are reference-only venv results, rechecked with eligible 1.13.8 wheels; the older 2.0.1 artifacts below remain historical evidence. A later change may not worsen an accepted baseline by more than 20 % without a recorded reason.

The selection reads `meetings-v3.json` and `meetings-ultra.json` under `_prive/gate/e432aa2028f1165ccdefa62aa74654dfab2a49ba/`, the current 1.13.8 `meetings-gigaam-v3-e2e-rnnt.json` named by `decision.gigaamE2eEvidenceEntry` in `_prive/gate/evidence.json`, and `accuracy.txt` under `_prive/gate/f6e26336f7fb2101cc9449c23d95ba4ae7645d5c/`. The energy reports and their tested SHA are listed below. The evidence index retains each artifact's SHA-256 and actual tested revision.

### Energy evidence

All paths below are relative to `_prive/gate/a9c9142f51da1e6a9c1385de783071ead3acadb6/`; every row has tested SHA `a9c9142f51da1e6a9c1385de783071ead3acadb6`. Its index entry is the filename without its extension plus `-a9c9142`. The six baseline captures, six bench captures, six bench JSONs and two original reports are appended to `_prive/gate/evidence.json`, preserving all earlier entries. The `decision` object records Ultra and Russian Parakeet; `energyBaseline` preserves each capture's validation result. The documentation and parser-fix commits are not tested energy implementations. Original artifacts are unchanged, and new owner captures must use a new clean implementation SHA.

| Artifact | SHA-256 |
|---|---|
| `baseline-parakeet-coreml-v3-run1.txt` | `2dfd3f859a88228fe75158ffe6ce04901c9f58ede8fd295c0f82862c4f1844af` |
| `powermetrics-parakeet-coreml-v3-run1.txt` | `40370832ee751dafa0f9227481a62f3e15604b2dcc88b27057f3ca12bd890bd1` |
| `parakeet-coreml-v3-hour-run1.json` | `bca6aebe3615a6d9a3aee362e9e5c47ee66aea61134ddfb70488cd18879e278e` |
| `baseline-parakeet-coreml-v3-run2.txt` | `877b771fac47a7d3203d21d45d57ba994f5b5154f5aa93ba30eba8a1b0a43950` |
| `powermetrics-parakeet-coreml-v3-run2.txt` | `978ff7ce46d6107ce4ae816382d711f88280197736375948c3636059cb83a407` |
| `parakeet-coreml-v3-hour-run2.json` | `e29835e0ee430e7e6fffd62925c216bdcfda3e68fc3cf41f0ea05d16443e115b` |
| `baseline-parakeet-coreml-v3-run3.txt` | `abd82a5e9b06dbae1cae9876b3ecdbb9f7db7a2d7330458f32ad71dddb281253` |
| `powermetrics-parakeet-coreml-v3-run3.txt` | `24774da3d49c6f5e0b9acdd15524ebb453defef68800eb6ecc49a0db320b38c2` |
| `parakeet-coreml-v3-hour-run3.json` | `2ff09090c5a41676a489b6ac4dbdcc0f74a38cdcc49ba0e1641a83bcbca2f54d` |
| `energy-parakeet-coreml-v3.txt` | `605ea56505966d4dbeb6779cc99e323b6b8c3b62f1a293833f3d33b541d568d2` |
| `baseline-parakeet-coreml-ultra-run1.txt` | `e2352b5d2afdd0edd4a53cac4a9ebdc012620f2fe29179156f8b0fa2bccb0753` |
| `powermetrics-parakeet-coreml-ultra-run1.txt` | `0c49b4fe5380e292605ceea90e8966de12e5060137fb65218b98b9e25f87101a` |
| `parakeet-coreml-ultra-hour-run1.json` | `1b75d799c934a9f01ec87e1d73fcdfedde32a38146b11240b5a690c57d7141f1` |
| `baseline-parakeet-coreml-ultra-run2.txt` | `4ee6bfd7f6653c25abd54b6880f41cff03cb68fc4a5a082fda6822e5374870df` |
| `powermetrics-parakeet-coreml-ultra-run2.txt` | `68399070b7f2b268796712f3e393f610182836abc531888e51e54c7be868420a` |
| `parakeet-coreml-ultra-hour-run2.json` | `019f1a0317611f426269375dcfab77045de7020714f3fdd672391afbebf7bf18` |
| `baseline-parakeet-coreml-ultra-run3.txt` | `cb07f2f2bba1975554601b8ff8b2c5796cd03e7aabed6c1a1a0af70e345ab6a7` |
| `powermetrics-parakeet-coreml-ultra-run3.txt` | `732e5c672ffcdf03456039bf8480d0b4965d482e7f029aca7ecc28128ad59eb9` |
| `parakeet-coreml-ultra-hour-run3.json` | `47dabfa1b94cd4e896f34238c568ac295f88a0d5ae404ae98fc6a50cafe9f585` |
| `energy-parakeet-coreml-ultra.txt` | `a785cf3c8ed7949552f55ef65035e07c61da6372b51d8c537ad499280d999a81` |

### Current accuracy evidence

These are the English R7, Spanish R10 and word-time R11 prerequisites used by the decision. The Russian measurements were collected with `DELIA_RUSSIAN_ENGINE=pending`; their measured values satisfy the Parakeet guard for the accuracy-leading Ultra variant. The original run settings remain in the evidence index.

| Entry | Tested SHA | Artifact | Artifact hash (SHA-256) |
|---|---|---|---|
| `accuracy-parakeet-coreml-v3-f6e2633` | `f6e26336f7fb2101cc9449c23d95ba4ae7645d5c` | `_prive/gate/f6e26336f7fb2101cc9449c23d95ba4ae7645d5c/accuracy.txt` | `134795c897288c6cd627ab7835854bbdab9d78a5f663d9f7e15393263151ecd9` |
| `accuracy-parakeet-coreml-ultra-f6e2633` | `f6e26336f7fb2101cc9449c23d95ba4ae7645d5c` | `_prive/gate/f6e26336f7fb2101cc9449c23d95ba4ae7645d5c/accuracy.txt` | `134795c897288c6cd627ab7835854bbdab9d78a5f663d9f7e15393263151ecd9` |

## Build and run

Run these from the repository root. [Build](../operations/build.md) says how to install XcodeGen once.

| Command | What it does |
|---|---|
| `apps/mac/scripts/check-all.sh` | Runs shared checks, both package suites, the real-time C checker, isolated controller checks, generated privacy resources, the Debug and Release startup regression suites and both app builds; stops at the first that fails, or when a package, the controller host or a startup suite passed no test ([Build](../operations/build.md)). Run it before every pull request: there is no macOS CI ([CI](../operations/ci.md)). |
| `swift test --package-path apps/mac/Packages/DeliaCore` | Runs the pure rules' tests, the shared setup fixtures among them. |
| `swift test --package-path apps/mac/Packages/DeliaKit` | Runs the store, audio, speech and model-download tests. |
| `swift build --package-path apps/mac/Packages/DeliaKit -c release --product delia-speech-bench` | Builds the speech bench in Release ([Hardware tests](../development/hardware-tests.md)). |
| `swift build --package-path apps/mac/Packages/DeliaKit -c release -Xswiftc -DDELIA_MEASUREMENTS --product delia-transcription-bench` | Builds the system transcription bench in Release ([Hardware tests](../development/hardware-tests.md#mac-transcription-bench)). |
| `python3 apps/mac/scripts/check-capture-controller.py` | Tests the actual controllers with injected devices and isolated temporary storage, setup's model steps and the transcription coordinator with stand-in downloads and engines, the mascot reader and its startup loading against the brand files, the mascot's clocks with an injected sleep and Reduce Motion flag, and `settings.json`, the hot keys, the Record/Stop hot key the runtime registers from the setting or `shortcuts.json` with a press dispatched to it, the microphone choice's names over stand-in devices and its composition, launch at login, and meeting detection's runner over a stand-in watch and recorder and over the real controller, without launching AppKit. The hot-key tests register and release real ⌃⌥⇧⌘ combinations, hand a press to the dispatch directly and post the key window's and the app's resign notifications to an unshown shortcut field themselves, sending no keyboard input; if another app holds one of them, the run fails. Launch at login runs against stand-ins for `SMAppService`, so the run never registers Delia with macOS; it follows a real `SetupController` over a saved state, and Settings' switch is shown briefly in a window of the test process and read through its `NSSwitch`. The notes list, the recording feed and the observation bridge run against a temporary store, and the window's views compile there too, against a test-only `AppRuntime` (`apps/mac/AppTests/HostRuntime.swift`) that builds the real controllers, transcription and island and composes them with the app's own `connectNotes`. The island's tests (`IslandTests.swift`) show its real panel briefly and drive hover, visibility, the screens, the pointer's position and display changes through the island's own inputs, never pointer events, and render its card with the material and with the opaque fallback. |
| `python3 apps/mac/scripts/privacy-strings.py` | Generates localized InfoPlist.strings and usage descriptions in project.yml from the catalog; run after accessor generation and before XcodeGen. |
| `xcodegen --spec apps/mac/project.yml` | Writes `Delia.xcodeproj` and its `Info.plist` next to `project.yml`; git ignores both. Run it after a change to `project.yml` and after adding or removing a source file. |
| `xcodebuild -project apps/mac/Delia.xcodeproj -scheme Delia -configuration Debug -destination 'platform=macOS,arch=arm64' -derivedDataPath apps/mac/DerivedData -quiet build` | Builds `Delia.app` into `DerivedData/Build/Products/Debug/` in `apps/mac`. |
| `open apps/mac/DerivedData/Build/Products/Debug/Delia.app` | Starts the debug build. |

After a change to `shared/strings/catalog.json`, run `python3 tools/delia.py strings` from the repository root to regenerate the string accessors, then `python3 apps/mac/scripts/privacy-strings.py` before `xcodegen --spec apps/mac/project.yml`.

### The run check

Started with the launch argument `-DeliaRunCheck <file>`, Delia writes what its window shows, `welcome`, `home`, `notes` or `note`, to that file whenever the window opens or changes page, and `closed` when it closes. So the check needs no Accessibility or Screen Recording access, and it sends no input: the quit is an Apple event. The check uses an isolated `_prive` data folder selected by the Debug-only `-DeliaCheckData` argument. Release refuses this argument (including a missing value) before data access, logs the public code `check-data-release` and exits 1; it never uses the real data folder instead. A Release build made for the UI check's timings with the `DELIA_UI_CHECK` compile condition ([The UI check](#the-ui-check)) accepts it as Debug does; the shipping Release is never built with it. From the repository root, after the Debug build, with no other Delia running:

A check launch, one with any `-Delia…` argument (`-DeliaCheckData`, `-DeliaRunCheck`, `-DeliaUICheck`, `-DeliaInstanceCheck`, `-DeliaCaptureCheck`, `-DeliaTranscriptionCheck`), opens no real audio device, process tap or aggregate and starts no audio, so the checks agents run never touch the Mac's sound system: its permission check asks macOS nothing and opens nothing, both sources stay not checked (`PermissionController.State.notChecked`), and Record opens no source. A check that needs real devices opts in as the hardware tests do, with `DELIA_HW_TESTS=1` in its environment or the argument `-DeliaHardware YES`; the capture and transcription checks below do (`launchUsesRealAudio` in `apps/mac/App/StartupChecks.swift`, composed by `connectMicrophone`).

The Debug `-DeliaInstanceCheck YES` hook reuses the validated startup recording configuration and closes the window only after its configured sleep succeeds. Configuration, sleep and cancellation failures write `error check-configuration`, `error check-sleep` or `error check-cancelled` and log that public code. Once an error is reported, subsequent page or close notifications cannot replace it with `closed`. A report write failure is logged as `run-check-write` and its numeric error code.

The owner grants permissions to this app and closes other Delia instances first. Permission dialogs are owner actions; this check never answers one. Completing only os-version/disk-space no longer completes setup: both permission probes must pass, unless explicitly skipped. A launch over a new data folder reports `welcome`; later window visibility depends on all four saved steps and on Get started.

```bash
mkdir -p _prive/capture/run-check
capture_run=$(mktemp -d "$PWD/_prive/capture/run-check/run.XXXXXX")
app=apps/mac/DerivedData/Build/Products/Debug/Delia.app
DELIA_HW_TESTS=1 "$app/Contents/MacOS/Delia" -DeliaCheckData "$capture_run/data" -DeliaCaptureCheck "$capture_run/reports" -DeliaRunCheck "$capture_run/window.txt"
capture_status=$?
cat "$capture_run"/reports/*/result.txt
test "$capture_status" -eq 0
```

`-DeliaCaptureCheck` takes a report directory. Each invocation creates a fresh UUID subdirectory with `result.txt`, writes RUNNING before the check, then PASS or FAIL. The process exits 0 only after a passing check and a successful final report write; a failed check or either report write exits 1 with a code-only diagnostic. A missing or RUNNING result is never a pass. Use only the new `capture_run` directory and require both its PASS and exit 0; earlier runs remain separate.

Wait for this check to finish before reading its result. The required result is `PASS Record Stop note WAV close reopen`; any FAIL is a failure. CaptureRunCheck calls the same Record/Stop functions as the buttons, checks the actual persisted processing note and every enrolled WAV, and closes/reopens the app's own window with AppKit actions. The stop delay is 0.2 s and the maximum note duration 500 ms, from bundled mac-capture-checks.json. Every WAV must match stopSamples and fit within rounded endMs. No final transcript is expected.

The check exits after verifying the reopened window. Then run `python3 apps/mac/scripts/instance-check.py`. Both checks use isolated data and no generated keyboard or mouse input; they never remove the owner's setup state.

`-DeliaTranscriptionCheck <report directory>` is the Debug app's transcription check, with the same report rules. It calls the controller's Record, and its Stop `stopAfterSeconds` (0.2 s) later, waits up to `readyTimeoutSeconds` (600 s) for the saved note to leave processing, and requires it ready, with its saved end the click's cutoff within `stopLimitMs` (500 ms) and every recorded WAV at its saved Stop length. It then measures the app itself for `quietSeconds` (600 s): its idle and interrupt wakeups from `proc_pid_rusage` and its CPU time from `getrusage`, within `quietMaximumWakeups` (30) and `quietMaximumCpuSeconds` (0.05 s). These values come from the bundled `transcription-bench-mac.json`. The result is `PASS transcription click-to-ready <s> note-end <ms> quiet <n> wakeups <s> cpu-s` or `FAIL transcription check`. A fresh check data folder has no models: clone them into its `models/` folder first, so the note's engine is verified and loaded instead of downloaded:

```bash
mkdir -p _prive/capture/run-check
check_run=$(mktemp -d "$PWD/_prive/capture/run-check/transcription.XXXXXX")
mkdir -p "$check_run/data" && cp -cR _prive/transcription/models-task10 "$check_run/data/models"
app=apps/mac/DerivedData/Build/Products/Debug/Delia.app
DELIA_HW_TESTS=1 "$app/Contents/MacOS/Delia" -DeliaCheckData "$check_run/data" -DeliaTranscriptionCheck "$check_run/reports" -DeliaRunCheck "$check_run/window.txt"
check_status=$?
cat "$check_run"/reports/*/result.txt
test "$check_status" -eq 0
```

### The UI check

`apps/mac/scripts/ui-check.sh` runs Delia's own window through its own actions, with synthetic notes only, and sends no keyboard or mouse input. From the repository root, after the Debug build, with no other Delia running:

```bash
apps/mac/scripts/ui-check.sh        # the Debug build
apps/mac/scripts/ui-check.sh scale  # Release, 10,000 notes and a two-hour note, timed
```

The script starts the app with `-DeliaCheckData <run>/data -DeliaUICheck <run>/reports -DeliaRunCheck <run>/window.txt` in a new `_prive/capture/ui-check/run.*` folder. `scale` first builds Release with the `DELIA_UI_CHECK` compile condition into the UICheck folder of the build folder `DerivedData` in apps/mac, reusing the package checkouts, and adds `-DeliaUIScale YES`. The check, `apps/mac/App/UIRunCheck.swift`, exists only in Debug and in that build. `-DeliaUICheck` without a validated `-DeliaCheckData` stops the launch as `check-data-invalid` (`UIRunCheckRules.requireIsolated`).

The check's runtime is synthetic. Its data folder must be new, absent or empty, or the launch stops as `check-data-invalid` before any controller exists (`requireFreshCheckData`), so a folder another run left, with notes to recover or model sets to check, is never touched. Recovery, the retention sweep and the launch's model check (`reconcileModels: false`) do not run, so nothing is downloaded. Setup does not start until the check's failed step (step 8), and there is no permission probe, permission request, login registration, global hot key, recheck on activation, or island fed by the recording feed. Nothing records. SwiftUI builds its accessibility nodes only once an assistive client asks for them, so the check asks Delia itself, through the client API on its own process, which needs no Accessibility permission. It reads the tree through the window's own accessibility calls (`apps/mac/App/WindowSnapshot.swift`), as VoiceOver reads it, a form control's title included. The steps, each of which fails the check:

1. It opens the window on the new folder: the welcome screen alone, with its sentence, its smaller line and Get started, and no sidebar or Record. It writes `welcome-tree.txt` and `welcome.png`. It presses Get started through the button's own accessibility action, which asks macOS for nothing on this runtime, and Home must show: the Record button, Recent notes, the sidebar's Home and Notes, the sidebar's Settings button, and no setup step's name, state or action, and no Setup or “Setting up Delia”. Get started must be kept in `settings.json`. It writes `home-tree.txt` and `home.png`, then closes the window.
2. It saves `uiNotes` ready notes of `uiLines` lines (`shared/config/mac-capture-checks.json`), or `scaleNotes` with the newest at `scaleLines` lines in the scale mode, and four older ones for the page's messages: one with source warnings, a failed run, a run whose recording is gone, and a draft.
3. It lists the notes and opens the window on Notes. The list counts from the start of the listing, through opening the window and its drawing, until a read of the window's tree has found the newest row; `readSeconds` is the listing's share.
4. It selects the newest note through `NotesLibrary.select`. The note counts once its first line has a laid-out frame and the window has drawn. The tree must hold that line, My notes, Export as Text…, Show Transcript and the sidebar's label. It writes `tree.txt` and `window.png`.
5. It scrolls through `TranscriptViewport` and reads the view's real scroll geometry. Each time, the reader's line and offset must be kept, and the view must really be there:
   - It scrolls to line 2 plus 15 points, and Jump to live must show.
   - A live line lands above the reader.
   - The final transcript replaces every id.
   - The window closes and reopens.
   - The page leaves for Home and comes back. The note is then read again as saved, so the reader is on the line at the same time.
   - It presses Jump to live through the button's own accessibility action. The view must reach the bottom, and the button must go.
   - A new live line arrives at the bottom and must be followed.
6. It reads what the pages say:
   - the warnings of a recorded note;
   - the live transcript's stopped sentence, never its code;
   - a failed run's sentence and Retry, never its code;
   - a recording that is gone;
   - a draft's Record and microphone line.
7. It finds the sidebar's Settings button in the window's accessibility tree, opens Settings by pressing it through its own accessibility action, and reads the Settings window: Recording with the microphone picker and its choice, the call-sound switch and the two meeting switches with their lines; Shortcut with the field, its ⌃⌥⌘R and its two lines; General with the launch-at-login switch and its status line; and Troubleshooting, closed, so no step's name or Skip shows. Each control must have the label VoiceOver reads. It writes `settings-tree.txt` and `settings.png`, then closes the window.
8. It fails a setup step itself: it claims the model steps, so nothing downloads, starts setup, gives the two checks' ends and fails `model-parakeet` with its download sentence; the two checks also run on the check's own folder, and their late ends change nothing. Home must then show the one card, “Delia couldn't download what it needs; check your internet.” with Try again, and no getting-ready line. It closes the window, and Delia must be back in the menu bar. It opens Settings as the menu-bar menu's Settings does: the same `showSettings`, with the app's own Settings action read from a view's environment as the menu's view reads it. Delia must be a regular app at once, then Settings must be on screen, and its key window whenever Delia is active (macOS grants activation for the user's own click on the menu-bar item, which a check launch does not make, so coming in front of another app is an owner check), and Settings must show Troubleshooting open by itself, with “Something didn't work; the step below says what to do.”, the steps, the failed step's sentence and Retry; closing it must return Delia to the menu bar. It writes `home-card-tree.txt` and `troubleshooting-tree.txt`.
9. With Delia in the menu bar and hidden, it shows a synthetic recording on the island, whose panel must be on screen. It gives the island its own visibility and hover inputs, as the island's tests do, because a locked screen occludes every window. It reads the card: the mascot's label, the line, Stop, Pause and Open note. No capture runs, so the card shows no source rows. Then it reads notes-ready. Then it turns rest on, as the app does after Get started, on a stand-in notch at the top of the first screen when the screen for rest has none (a lid closed, or a Mac without a notch), and the island must be at rest with nothing scheduled and no card; hovered, the resting card must show the mascot “Delia”, Record, the microphone line and Open Delia, and no Settings; Record is not pressed. Once the pointer leaves, nothing may be scheduled. It writes `island-tree.txt`, `island.png`, `island-rest-tree.txt` and `island-rest.png`.
10. It opens the window again, renames one synthetic note and moves another to the Trash. On Notes, it runs Rename through the row's own accessibility action; the note must open with the cursor in its title field, and the File menu's Move to Trash must then be off and have no ⌘⌫. The field's own editor takes “Synthetic renamed” through its text input, as the keyboard's typing does, with no event posted, and the check ends the editing, as clicking away does. The list, the window's title and the stored note must have the new title. Move to Trash must then be on with ⌘⌫; the check chooses it through the menu's own action, the question must name the note, and its Cancel, pressed through its own accessibility action, must keep the note. Notes must show the new title in place of the old one. It then runs Move to Trash through another row's own action; the question must show in its sheet, which it draws as `trash-ask.png`, and it presses the sheet's Move to Trash through its own accessibility action. The note's folder must be gone from the notes and its row from the list, which must still show the renamed note, and the whole note must be in `check-trash/` in the check's own data folder: a check launch moves notes there (`checkTrash`), so the check never touches the user's Trash. It writes `edit-tree.txt` and `edit.png`.
11. It reads the app's menu: New note ⌘N, Record ⌘R, Export as Text… ⌘E, Move to Trash ⌘⌫, Show Transcript ⌥⌘T, the system's Settings… ⌘, and About Delia. It writes `menu.txt`.
12. Every label and value it read, and those menu titles, must pass `shared/config/plain-language.json` ([Strings](../development/strings.md#plain-words-on-the-mac)). Any that does not is listed in `plain.txt`.
13. It writes `timings.json` as soon as the two are measured: `notes`, `readSeconds`, `listSeconds`, `openSeconds`, `scale` and `build`. In the scale mode, `listSeconds` and `openSeconds` must each be at most `scaleSeconds` (1 s).

The result is `<reports>/<uuid>/result.txt`, from the capture check's report writer (`CaptureRunCheck.execute`). A pass reads `PASS UI welcome home select line close reopen anchor settings rename trash`, and the process exits 0. A failure also writes three files, and a file it cannot write is logged as `ui-check-artifact-write` without changing the result:

- `failed.txt`: the step, and the transcript's and viewport's ids, counts and positions;
- `failed-tree.txt`, and `failed-window-<n>-tree.txt` for each other titled window open then, such as Settings;
- `failed-island-tree.txt`.

The window's own views draw `window.png`, `welcome.png`, `home.png` and `settings.png`, so materials and vibrant text come out darker than on screen. Use the images for the layout, not the colours; the screens below have them right.

The check opens Troubleshooting only by failing a step: SwiftUI's disclosure triangle in Settings takes no press from Delia's own process, through its node or through the accessibility client on its own process, so VoiceOver's own press is an owner check.

Measured on the owner's Apple M3 Mac15,3, macOS 27.0.1 (26A434), on AC power with the screen locked and other builds running, with the Release build `scale`, 10,004 notes and a 14,400-line note, three runs:

- The list showed in 0.673 to 0.719 s, from the listing's start to the read that found the newest row. The listing's share was 0.364 to 0.414 s.
- The two-hour note opened in 0.416 to 0.429 s.

Before the timed interval, the check lists the notes once, untimed: the notes were written just before, and the app reads every header at launch, in recovery and in the library's listing, before any window opens. The timed listing still opens, reads and parses every header again. Without that first listing, on files written moments before, the list took 0.930 to 1.045 s, with a listing of 0.610 to 0.743 s, and two runs of three missed 1 s.

The listing is bound by the file system: opening and reading the 10,004 files takes about 0.25 s on this Mac. Parsing the 10,004 header lines takes 0.045 s in parallel, now that each is parsed once. A SwiftUI list of 10,000 rows takes about 0.25 to 0.35 s to show on its own. The Debug check showed its seven-note list in 0.07 to 0.19 s. Artifacts: `_prive/capture/ui-check/run.BgzGo8`, `run.EKXxrJ` and `run.auD4CU`.

### The screens

`DELIA_SCREENS=<folder> python3 apps/mac/scripts/check-capture-controller.py --filter renderTheScreens` renders the real views of every screen to PNGs in `<folder>`, in light and dark, in the main window as `makeMainWindow` makes it, 1100 by 700 points: the welcome screen and its asking line, Home at rest, getting ready, with the microphone turned off, with the sound system not responding, with a failed download, recording, paused and after Stop, Notes, a note, the note with its title being edited, with Rename speaker's popover (`-1.png`), with a line being edited, and with Move to Trash's question (`-1.png`, the sheet), each started through the page's own accessibility actions (the pencil shows only under the pointer, so it is not drawn), and Settings with Troubleshooting closed and opened by a failed step. A right-click menu is not drawn: macOS draws it only while a person holds it open. Add `DELIA_SCREENS_LANG=ru` for the Russian texts. `apps/mac/AppTests/ScreenRenders.swift` builds each screen on the test-only runtime with notes of its own, a recording over stand-in devices and setup's events given directly, so nothing records or downloads, and shows each window of the test process off screen, with no input. Each image is the window server's image of that window, frame, toolbar and materials included, which macOS gives a process for its own windows with no Screen Recording access. Without `DELIA_SCREENS` the test renders nothing.

### Owner checks

The app is accepted provisionally, as the transcription was: these owner checks are **PENDING**, and none of them is passed until the owner records its result. They need a person at the Mac, with the screen unlocked and real devices, and no agent runs them ([Hardware tests](../development/hardware-tests.md#mac-capture-checks) lists the commands and artifacts):

| Check | Status |
|---|---|
| First launch: the welcome screen, Get started with Allow for the microphone and Allow for the call's sound, then Home and Record, within a minute; the menu-bar icon | PENDING |
| The island: its card on hover, the first click on Pause, Pause and Resume, Stop, then notes-ready opening the note | PENDING |
| The resting island: hovering the notch opens its card; Record from it records; Open Delia; leaving closes it; nothing shows at rest; a click on the menu bar beside the notch, card open or not, reaches the menu; no resting island on an external display without a notch | PENDING |
| The microphone choice with AirPods or headphones, unplugged and plugged back while recording | PENDING |
| The menu-bar menu and its microphone tick, and ⌃⌥⌘R from another app | PENDING |
| Settings from the sidebar, and from the menu-bar menu with no window open and another app in front: it comes to the front, and closing it leaves the Dock | PENDING |
| Launch at login after setup, and turning it off | PENDING |
| Export as Text… with My notes | PENDING |
| Move to Trash on a recorded note: it is in the Trash with its recording, and Finder's Put Back brings it back to Delia's list at the next launch | PENDING |
| Full-screen Zoom, Stage Manager, an external display and closing the lid while recording | PENDING |
| VoiceOver through the welcome screen, Home, the sidebar, a note and its transcript, Settings with Troubleshooting opened, and the island | PENDING |
| Quiet with the window closed: three 10-minute measurements within 20 % of the quiet capture baseline | PENDING |
| Meeting detection with “Record meetings automatically” on: a Zoom call records by itself about `sustainSeconds` (5 s) after the call takes the microphone, in a note named after the app, and stops about `graceSeconds` (20 s) after the call ends; paused before the end, it keeps recording; Activity Monitor shows Delia idle between the call's start and end; then `DELIA_HW_TESTS=1 swift test --package-path apps/mac/Packages/DeliaKit --filter theWatchSeesAProcessTakeAndLetGoOfTheMicrophone` passes ([Hardware tests](../development/hardware-tests.md)) | PENDING |
| Each app's bundle ids in `shared/config/detection.json`: a call or meeting in each installed app (Teams, Zoom, Webex, Slack, Discord, FaceTime, Chrome, Edge, Firefox, Brave, Safari) is detected or not; record which. FaceTime and Safari are detected only if the app itself runs input, not its shared helper; a call relayed from an iPhone is never detected. An app that is not detected needs the bundle id of its own process that runs input added, never a shared helper's | PENDING |

## Speech reference accuracy

### Retained engine acceptance

The clean implementation `88aa9ee603113e96d0d21b8ab1aa632d5e1a3d98` passed the complete `apps/mac/scripts/check-all.sh` with exit 0 and no warnings: 132 Python tool tests, the shared checks, 16 DeliaCore tests, 62 DeliaKit tests, Xcode project generation and the Debug app build. The tree stayed clean after the checks and measurements.

With `DELIA_HW_TESTS=1 DELIA_RUSSIAN_ENGINE=parakeet`, the accuracy suite passed all 13 tests, including the pure validation regressions and one Ultra case for each hardware test. English R7 is **0.00 % (0/126)**, Spanish R10 **1.92 % (1/52)** and Russian R9 **0.00 % (0/60)**. R11 matched **126/126** words, all within 0.5 s, with worst offset **0.29 s**; every decoded word passed ordering and audio-bound checks. All 18 retained Ultra model files passed their pinned size and SHA-256 checks. The three Release single-file reference runs reproduced those WERs. All 57 meeting item scores and aggregates match the preceding measurements: Ultra remains at **13.26 %** mean language WER and **15.92 %** Russian WER.

The evidence entries are `accuracy-parakeet-coreml-ultra-88aa9ee` and `meetings-ultra-88aa9ee`. Every artifact below is under `_prive/gate/88aa9ee603113e96d0d21b8ab1aa632d5e1a3d98/`, with that actual tested SHA in `_prive/gate/evidence.json`:

| Artifact | SHA-256 |
|---|---|
| `accuracy.stdout.txt` | `4395d242c653c06a649251e5570b331ffd9c5daf11287f939b863249f3267e8b` |
| `accuracy.exit.txt` | `9a271f2a916b0b6ee6cecb2426f0b3206ef074578be55d9bc94f6f3fe3ab86aa` |
| `check-all.txt` | `1ccfd2748788bf37a507fb52494cc0c064c8f0608770cd8c1680a30c69dd95f6` |
| `check-all.exit.txt` | `9a271f2a916b0b6ee6cecb2426f0b3206ef074578be55d9bc94f6f3fe3ab86aa` |
| `model-verification.json` | `0f9013b02bcd97730995bf347d0e5c726f0eabef99adff67df00db458c9df083` |
| `meetings-ultra.json` | `b63e3421d567ec83483d3934f33a202ce070061c0d149e883080bde138ddd258` |
| `hour-summary.json` | `f54076ba3319d2409f55084098bcd83ccbd5deb4d2605473f7f1a86262d48b4e` |

The same clean implementation repeated three English-hour and three Russian-hour runs on **AC Power** after single-file WAV validation was added. Each row is the median of three runs; swap is the largest system-wide after-minus-before change. All runs used utility QoS and task priority. These are timing and memory observations, not battery energy measurements.

| Ultra audio | Decode s | Decode CPU s | Real-time factor | Peak MB | Largest swap delta, bytes |
|---|---:|---:|---:|---:|---:|
| en | 33.43 | 30.11 | 107.8× | 214.1 | 128385024 |
| ru | 31.68 | 31.50 | 113.7× | 203.3 | -25165824 |

The English swap increase cannot be attributed solely to the bench; Russian swap decreased in every run. Median decode/CPU times improved over the earlier AC observations and peak footprints stayed within 1 %. The input WAV hashes are unchanged. The committed meeting recipe rebuilt all 114 audio/reference files plus the manifest, provenance and alignment byte for byte; its checksum file also matches.

The eligible-wheel GigaAM references are under `_prive/gate/58ffa34a11273662f4cb250da02981bf14f877e8/`, entries `meetings-gigaam-v3-e2e-rnnt-58ffa34` and `meetings-gigaam-v3-rnnt-58ffa34`. Their 1.13.8 runner and scorer are unchanged by the later single-file format check. They remain **19.40 %** and **17.26 %**; the Russian decision still passes **15.9196 % ≤ 19.3972 % + 2 points**. Older reference entries retain their actual versions and SHAs.

Earlier cold/cached load and compute-placement evidence still applies: model loading, compute configuration, FluidAudio, retained Ultra model files and inference settings have not changed. The owner's accepted energy evidence retains SHA `a9c9142f51da1e6a9c1385de783071ead3acadb6` and median **195.8 J**. The sampler now detects root-owned processes without `kill -0` and confirms bounded shutdown; valid earlier power integrals are unchanged. Fresh privileged sampler/battery captures are owner-run and have not been taken with the revised wrapper. No new energy value is claimed. The acceptance documentation changes no measured implementation, so its final commit needs no further accuracy, meeting, bench or energy run.

### Variant comparison

Measured on this Apple Silicon Mac with macOS 27.0.1 on 2026-11-05, through Delia's 14.96 s chunks and the serialized opt-in accuracy tests ([Hardware tests](../development/hardware-tests.md)). The comparison measured both Parakeet variants; both passed English R7, Spanish R10 and word-time R11. Only Ultra is retained in the current configuration and manifest. The Russian reference was measured with `DELIA_RUSSIAN_ENGINE=pending`; these short references alone do not select a variant or a Russian engine. The meeting and energy evidence selects Ultra, and its Russian measurements pass both Parakeet guards (see Speech baseline). The Mac GigaAM engine and app transcription pipeline are not built yet.

| Variant | English WER | Spanish WER | Russian WER, measured only | English word times |
|---|---|---|---|---|
| `v3` | 0.79 % (1/126) | 1.92 % (1/52) | 3.33 % (2/60) | 126/126 matched, all 126 within 0.5 s; worst 0.29 s |
| `ultra` | 0.00 % (0/126) | 1.92 % (1/52) | 0.00 % (0/60) | 126/126 matched, all 126 within 0.5 s; worst 0.29 s |

Both variants also passed the word-order and audio-bound checks. The suite completed all four tests, two cases each, with exit 0. FluidAudio 0.18.2 loaded the pinned local sets with `.int8` encoder selection, its model hub offline and its logger silenced. No timing, memory, placement or energy result is inferred from this accuracy run.

### Evidence map

`_prive/gate/evidence.json` records these entries with their input and model-manifest hashes. Both were measured on the clean implementation commit below; a later documentation commit is not a measured implementation. All hashes here are SHA-256.

| Entry | Tested SHA | Artifact | Artifact hash |
|---|---|---|---|
| `accuracy-parakeet-coreml-v3` | `695211924b1641516a017cf3b580e8084d0b9178` | `_prive/gate/695211924b1641516a017cf3b580e8084d0b9178/accuracy.txt` | `33d24380a166d78e1a1dc8955df59a5cae5688b901fefd5f93ea79dbf02b3923` |
| `accuracy-parakeet-coreml-ultra` | `695211924b1641516a017cf3b580e8084d0b9178` | `_prive/gate/695211924b1641516a017cf3b580e8084d0b9178/accuracy.txt` | `33d24380a166d78e1a1dc8955df59a5cae5688b901fefd5f93ea79dbf02b3923` |

The preserved exit status is in `_prive/gate/695211924b1641516a017cf3b580e8084d0b9178/accuracy.exit-status.txt` (hash `9a271f2a916b0b6ee6cecb2426f0b3206ef074578be55d9bc94f6f3fe3ab86aa`). The model manifest is `shared/config/models-mac.json` (hash `846e2fd433b6c4162a7f7740c942413e00c459c37adb6a5d7a2f894b39757955`); all 21 v3 files and 18 Ultra files were verified against their pinned sizes and hashes. The speech config is `shared/config/speech.json` (hash `1b6b229056d2f25161eb29f1be4c2fbeb3eb6e53c1929c516022af9afa2da895`).

| Input | Hash |
|---|---|
| `shared/fixtures/speech/librispeech-6930-75918.wav` | `4762b621b549fbfbdafa69b19be6cd4aff10d712fc1aa88a817d0751d110af45` |
| `shared/fixtures/speech/librispeech-6930-75918.txt` | `7fab2b3ec05d78820786f74611441f0df23bbf5f155a0e08a073dc2476472d11` |
| `shared/fixtures/speech/librispeech-6930-75918.words.json` | `e8e964708962eec0a078e74ccec1fe86fab51b2382336738177ce0721026acec` |
| `shared/fixtures/speech/fleurs-es.wav` | `6ae9fae7fa641abe8c7eab1e740c3dd66bd831917a870b304b1d62a3895f4e46` |
| `shared/fixtures/speech/fleurs-es.txt` | `cf39b6a6ad2e83cc9f805edba9d8b7e9090e884320e3cd34eb6f2cbdb1ecbb1f` |
| `shared/fixtures/speech/fleurs-ru.wav` | `c3d219248edb586762cf4b13eeca0c095bbbec1923f884b1a9947dc833b648b8` |
| `shared/fixtures/speech/fleurs-ru.txt` | `3848676c26dfa9dce48accb160bc4180e73b15347ddbfdd65185ae71d9aad0fb` |

## Speech bench measurements

Measured on 2026-11-05 on Apple M3, 16 GiB, 8 logical processors, macOS 27.0.1. The original load, short-reference, hour, placement and GigaAM reference results use the Release executable built from clean, pushed implementation `8c2ed28d50016b2ee061e7607caad1c03169f57f`. The Parakeet meeting measurements below use `e432aa2028f1165ccdefa62aa74654dfab2a49ba`. The power-source snapshots report **AC Power**, so these are observations on AC, not a qualified battery baseline. Every run was a separate process; load and decode checks recorded utility QoS and utility Swift task priority. These bench runs do not measure energy. [Hardware tests](../development/hardware-tests.md) contains every command, input recipe and limitation.

### Meeting accuracy and engine decision

All 57 rebuilt WAV/reference pairs passed their pinned hashes. The source manifest has 11,359 words; Delia's normalization yields 11,651: EN 4,343, ES 3,426 and RU 3,882. The bench retains both counts. The language WERs below pool errors and reference words; the language mean gives EN, ES and RU equal weight. The word mean pools all 11,651 words. The 53 Spanish excerpts are not given 53 times the weight of an English or Russian meeting.

| Variant | English WER | Spanish WER | Russian WER | Mean over languages | Mean over words |
|---|---|---|---|---|---|
| `v3` | 18.42 % (800/4343) | 6.33 % (217/3426) | 17.34 % (673/3882) | 14.03 % | 14.51 % |
| `ultra` | 18.28 % (794/4343) | 5.58 % (191/3426) | 15.92 % (618/3882) | 13.26 % | 13.76 % |

The current GigaAM references use isolated CPython 3.14.5 with sherpa-onnx and sherpa-onnx-core 1.13.8, CPU greedy search and four threads. These September 10 wheels meet the 14-day rule. The two WERs remain unchanged: all chunk hypotheses match the earlier 2.0.1 results. The new reference measurements are indexed separately under their actual implementation SHA in `_prive/gate/evidence.json`; the older 2.0.1 entries keep their original version and SHA. Each decoded all 129 exported Russian chunks (63 and 66), including the two last partial chunks. Swift scored every Russian item; no product GigaAM engine was built.

| Reference | Russian WER | Role |
|---|---|---|
| `gigaam-v3-e2e-rnnt` | 19.40 % (753/3882) | Only comparator for the Russian rule |
| `gigaam-v3-rnnt` | 17.26 % (670/3882) | Informational only; never selects the Russian engine |

Ultra is the accuracy leader by 0.7713 percentage points in the three-language mean, beyond the 0.5-point energy tie threshold. Both variants passed the comparison's English R7, Spanish R10 and word-time R11 accuracy checks at `f6e26336f7fb2101cc9449c23d95ba4ae7645d5c`; their short-reference WERs were reproduced by the bench at `8c2ed28d50016b2ee061e7607caad1c03169f57f`. For Ultra, the Russian comparison is **15.9196 % ≤ 19.3972 % + 2 points = 21.3972 %** and its FLEURS Russian result is **0 % ≤ 12 %**. Both conditions pass for the accuracy-leading Ultra variant.

Both means, Russian operands and original evidence entries remain in the evidence index. The final selection is Ultra for all three languages, with the accepted battery baseline above. No product sherpa engine is built or measured.

These are relative results on public corpus excerpts. AMI references are verbatim, including overlapping speech; the Russian and Spanish references are edited. Russian boundaries were checked using GigaAM alignment, and Spanish includes VoxPopuli training-split material. This set does not establish unbiased unseen-meeting accuracy. Source metadata, licences, reference kinds and per-item scores remain in each meeting artifact and its preserved provenance files.

### Meeting decoding

The Release executable from clean, pushed implementation `e432aa2028f1165ccdefa62aa74654dfab2a49ba` measured both variants on **AC Power**, one process per variant over all 57 items (4,820.2011875 s of audio). Every per-item score, language WER and aggregate mean exactly matches the original `8c2ed28d50016b2ee061e7607caad1c03169f57f` meeting artifacts, as do the input, manifest and speech-configuration hashes. Both runs exited 0, recorded utility QoS and task priority, and produced no stderr diagnostics.

Decode wall and CPU times below cover only the reader-based transcription calls. Text joining, normalization, scoring and JSON conversion are excluded. The older meeting artifacts include scoring in their decode time and remain indexed under their original SHA. These are single-run observations; a quiet otherwise-idle host was not established, so differences from those older timings cannot be attributed solely to the timing boundary.

| Variant | Decode s | Decode CPU s | Real-time factor |
|---|---:|---:|---:|
| `v3` | 36.074 | 41.938 | 133.62× |
| `ultra` | 35.714 | 41.510 | 134.97× |

The new entries in `_prive/gate/evidence.json` retain all per-item and aggregate scores, measured times, input hashes and supporting artifacts. Every filename in this table is relative to `_prive/gate/e432aa2028f1165ccdefa62aa74654dfab2a49ba/`; that SHA is the tested implementation. All previous entries and the existing decision are preserved.

| Entry | Artifact | SHA-256 |
|---|---|---|
| `meetings-v3-e432aa2` | `meetings-v3.json` | `e830d4299876e31e15bcad976f10c94dddb947e4a6901b2838ac229a14747242` |
| `meetings-ultra-e432aa2` | `meetings-ultra.json` | `6c3858dea3be228f81a1c0743a82ba864c5392e731ff3ed71de922f4694b7500` |

The same folder holds the exact commands, Release build log, input/model verification, preserved corpus provenance and configuration, power-source snapshots, stdout, stderr and exit-status files, all indexed with their hashes.

### Load and first-decode readiness

Seconds; cold removes only the bench's own Core ML cache. Cached means a new process with that cache present. The second load and readiness are in the same process.

| Variant | Cache | Load | Ready | Second load | Second ready |
|---|---|---:|---:|---:|---:|
| `v3` | cold | 17.212 | 17.277 | 0.094 | 0.136 |
| `v3` | cached | 0.111 | 0.164 | 0.085 | 0.127 |
| `ultra` | cold | 11.058 | 11.110 | 0.090 | 0.127 |
| `ultra` | cached | 0.112 | 0.158 | 0.087 | 0.125 |

### Hour observations on AC power

Speed, CPU time and memory below were measured on **AC Power**. Each row is the median of three runs for decode time, decode CPU time, speed and peak process footprint; the swap column is the largest after-minus-before change. Footprint is `phys_footprint`, in decimal MB. Swap is system-wide and was already in use; these observations alone do not attribute a change solely to the bench. All raw before/after values are in the artifacts.

| Variant | Audio | Decode s | Decode CPU s | Real-time factor | Peak MB | Largest swap delta, bytes |
|---|---|---:|---:|---:|---:|---:|
| `v3` | en | 28.18 | 33.98 | 127.9× | 215.1 | 0 |
| `v3` | ru | 28.65 | 35.01 | 125.7× | 205.7 | 0 |
| `ultra` | en | 35.19 | 33.68 | 102.4× | 214.5 | 159383552 |
| `ultra` | ru | 34.38 | 35.33 | 104.8× | 202.9 | 325779456 |

The first Ultra English run took 54.95 s and its observed swap delta was +159,383,552 bytes; the next two took 33.98 and 35.19 s. That spread is retained, not discarded as an outlier. The English input is 3,603.5701875 s (57,657,123 samples), the Russian input 3,602.76 s (57,644,160 samples). The under-hour and relative-path refusal commands both exited 1 and produced no final JSON.

### Core ML operation assignment

Both variants gave the same plan with FluidAudio's compute units. This is `MLComputePlan` preferred assignment, not a runtime proof of exclusive ANE execution. No Instruments fallback was needed.

| Model | Assigned | Neural Engine | CPU | GPU | Unassigned |
|---|---:|---:|---:|---:|---:|
| `Decoder.mlmodelc` | 24 | 0.0 % | 100.0 % | 0.0 % | 43 |
| `Encoder.mlmodelc` | 1385 | 99.5 % | 0.5 % | 0.0 % | 2013 |
| `JointDecisionv3.mlmodelc` | 24 | 0.0 % | 100.0 % | 0.0 % | 39 |
| `Preprocessor.mlmodelc` | 51 | 0.0 % | 100.0 % | 0.0 % | 68 |

### Speech bench evidence map

This copies the measurement map from the ignored evidence index. Every filename below is relative to `_prive/gate/8c2ed28d50016b2ee061e7607caad1c03169f57f/`; that full SHA is the tested implementation for every row, not the later documentation commit. The accuracy prerequisites remain under their original SHA above. Existing accuracy entries were preserved without relabelling. Hashes are SHA-256.

| Entry | Artifact | Hash |
|---|---|---|
| `meetings-gigaam-v3-e2e-rnnt-8c2ed28` | `meetings-gigaam-v3-e2e-rnnt.json` | `3d5f6a700dbc5b8be9ee78a1932f8c4722d374296ab29a6e7d08d49fc9ec9544` |
| `meetings-gigaam-v3-rnnt-8c2ed28` | `meetings-gigaam-v3-rnnt.json` | `3bf2a81806ac7e4203c2c9eb3c5f81905fafcc28da4ab5896e5bbf4ee69bedd0` |
| `meetings-ultra-8c2ed28` | `meetings-ultra.json` | `1fe92ab26962b8383192066eea6c0e2cc2ab2c95c397349c3ebf057ce1b31770` |
| `meetings-v3-8c2ed28` | `meetings-v3.json` | `d1536dabd213aa0d1c09e10c47d92010a1722e5b09133e014688152c9e952b2a` |
| `parakeet-ultra-en-hour-run1-8c2ed28` | `parakeet-ultra-en-hour-run1.json` | `85976e13f3a17cb98eb763b87e311b685d86f4a1155f4378520b91cc3df1d9da` |
| `parakeet-ultra-en-hour-run2-8c2ed28` | `parakeet-ultra-en-hour-run2.json` | `42fd637c7f1e65cae5b861a34407a94f5b5ada2fe11f9474805bac7c7c55fd9e` |
| `parakeet-ultra-en-hour-run3-8c2ed28` | `parakeet-ultra-en-hour-run3.json` | `7399e5eb3d3ca8ffa25c9e2a21f21e1e53ee371066d0139b72b9fa830005b26b` |
| `parakeet-ultra-fleurs-es-8c2ed28` | `parakeet-ultra-fleurs-es.json` | `d436271a18f01cd80410eec352a5685c0f90c649b3eec7a77e935f7db101d1e3` |
| `parakeet-ultra-fleurs-ru-8c2ed28` | `parakeet-ultra-fleurs-ru.json` | `e223de9de9efd248c154863658fee8c994a660bf9d0acfe0c94afe2828e19120` |
| `parakeet-ultra-librispeech-6930-75918-8c2ed28` | `parakeet-ultra-librispeech-6930-75918.json` | `3b9d81f59b76a0fb42c544f971282056f7c96ef620f0f32c6f056a1a0f2686bb` |
| `parakeet-ultra-load-cached-8c2ed28` | `parakeet-ultra-load-cached.json` | `21838d909667839bd8a9bf62f08db383826e4bb499e34f094459da9209c4d8d3` |
| `parakeet-ultra-load-cold-8c2ed28` | `parakeet-ultra-load-cold.json` | `b9fee4491330c64837586002c4e93ce573a678f80383bf9c21db515c13bf7f7b` |
| `parakeet-ultra-placement-8c2ed28` | `parakeet-ultra-placement.json` | `119284e2e4143f3e44037fc2ae134f3a813d57fffb02491d21578b0a5739bbe5` |
| `parakeet-ultra-ru-hour-run1-8c2ed28` | `parakeet-ultra-ru-hour-run1.json` | `778ccd0c571c96ae4995def6560ee0c868654f0c17a20ec13b80a64d2026fbbd` |
| `parakeet-ultra-ru-hour-run2-8c2ed28` | `parakeet-ultra-ru-hour-run2.json` | `345a5fdd0e2ce2875c340f0146859dc3e98b1547b7a61f2632e082c1a63c4744` |
| `parakeet-ultra-ru-hour-run3-8c2ed28` | `parakeet-ultra-ru-hour-run3.json` | `8259ae82e5b91b0a0974ab05a0d20cc45075f0abdf8ce3191081e1e95ebad16f` |
| `parakeet-v3-en-hour-run1-8c2ed28` | `parakeet-v3-en-hour-run1.json` | `e5349b34562822f45df0f9f5000baf2514843a0f4e613d5b8dfe04b4a5ffd9fb` |
| `parakeet-v3-en-hour-run2-8c2ed28` | `parakeet-v3-en-hour-run2.json` | `89c70c15c8ea0e2a47707bb32d209a0a2b537340ac7f7b4a3fddf17fd91248ad` |
| `parakeet-v3-en-hour-run3-8c2ed28` | `parakeet-v3-en-hour-run3.json` | `5dc0fd854c8d30a69de2b9c558da3df256f319f469b81d2fb511fae6a820da1a` |
| `parakeet-v3-fleurs-es-8c2ed28` | `parakeet-v3-fleurs-es.json` | `aa5d89c3e204e5373de2fdf75a0cec5a66a50f3ea82058e3e7caca4ca8a542f3` |
| `parakeet-v3-fleurs-ru-8c2ed28` | `parakeet-v3-fleurs-ru.json` | `7f70e750ff07b044cf5616ec0c2619dfecedd1f691b55865d26cccab3c2cf76e` |
| `parakeet-v3-librispeech-6930-75918-8c2ed28` | `parakeet-v3-librispeech-6930-75918.json` | `f73928ceb8359c39717a018d4d2be9028ee3b9dd8d710e73dac4cde227171dc7` |
| `parakeet-v3-load-cached-8c2ed28` | `parakeet-v3-load-cached.json` | `6e2fffef56d48c82625e7766131030aba72964d2abf4fd81c77eb7cade8de0fa` |
| `parakeet-v3-load-cold-8c2ed28` | `parakeet-v3-load-cold.json` | `1b202c669ce848465da71f49f249fc176c14c63340c337fe8e6a686679bfc4d3` |
| `parakeet-v3-placement-8c2ed28` | `parakeet-v3-placement.json` | `ec4d80206a199f239ed69d6f4eaeec0d35e785927061010d3b0e853130619275` |
| `parakeet-v3-ru-hour-run1-8c2ed28` | `parakeet-v3-ru-hour-run1.json` | `61726524a79eb3e57f45ef63d1ae48719a8a76bd7b10f65b04055e2f0c28a106` |
| `parakeet-v3-ru-hour-run2-8c2ed28` | `parakeet-v3-ru-hour-run2.json` | `83cb13c8960e9b24506f59c3a213cf6b6d786376b48e11b96e6283e51931fa81` |
| `parakeet-v3-ru-hour-run3-8c2ed28` | `parakeet-v3-ru-hour-run3.json` | `6dc1a0136dfa0b300bf4f1e83cb7563a1fc23ea5ad6def164fa83c129f8f8050` |

The source/configuration and environment artifacts below share that folder and tested SHA. `meeting-SHA256SUMS` retains every corpus input hash; `russian-jobs.json` retains every exported chunk path, hash, sequence, offset, real length and padding floor. The hypotheses retain model-file hashes and every decoded chunk. Individual JSON measurements also have their stdout logs, and the single-file runs have exit-status files, indexed with hashes. The two runner logs are empty (successful, silent execution).

| Supporting artifact | Hash |
|---|---|
| `hour-inputs.json` | `519e5f6bc17dfd5c6daa871973a72a8ae114d99304621ba9f1ca617578b8a05d` |
| `power-source-before.txt` | `1b1fd00b590dc73faaa338f8bf4ef10b2bba7ed2f06de941af044e04584f30e8` |
| `power-source-after.txt` | `1b1fd00b590dc73faaa338f8bf4ef10b2bba7ed2f06de941af044e04584f30e8` |
| `os.txt` | `4ef10a0fc370704ea84699cf3851e51488598c5f1ab35cb572eb6b96278a8e5c` |
| `hardware.txt` | `42cf48a6192e7195acd99f54b1a2cb440921917a6746c10e7e37ad4935f3c406` |
| `meeting-manifest.json` | `725d5c81f7e345dd4d149137bb0ffc81fb55cfce38db2ed35407b541a0456cbd` |
| `meeting-fetch.sh` | `d1cb0c409a5bd9235e0dc22f2dae63c76a34d3bd733910d0bf3aa5381756432b` |
| `meeting-README.md` | `7577101b1e62ca14c0c4db7a58b5ba87442ca34b9e6245d28eb4b52fa0a0ea5e` |
| `meeting-provenance.json` | `7f4c4c7edfe58431b337fef43d1b3cfff14ec045ec425a775a674f9f0e3d6823` |
| `meeting-alignment.json` | `b54bd0275bc5c1b54fcbfec9fd41494a025aceded8790b5e533113a0197845b0` |
| `meeting-verification.json` | `b0071f8c49b2a5622bc346a36f282b0432d68883fa248e8bac498e8869f8fb5b` |
| `meeting-SHA256SUMS` | `306b93069fca634bfe6f2a151898fd24a395486506c88e8b89faad37c554ee10` |
| `meeting-fetch.txt` | `1386c73ac273d60832bcb05354eada5e4651a57cdb2ad8b21b1f3203c4fa8e7c` |
| `gigaam-rnnt-models.json` | `4ff229fd5c86e460ed7dc9e3b7d0eb361c3a0387340c799a3e00805c10282b1d` |
| `gigaam-venv.txt` | `87dd98ff2cd52850f26693652b971886f53f314a7b4cec460a094b6f8367d789` |
| `gigaam-python.txt` | `812e42b516c1a4d3631c02faa25b73ed59a0d8e57b97e1aeca336ac8edc67aee` |
| `russian-jobs.json` | `1b328c2d03c81107dacd7317236fd3274e8f302b9b5dbddf1c699c7d989442af` |
| `russian-chunks.json` | `b96625f770cd78abdba15c09f280977f88800a6e65d5bc564e354a4f6e09e8d1` |
| `gigaam-v3-e2e-rnnt-hypotheses.json` | `b7176526ee833a6db6e596b7cad2e9c4f89edf51afd2cc627c5e1975d3d6c0bf` |
| `gigaam-v3-rnnt-hypotheses.json` | `2366f24df66c5a81f5ad42c7f56de075785923ef9e9b963f1b532c4e7419eea9` |
| `refused-hour.txt` | `40ee6e993110c0894afd94a1872d1e5e477e8d8b827e7504ecad5df7d0857faa` |
| `refused-relative.txt` | `4a5d7073643d4d10ffeb56c5319da1e7db9ec105cf9862d82076b1e4139960ec` |
| `refused.exit-status.txt` | `6360c490c64f6624867db980bf619f0586381af54445098d47c4c2ee871a6455` |

| Shared input | Hash |
|---|---|
| `shared/config/models-mac.json` | `846e2fd433b6c4162a7f7740c942413e00c459c37adb6a5d7a2f894b39757955` |
| `shared/config/models.json` | `3134fa9c2e2bb5a306e05f2ed8a4a66c84c45018aa6adb94731cadca958b00d8` |
| `shared/config/speech.json` | `1b6b229056d2f25161eb29f1be4c2fbeb3eb6e53c1929c516022af9afa2da895` |
| `shared/config/gigaam-reference-requirements.txt` | `e3816160add0a358db67d72516ff1c06c0970048cfbecacbe93cccb5d35fac5e` |

The informational rnnt pin comes from [the sherpa-onnx conversion](https://huggingface.co/csukuangfj/sherpa-onnx-nemo-transducer-giga-am-v3-russian-2025-12-16/tree/0424d62637b37d8b7b1eb0f75a04d78dec55fdcc), revision `0424d62637b37d8b7b1eb0f75a04d78dec55fdcc`. Its URLs, sizes and hashes are preserved in the private manifest and the reproducible hardware recipe; the Windows manifest is unchanged.

## Diarizer qualification

The Mac diarizer is accepted, and the app's runs use it. It is `SherpaDiarizationEngine` in `apps/mac/Packages/DeliaKit/Sources/DeliaSpeech/SherpaDiarization.swift`: sherpa-onnx 2.0.1's offline diarizer, pyannote segmentation 3.0 (int8) with the CAM++ embedding, the two files of the Windows diarizer (`diarizer-pyannote3-campplus` in `shared/config/models-mac.json`), on the CPU through the C API of the statically linked `SherpaDiarizationC` ([Build](../operations/build.md)). It runs with 4 threads, cluster distance 0.9 and no speaker count, takes a 192-dimensional CAM++ print of each turn of at least 1.5 s with a second extractor, and joins parts at link similarity 0.5, all from `shared/config/transcription-mac.json` ([Shared configuration](../architecture/configuration.md#mac-transcription-defaults)), whose print fingerprint is derived from the model hashes, the sherpa-onnx version and the print settings ([Voice prints](../specs/voice-prints.md)). sherpa-onnx ends the process on a model file it cannot parse, with an uncaught onnxruntime exception, so the adapter checks both files' sizes and SHA-256 against the manifest before any sherpa-onnx call; with the files in place it writes nothing to standard output or error.

Its acceptance gates are the opt-in hardware tests `sherpaDiarizerKeepsThePeopleOfMeetingsApart` and `sherpaDiarizerJoinsTheSameVoiceAcrossParts` ([Hardware tests](../development/hardware-tests.md)), with the values of `diarizerGates` in `shared/config/transcription-mac.json`, which the evidence check reads too: `two-voices.wav` exactly 2 persons and 90 % right; `ami-es2004a.wav`, the held-out AMI EN2005a excerpt and the real boundary meeting AMI TS3003b, at least 4 people each, 4 or 5 persons and 80 % right; the 60 s cross-part composite 85 % of the English speech right, each English reader one person and not a moment of Russian speech in an English person; and the test process's peak footprint and swap growth with only the diarizer loaded.

Measured with sherpa-onnx 2.0.1 on 2026-11-11 at the tested commit `b643ba7e13398b6cf2c4a38ff9004f893bf33663`, on an Apple M3 (4 performance and 4 efficiency cores), 16 GiB, macOS 27.2, on AC power, the diarizer is **accepted**, and `diarizerAccepted` in `shared/config/transcription-mac.json` is true: every attribution gate passes, the boundary meeting's at 92.79 %, and every person-count gate but one. On the 2,210 s TS3003b it finds 7 persons for 4 people, 3 extra persons holding 5 to 11 s each; that miss is accepted as a known limitation, not a pass. Link similarity 0.5 and the fingerprint `cfd73b0e…f82c` were fixed in that commit before any run; the boundary meeting ran last, in the `boundary` qualification mode, and EN2005a in the `held-out` mode. sherpa-onnx 2.0.0, measured the same way on 2026-11-07 at `fb8476e2d8fef78858a3ff6a81d8b1f4992dc884`, and 1.13.8 at `ab14c7acbe32d240bfddaa13c439bc14de888a41`, gave byte-identical turns and scores on every recording and link similarity; the four run files of 2.0.1 are identical to 2.0.0's. The print fingerprint changed with the version, from `64f52456…28ae` to `cfd73b0e…f82c`; no other setting changed. Each recording is scored on the 10 ms grid, raw (no fragment merge) and merged (as the runner diarizes); the gates hold for the merged, and the overlap columns are the merged ones:

| Recording | Raw persons / right | Merged persons / right | Mixed persons | Missed / false speech | Overlap found / true; false overlap | Gate |
|---|---:|---:|---:|---:|---:|---|
| `two-voices.wav` (2 speakers, 53 s) | 2 / 94.987 % | 2 / 94.987 % | 0 | 2.60 / 0.00 s | 0 / 0 s; 0 s | pass |
| `ami-es2004a.wav` (4 speakers, 150 s) | 6 / 83.517 % | 4 / 82.581 % | 1 | 12.00 / 1.84 s | 11.85 / 18.40 s; 11.50 s | pass |
| AMI EN2005a, held out (4 speakers, 789.36 s) | 7 / 97.841 % | 5 / 97.841 % | 2 | 9.22 / 0.09 s | 49.66 / 65.10 s; 8.38 s | pass |
| AMI TS3003b, boundary (4 speakers, 2,210.304 s, two parts) | 21 / 92.296 % | 7 / 92.790 % | 0 | 101.00 / 75.38 s | 34.80 / 150.79 s; 5.92 s | attribution passes; count missed, 7 persons, an accepted limitation |

On the cross-part composite (197.24 s in 60 s parts), every link similarity from .20 to .70 gave the same result: readers 6930 and 1320 one person each, 86.611 % of the 151.00 s of English speech on its reader's person, no Russian speech in an English person, and five persons, the other three the Russian readers'. It passes. In TS3003b, four persons hold 774.77, 606.34, 285.46 and 170.35 s, each mostly one speaker. The three others hold 10.73 s (four turns) and 6.63 s (four turns) in the first part and 5.26 s (one turn) in the second, over a stretch with no annotated speech; each has a turn of at least 3 s, so the fragment merge keeps it as a voice of its own ([Voice prints](../specs/voice-prints.md) R2). Every other voice of the second part joined a person of the first. The 80 % attribution holds; the count of four or five does not, and the meeting gate test still fails on it, since the gate itself is unchanged. The acceptance covers this miss as a known limitation: a long meeting can show a few extra persons holding seconds each.

| Run | Peak footprint | Maximum resident set | Wall / user CPU |
|---|---:|---:|---:|
| Smoke (`two-voices.wav`, `ami-es2004a.wav`) | 234,308,712 bytes | 383,139,840 bytes | 16.30 / 59.15 s |
| Composite, six link similarities | 336,217,264 bytes | 453,574,656 bytes | 152.43 / 438.07 s |
| Meeting gates with EN2005a | 434,914,480 bytes | 468,434,944 bytes | 137.11 / 525.41 s |
| Meeting gates with TS3003b (an 1,800 s part) | 854,296,040 bytes | 704,266,240 bytes | 671.23 / 1,920.88 s |

Each run is its own test process under `/usr/bin/time -l` ([Hardware tests](../development/hardware-tests.md#mac-diarizer-gate-recordings)); only the diarizer loads in it, as `ModelAdmission` admits the diarizer only alone. The footprints include the test's own copy of the whole recording, 141,459,456 bytes for TS3003b, which a runner reading parts does not hold. Swap in use stayed at 0 MiB before and after every run; other agents' work shared the Mac during the 2.0.1 runs, so their wall times are longer than 2.0.0's. No 8 GB Mac has been measured, so an 8 GB Mac is not qualified.

The ignored folder `_prive/diarizer-2.0.1/` holds the 2.0.1 runs at `b643ba7e13398b6cf2c4a38ff9004f893bf33663`: each run's output and scores, its transcript and the runner script. `_prive/transcription/fb8476e2d8fef78858a3ff6a81d8b1f4992dc884/` holds the 2.0.0 runs, with `index.json` (SHA-256 `c9de1e673eb31e62328d375cc537f2b0df1b5d168cb71da1b3734009fdad362e`), and `_prive/transcription/ab14c7acbe32d240bfddaa13c439bc14de888a41/` the 1.13.8 runs. The score files are the same bytes in all three; the 2.0.1 folder's other files:

| Artifact | SHA-256 |
|---|---|
| `held-out.json` (two-voices, ES2004a, EN2005a) | `e74f95a8efe710b9d941b5935ccfdbfefb1ba1fb104ac59ecb877811d75a3754` |
| `boundary.json` (two-voices, ES2004a, TS3003b) | `ee3c588f919ebd50a05642c9625c24c93a445b06d75707ca2fdffa567b4bb42f` |
| `composite.json` | `7d8bc460e650ca1c8480fcba02e248ce9d4eb68a73571c25365ce471b07c2edc` |
| `smoke.json` | `d6f354814a62c5611cf1027e7dfd37459dfda2fd65ab6299add22f2b1fe1bf66` |
| `boundary-run.txt` (2.0.1) | `27234de0c9cb0615d62f16fe1c4a7920a5880e47db4e0eabb788a5c96fdba485` |
| `held-out-run.txt` (2.0.1) | `c11b7b309af0339772e8e84cf8a9ea6e4e11ee46eb806b3031574006f0533dab` |
| `composite-run.txt` (2.0.1) | `9f0fbededecb02724b452066ca7b9b8d2317cf4b0f0be6509f46de673b98bdbd` |
| `smoke-run.txt` (2.0.1) | `23eb088ccd9c4b18535ed0419fb6bd1b357b6ece4182efd9924753b0b79366d2` |

### The rejected FluidAudio diarizer

FluidAudio 0.18.2's offline diarizer (pyannote segmentation, a 256-dimensional WeSpeaker embedding, PLDA and VBx clustering on Core ML) was measured once, with a bounded settings search, and is **rejected**. `apps/mac/Packages/DeliaKit/Sources/DeliaFluidDiarizer/FluidDiarization.swift` keeps its adapter for diagnosis only, in its own target that only the speech tests link: no manifest row installs its models, nothing in the app or a pipeline calls it, the app's Xcode build, which enables no trait of a remote package, never compiles FluidAudio's diarizer, and it loads the files with `MLModel` directly, never through FluidAudio's downloader. Delia distributes none of these model files, so `NOTICE.md` lists none of them. FluidAudio's offline diarizer writes timing lines (`[Profiling] …`, counts and milliseconds only) to standard error, which its logger setting does not silence. Its warm-up ignores FBank and embedding failures, so the adapter's load runs one prediction of each itself and fails on an error or an empty or nonfinite output.

The models are the snapshot of `FluidInference/speaker-diarization-coreml` at revision `7eab74f3463c736418d0eb10296261ae581146c9` (2026-10-12): 21 files, 21,599,417 bytes, the `Segmentation`, `FBank` (CPU only), `Embedding` and `PldaRho` Core ML models and `plda-parameters.json`. The search ran FluidAudio's defaults (threshold .60, Fa .07, Fb .80, segmentation step .20, embedding minimum 1.00 s) and every combination of threshold .30/.15, Fa .04/.12, Fb .30/.80, step .10/.20 and embedding minimum .40/1.00 s: 33 configurations, batch sizes 8, overlapping turns kept and no speaker count given. Each ran on `two-voices.wav`, `ami-es2004a.wav` and the held-out AMI EN2005a excerpt (789.36 s, four speakers, the AMI annotations moved by 68.33 s), scored on the Windows 10 ms grid with the best one-to-one mapping on single-speaker speech, before and after the fragment merge ([Voice prints](../specs/voice-prints.md) R2). The prints are the WeSpeaker `embedSpans` output of each turn's first 10 s.

Configuration 25 (threshold .15, Fa .12, Fb .30, step .10, embedding minimum .40 s) was the best for short meetings:

| Reference | Raw people / correct | Merged people / correct | Mixed people | Overlap kept / true |
|---|---:|---:|---:|---:|
| `two-voices.wav` (2 speakers) | 2 / 95.277 % | 2 / 95.277 % | 0 | 0 / 0 s |
| `ami-es2004a.wav` (4 speakers) | 4 / 81.914 % | 4 / 81.914 % | 2 | 9.17 / 18.40 s |
| EN2005a, held out (4 speakers) | 6 / 80.320 % | 5 / 80.335 % | 0 | 41.01 / 65.10 s merged; 42.48 s raw |

Across parts ([Voice prints](../specs/voice-prints.md) R6), the Windows cross-part recording cut into 60 s parts (197.24 s, four parts) put 95.409 % of the English speech on the right person, with one person per English reader at every link similarity from .20 to .70; the peak footprint was 471,597,800 bytes. The rejection comes from a real long meeting: AMI TS3003b, 2,210.304 s in two parts of at most 1,800 s, with four speakers, gave six people at link similarity .20 and .30 and seven from .40 to .70, with 82.859 % correct and 33.77 of 150.79 s of overlap kept. No link similarity gives four. Its peak footprint, 740,738,008 bytes on a 16 GiB Mac, does not show that an 8 GB Mac can run it.

These are drafting measurements from 2026-11-05 on an Apple M3, 16 GiB, macOS 27.0.1, made with a probe over the same calls from a scratch copy of the repository that was not a git checkout, so no tested SHA exists and they are not an acceptance. The opt-in hardware test `fluidDiagnosticDiarizerTellsTheShortReferencesApart` ([Hardware tests](../development/hardware-tests.md)) runs the committed adapter with configuration 25 and finds the same 2 and 4 people on `two-voices.wav` and `ami-es2004a.wav`, with finite 256-dimensional prints. The ignored folder `_prive/transcription/drafting-fluid-diarizer/` holds every configuration's turns and scores, the held-out annotations, the cross-part and TS3003b outputs and truths, the scoring scripts and probe sources, the local model hashes and that adapter run; its `index.json` (SHA-256 `ecf1f28421ab1cf9b84352ac54993cf6233199d9cc5c936a6231f09026642ee0`) lists the hash of each file.

| Artifact | SHA-256 |
|---|---|
| `sweep/sweep-grid-scores.json` | `1a79931779844d4cbe79eefcd93fde819bfa398e5e6fbd3ed2848cd3fa3b0d59` |
| `sweep/sweep-scores.json` (exact-interval diagnostics) | `e2ad1b50fa22437fccd17e620eff84548740f20f2ffab51ace46538c656f5192` |
| `held-out/en-ami-en2005a.json` | `75b62d1077a64b8be7b92f90eaf538cdfbf57fd4526c18c909d35bd1242b203f` |
| `held-out/en-ami-en2005a.wav` | `e083b86cfb82a856f602f09b051aedbcbf1d97e15ca5a8b4dc56a2937ea8499e` |
| `composite/composite-scores.json` | `238e61729af0e2f2be563ef7716a627c01af26729b328e030dafa75a65d6b133` |
| `composite/composite-memory.json` | `6f5c862c0ec767a3648aef233ba3b81ac02675913754980c0e5b6ce5dc7550e3` |
| `boundary/boundary-scores.json` | `63740dcaf7a8a6c799b1381d0c209cdffea911efa00a21c5436b99a9a95beaf1` |
| `boundary/boundary-memory.json` | `e267d360aad22b31adb26b580174b7b59d3e585cd3042429c93e879fc0322210` |
| `boundary/boundary-truth.json` | `2e72eb3a1dfd7938ce318bcb31e2b9f83805e2628ece49356ba0d47bc35e6177` |
| `boundary/ts3003b-full.wav` | `0c94f3a09ab747caa7714efe8852f5ff37d36cf272b75709344991df1aa266ca` |
| `model-snapshot.sha256` | `b8f96ae1dcf2fa1f5cfd690eee9f95d2f4c760df2ec2b90add7214d1383218af` |

## Live transcript measurements

The live path on meeting files, measured by `liveFileReplayLatency` and its pair `afterStopFileDecodeOfTheLiveReplay` ([Hardware tests](../development/hardware-tests.md)) at `e44d8f15d719f09499ac049c680b9310350fb525` from a release test build (`-c release -Xswiftc -enable-testing`). The machine was an Apple M3 with 16 GB on macOS 27.0.1, with the installed `parakeet-ultra-coreml` set and the checked-in live settings. A live view is held visible throughout, so these are steady-state figures, not catch-up after a view opens. The computer's sound is the same file 0.5 s later, and every publication is saved with `NoteStore.replaceLive`. A word's latency runs from the moment its last audio was fed to its first publication. Percentiles are nearest-rank over every published word. Live WER counts every insertion, deletion and substitution against the file's reference, after Delia's normalization. The inputs are the meeting set's EN2005a, EN2004a and the Spanish and Russian items, each language's items joined in one file ([Hardware tests](../development/hardware-tests.md#mac-live-replay-inputs)). Load and warm-up together, timed apart, took 0.21 to 0.51 s with the compiled model already cached.

| Input | Recording s | Word p50, mic / system s | Word p95 | Maximum | Words | Live WER, mic / system | Decodes (blank recoveries) | Unrecovered blank s | Replay CPU s (per recording hour) |
|---|---:|---|---|---|---|---|---|---|---|
| EN2005a, run 1 | 791.9 | 2.622 / 2.630 | 5.352 / 5.367 | 6.207 / 6.175 | 1764 / 1762 | 18.27 / 18.32 % (368 / 369 of 2014) | 306 (2) | 4.02 / 4.13 | 42.65 (193.9) |
| EN2005a, run 2 | 791.9 | 2.624 / 2.632 | 5.333 / 5.334 | 6.090 / 6.184 | 1764 / 1762 | 18.27 / 18.32 % (368 / 369 of 2014) | 306 (2) | 4.02 / 4.13 | 36.47 (165.8) |
| EN2005a, run 4 | 791.9 | 2.649 / 2.646 | 5.382 / 5.397 | 6.135 / 6.159 | 1764 / 1762 | 18.27 / 18.32 % (368 / 369 of 2014) | 306 (2) | 4.02 / 4.13 | 39.68 (180.4) |
| EN2004a | 723.8 | 2.627 / 2.604 | 5.463 / 5.403 | 6.387 / 6.283 | 1900 / 1900 | 19.41 / 19.15 % (452 / 446 of 2329) | 277 (0) | 0.00 / 0.00 | 28.57 (142.1) |
| Spanish set | 1265.9 | 2.918 / 2.926 | 5.697 / 5.700 | 6.369 / 6.355 | 3454 / 3457 | 8.67 / 8.67 % (297 / 297 of 3426) | 448 (0) | 0.00 / 0.00 | 77.25 (219.7) |
| Russian set | 2103.6 | 2.959 / 2.951 | 5.702 / 5.691 | 6.285 / 6.325 | 4046 / 4049 | 19.60 / 19.63 % (761 / 762 of 3882) | 722 (0) | 0.00 / 0.00 | 131.11 (224.4) |

Every source's p95 is at or under the 6 s gate (`live.maximumLatencySeconds`). Every run held at most the 30 s buffer and reported no gap, and no successful window overlapped another. API input, including padding and recovery silence, is 0.962 to 1.003 of the two timelines; silence skipped without a decode explains values below 1. EN2005a's reference-matched diagnostics, against 1,921 AMI word times: run 1: coverage 81.73 / 81.68 %, 351 / 352 unmatched, matched p95 5.353 / 5.352 s; run 2: coverage 81.73 / 81.68 %, 351 / 352 unmatched, matched p95 5.323 / 5.328 s; run 4: coverage 81.73 / 81.68 %, 351 / 352 unmatched, matched p95 5.360 / 5.381 s. Live WER is not offline WER: the meeting set's offline Ultra WERs are 18.28 % (both English meetings), 5.58 % and 15.92 % ([Meeting accuracy](#meeting-accuracy-and-engine-decision)).

EN2005a run 3 is excluded. The Mac slept with its lid closed during it, so it took 984.9 s of wall time for 791.9 s of audio. Its buffer overran by 556.2 / 586.0 s, reported as gaps, and its latencies say nothing about the live path. Its after-Stop pair ran during the wake and is excluded too. Run 4 replaced it, with `caffeinate -i` holding off idle sleep.

The after-Stop pair decodes both timelines of the same file with the speech settings' chunk plan at `.utility`, after one load and warm-up:

| Input | Chunks with sound | Decode wall s | Decode CPU s (per recording hour) |
|---|---|---|---|
| EN2005a, run 1 | 146 | 17.92 | 13.27 (60.3) |
| EN2005a, run 2 | 146 | 9.10 | 9.87 (44.9) |
| EN2005a, run 4 | 146 | 28.41 | 15.93 (72.4) |
| EN2004a | 128 | 10.69 | 11.42 (56.8) |
| Spanish set | 236 | 16.34 | 19.65 (55.9) |
| Russian set | 374 | 47.08 | 41.22 (70.5) |

Live decoding costs 2.5 to 3.9 times the after-Stop decode's CPU per recording hour of the same input. Each short window is a full fixed-shape encoder pass, and every publication saves the note.

Energy was sampled outside the process with the unprivileged IOReport/AppleCLPC CPU, GPU and Neural Engine aggregate. Each run's 60 s baseline, taken just before it, was subtracted, and the result was divided by the recording time: Wh per recording hour, numerically the average added watts. The whole process is included, launch, load and warm-up too. The Mac was in use by its owner while these ran and moved between AC and battery, so the baselines ranged widely. Negative values mean the baseline was busier than the run. These estimates are not process-attributed, not a power pass and not the owner's powermetrics or battery qualification.

| Run | Power at start | Baseline CPU W | Net Wh per recording hour | CPU + ANE | Raw |
|---|---|---|---|---|---|
| EN2005a, run 1, live | AC | 3.16 | 0.588 | 0.587 | 3.814 |
| EN2005a, run 2, live | Battery | 3.81 | 0.972 | 0.980 | 4.853 |
| EN2005a, run 4, live | AC | 8.69 | -2.982 | -3.029 | 5.863 |
| EN2004a, live | AC | 10.29 | -0.576 | -0.650 | 9.801 |
| Spanish set, live | AC | 11.86 | -9.851 | -9.727 | 2.247 |
| Russian set, live | AC | 1.45 | 1.838 | 1.782 | 3.330 |
| EN2005a, run 1, after Stop | Battery | 10.77 | 0.166 | 0.166 | 0.495 |
| EN2005a, run 2, after Stop | AC | 5.66 | 0.007 | 0.015 | 0.138 |
| EN2005a, run 4, after Stop | AC | 9.23 | 0.329 | 0.325 | 0.736 |
| EN2004a, after Stop | AC | 5.05 | 0.136 | 0.136 | 0.253 |
| Spanish set, after Stop | AC | 0.90 | 0.112 | 0.112 | 0.129 |
| Russian set, after Stop | AC | 8.88 | 0.129 | 0.129 | 0.360 |

## System transcription measurements

The assembled path measured by `delia-transcription-bench` and the opt-in tests of [Hardware tests](../development/hardware-tests.md#mac-transcription-bench) at `4f5e8a146d1ca34cc4322bc06bf3b6e06d815584`, on 2026-11-08. The machine was an Apple M3 (Mac15,3) with 16 GB on macOS 27.0.1 (26A434), on AC power with the battery full, the lid open and the display on. It was not quiet: other measurement and build work ran beside it, with a 1-minute load average of 9.2 to 92.6, mean 38.4 (`_prive/transcription/<SHA>/logs/host-load.log`), so wall times are upper bounds and CPU seconds are this process's own. The models were Parakeet Ultra (`parakeet-ultra-coreml`) with its compiled Core ML cache present, and the accepted sherpa-onnx 2.0.0 pyannote and CAM++ diarizer. The hour inputs are `english-hour.wav` and `russian-hour.wav` ([Rebuild the hour inputs](../development/hardware-tests.md#rebuild-the-hour-inputs)), each given as both sources: a reproducible workload, not an echo-free meeting. No energy figure comes from these runs.

| Measurement | Result |
|---|---|
| `modelHostHTTPSThroughDeliaNet` | Pass: one 243-byte pinned file through DeliaNet, its SHA-256 verified, in 0.54 s. |
| `liveViewCatchUpFirstLine`, 12 trials, measured at `03681ef357943b7f6eaf89f6099c15980505d36b` (1-minute load average 10.5 to 11.6) | Pass. Visibility to the first durable line: p50 0.169 s, p95 0.261 s; to both sources' first lines: p50 0.233 s, p95 0.404 s. Each source published after its first successful decode, with no timer wake before it and nothing after the view hid. |
| Catch-up cases, measured at `03681ef` | All pass. Silent tail: 16 reads, no decode, no publication. Missing tail: both sources' first lines 6.42 s after the view opened on no audio, with speech starting then. Blank tail: 4 decodes, 192,000 samples reported blank, no publication. Consumed tail: no decode or publication on reopening. Immediate reopen: 1 load, both sources published. Visible view after its catch-up, reading `librispeech-6930-75918.wav` in real time: all 126 reference words published on each source, each scored by its first durable publication that the transcript model then showed; 95th percentile with omissions 5.519 s (microphone) and 5.584 s (system), maximum 5.974 and 6.039 s. |
| `live-file`, `librispeech-6930-75918.wav` as both sources, in real time | Pass. Every one of the 126 reference words matched on each source; their 95th percentile with omissions counted: 5.616 s (microphone) and 5.687 s (system), within 6 s. No sample dropped, no blank left. Each word counted once saved by the store and shown by the transcript model. |
| `liveHiddenRecordingHour`, an accelerated 3,600 s pair | Pass, call counts only. Both arms loaded and warmed once in setup. The hidden arm made no live load, decode, read, timer wake or publication. Both arms wrote identical WAVs of 57,600,000 samples per source, with a 30 s tail. |
| `transcriptionQuietAfterCompletion` | Pass: in the 600 s after its run, the bench made 2 wakeups and used 0.0008 CPU s, with no model held (limits 30 and 0.05 s). |
| English hour, `file-run` | Ready, both complete sources kept. Admission to the durable ready save 1,237.8 s: ASR 144.0 s, then the diarizer 1,093.2 s; sweep 2 ms. 3,179 CPU s, peak footprint 0.82 GB before the memory fix. 704 decodes, all utility. 9 people with prints. |
| Russian hour, `file-run` | Ready, both sources kept. Admission to ready 1,085.1 s: ASR 152.6 s, diarizer 932.1 s. 2,488 CPU s, peak footprint 0.90 GB before the memory fix. 656 decodes, all utility. |
| Two-hour `scale` | Ready, both 7,200 s sources kept. Admission to ready 981.6 s: ASR 117.6 s, diarizer 862.6 s. 3,060 CPU s, peak footprint 1.07 GB before the memory fix. |
| Two-hour data-to-model open, a fresh process | Pass (target 1 s). The transcribed note (190 lines, 130 KB): first open 0.0084 s, then 0.006 to 0.007 s. The dense note (14,400 lines, 1.40 MB): first open 0.218 s, then 0.169 to 0.182 s. The OS file cache was not purged. |
| `progress-saves` (a diagnostic, its own process) | The English hour's 711 whole-note saves: 20.95 s, 9.54 CPU s, 52.4 MB written to a 70 KB note. The Russian hour's 663: 14.72 s, 11.38 CPU s, 73.3 MB to a 108 KB note. |
| `launch`, 3 runs | 16.85, 9.42 and 1.78 s; 1.19 to 1.33 CPU s; peak footprint 674 to 676 MB. Re-hashing Parakeet's 632 MB took 9.46, 6.55 and 0.78 s, as the file cache refilled under the other work; its load 6.08, 0.88 and 0.44 s. The diarizer's 29.8 MB took 0.02 to 0.13 s, and its load 0.53 to 1.86 s. |
| capture's `tenThousandHeadersAndOneTwoHourNote` (Debug) | Pass: 10,000 headers listed in 0.916 s, the two-hour note read in 0.584 s. |

Not run here, each the owner's ([Hardware tests](../development/hardware-tests.md)): `liveBothSourcesLatency` and `stopWhileLiveLoadsKeepsCutoff`, because the microphone gives the processes of the measuring session only digital silence (a live capture there writes `not-run`, `microphone-silent`); the app's `-DeliaTranscriptionCheck`, which needs the Debug app's own permissions; and the battery energy of `transcription-energy.sh` (`english`, `russian`, `capture`, `hidden`), which needs the owner's `sudo` on battery. Two-source live latency on the real devices, Stop through the controller to durable ready, the app's quiet and every energy figure are therefore not measured. 8 GB residency and macOS 26 are not measured either.

The two-hour opens of 0.0099 s (transcribed) and 0.234 s (dense) recorded at `4f53494ae11b39fc54c3d78b4cba6d9809a2d463` were measured in the process that had just run and saved those notes, so they were warm; the fresh-process opens above supersede them. Its "Stop-to-ready" times began at admission: they are the admission-to-ready times of a file-run, and click to ready is the controller's measurement.

The peak footprints in this table were measured at that SHA, where each long run still held its peak at the end, before the WAV reader, the note codec and the model hash freed each block at once; [Memory of a long run](#memory-of-a-long-run) has the current figures.

## Memory of a long run

The WAV reader (`apps/mac/Packages/DeliaKit/Sources/DeliaAudio/Wav.swift`), the note codec (`apps/mac/Packages/DeliaKit/Sources/DeliaStore/NoteCodec.swift`) and the model hash (`apps/mac/Packages/DeliaKit/Sources/DeliaNet/ModelDownloader.swift`) free each block they read and each JSON object they parse in their own autorelease pool. A Swift concurrency thread drains its pool only when it runs out of queued work, so without that pool a loop of Foundation reads keeps every block until the task ends: planning a run reads the whole recording, and the launch hashes every model file. A run therefore holds the part it is reading and the diarizer's working memory: sherpa-onnx's pyannote and CAM++ state for one part of at most `diarization.partSeconds`, and, at the end of each part, its clustering's pairwise distances, which grow with the square of the part's length ([Recording and transcription](../specs/recording.md) R33). The peak is that of one part, whatever the recording's length. The decoder pool lets the engine go before diarization and the diarizer destroys its native handles after each part, so no model stays loaded after a run.

What the footprint can still show after a run is memory already freed that libmalloc keeps, in its large-allocation cache and empty small regions. The system takes it back by itself, within seconds to minutes, or at once under memory pressure. On macOS 27.0.1 `malloc_zone_pressure_relief(nil, 0)` does not get it back sooner: called after a run's last save it left the English hour at 516 MB, and in a test program it returns 0 bytes for freed large blocks, so the app does not call it. The `MallocLargeCache=0` environment setting, read at launch, stops libmalloc from keeping freed large blocks in that test program; the app does not set it.

Measured with `delia-transcription-bench file-run`, `scale` and `launch` built in Release with `-DDELIA_MEASUREMENTS`, on the English hour (`english-hour.wav`, SHA-256 `56ee4802…afd6`), its 7,200 s `scale` copy and the Russian hour (`russian-hour.wav`, `8291907b…`), each as both sources, on an Apple M3, 16 GiB, macOS 27.0.1, on AC power, with the host loaded by other builds (1-minute load average 10 to 83). The English hour and the 2 h copy ran at `801b756ad2404ab14da9e02435c451cad792b3c8`; the Russian hour and the English hour's second run at `817306e819eb5d2241c422214b23c472b0e6f213`, which differs only by that relief call. `phys_footprint` was sampled every 2 s from outside the process, and each run was held at its end for `vmmap --summary`, `heap` and `leaks`. Wall times are upper bounds.

| Point | English hour | English hour, with the relief call | Russian hour, with the relief call | 2 h copy |
|---|---:|---:|---:|---:|
| Transcribing, engine loaded | 30 to 47 MB | 48 to 69 MB | 40 to 50 MB | 44 to 51 MB |
| Diarizing | 304 to 539 MB | 305 to 551 MB | 237 to 652 MB | 237 to 584 MB |
| Peak, at the end of a part (its clustering) | 569 MB | 551 MB | 662 MB | 594 MB |
| Right after the ready save | 569 MB | 516 MB | 657 MB | 58 MB |
| Still allocated at the end (`vmmap`, `heap`) | 16.0 MB | 16.8 MB | 16.4 MB | 21.6 MB |
| About 60 s after the ready save | 420 to 440 MB | 209 MB | 496 MB | 76 to 79 MB |
| After `memory_pressure -l warn` reached the warn level | 51 MB | not run | not run | not run |

The English hour took 899.5 s from admission to the ready save (130.5 s transcribing, 768.7 s diarizing) and 2,031 CPU s, with 704 decodes, 9,707 words, 95 lines and 9 people; the Russian hour 1,380.0 s and 3,544 CPU s, with 656 decodes, 5,849 words, 9 people and 8 prints; the 2 h copy 1,452.1 s and 3,773 CPU s, with 1,406 decodes and 19,397 words: the counts measured at `4f53494`. The launch check (`launch`: both sets hashed again, then loaded) peaked at 146 MB.

## System-stage decision

The Mac transcription system stage is **provisionally accepted**. Every gate an agent can run passed. The gates that need the owner's hands, devices, `sudo` or another Mac were not run; they are owner-pending, never passes, and their results will update this decision: when they all pass it becomes accepted, and a failure rejects it. No UI acceptance and no Windows acceptance is claimed here, and capture's own hardware acceptance stays the owner's gate ([Capture acceptance](#capture-acceptance)).

The decision covers the implementation at `03681ef357943b7f6eaf89f6099c15980505d36b`: Parakeet Ultra (`parakeet-ultra-coreml`) for every language, Russian included, and the accepted sherpa-onnx 2.0.0 pyannote and CAM++ diarizer with the print fingerprint `64f52456…28ae`. The app now links sherpa-onnx 2.0.1 instead, whose diarizer gate runs are byte-identical to 2.0.0's and whose print fingerprint is `cfd73b0e…f82c` ([Diarizer qualification](#diarizer-qualification)); the index below still records the 2.0.0 implementation it was sealed for. Its index is `_prive/transcription/evidence.json` (SHA-256 `7983a6a4639d7319b93c17367131e71ddffc239af3ce790a388c2654b0f34556`), checked by `python3 tools/delia.py evidence _prive/transcription/evidence.json` ([The delia.py tool](../development/tools.md)), which prints `provisional`, the accepted limitation `real-boundary speaker-count` and the nine owner-pending workloads, and exits 1 until they pass. Every row has the model fingerprint `3fb04360…4ba7`, the one the bench records, and every artifact's SHA-256. The model releases were checked on 2026-11-08: the Parakeet Ultra revision was published 2026-09-24, the pyannote segmentation revision 2024-10-08, the CAM++ revision 2024-10-14 and sherpa-onnx 2.0.0 2026-10-23, all stable and at least 14 days old; FluidAudio 0.18.2 (2026-11-01) is the owner's authorized exception. A row measured at an older commit counts only through its written reason:

| Measured at | Workloads | Why it holds for `03681ef` |
|---|---|---|
| `fb8476e` | two-voices, ES2004a, EN2005a held out, TS3003b boundary, cross-part composite | The sherpa adapter, its gate test, `sherpa-diarizer-mac.json`, the model rows and the diarization settings are unchanged; the diarizer interface moved file unchanged, and `transcription-mac.json` changed only `diarizerAccepted`, by the acceptance, and the live measurement keys. |
| `4f5e8a1` | HTTPS, `live-file`, hidden hour, quiet, English and Russian hours, the 2 h run and open, the 10,000-note listing | Since then, outside the docs and the evidence tool, only the per-block autorelease pools of the WAV reader, the note codec and the model hash changed in the product, and in the bench its own loops, a cleanup failure never reported as a silent source and the visible catch-up case scored per word, with the controller hardware test's Stop timing: memory is freed sooner, and the English hour and 2 h copy rerun with the pools gave the same decodes, words, lines, people and prints. `shared/config` is identical. |
| `801b756` | Memory of a long run | Since then only the bench, its tests and scripts, the energy tool, the controller hardware test and the Debug-only app check changed; the relief call added after it was removed again. |
| `d461852` | Overlapping turns kept untrimmed, a nonfinite print kept for temporal fallback, an empty part, a fatal inference failure | Since then only the bench, its tests and the controller hardware test changed; the product modules and `shared/config` are identical. |
| `03681ef` | Catch-up after a view opens, its cases and the visible view's per-word latency | Measured there. |

| Workload | Scope | Input | State | Result |
|---|---|---|---|---|
| Engine accuracy and energy ([Speech baseline](#speech-baseline)) | Engine only | Files | Measured | Ultra selected; 195.8 J median net per English hour on battery |
| Diarizer gates ([Diarizer qualification](#diarizer-qualification)) | Diarizer only | Files | Measured | Pass; TS3003b's count of 7 for 4 people is an accepted limitation |
| Live replay on meeting files ([Live transcript measurements](#live-transcript-measurements)) | Live path with the store | Files in real time, view visible | Measured | Word p95 5.33 to 5.70 s, at most 6 s |
| `live-file` | Live path with the store and the transcript model | One file as both sources, in real time | Measured | Every reference word scored: p95 5.616 / 5.687 s |
| `liveBothSourcesLatency` | Full system | Real microphone and process tap | **Not run (owner)** | None |
| Catch-up after a view opens | Coordinator | Recorded tail; model reloaded (compiled Core ML cache already present, so no cold compile) or resident | Measured | First line p95 0.261 s, both sources p95 0.404 s; then every reference word on each source, p95 with omissions 5.519 / 5.584 s |
| Hidden hour, call counts | Coordinator | Accelerated 3,600 s replay | Measured | No live load, decode, read, timer wake or publication |
| English and Russian hours, 2 h copy | Whole run after Stop, with the diarizer, from admission to the durable ready save | Files as both sources | Measured, loaded host | 1,237.8 s, 1,085.1 s and 981.6 s, upper bounds |
| `stopWhileLiveLoadsKeepsCutoff` | Controller to durable ready | Real devices | **Not run (owner)** | None |
| `-DeliaTranscriptionCheck` | The app: click to ready, then its quiet | Real devices | **Not run (owner)** | None |
| Quiet after a run | The bench process | Files | Measured | 2 wakeups, 0.0008 CPU s in 600 s |
| 2 h data-to-model open | Store and transcript model, no view | A fresh process: first open with the OS file cache not purged, then warm | Measured | 0.218 s first, 0.169 to 0.182 s warm |
| 2 h note shown in a view | UI | None | **Not measured**: no view shows a transcript | None |
| 10,000-note listing | Store | Debug | Measured | 0.916 s |
| Memory ([Memory of a long run](#memory-of-a-long-run)) | Whole run | 16 GB Mac | Measured | Peak 569 MB for the English hour and 594 MB for the 2 h copy, 662 MB for the Russian hour at `817306e`; swap unchanged |
| 8 GB Mac, macOS 26 | Whole system | None | **Not run (owner)** | None |
| Energy: `english`, `russian`, `capture`, `hidden` | Whole run on battery | Files, real devices, paired hidden hour | **Not run (owner)** | None |

Current limitations:
- On the 2,210 s TS3003b the diarizer finds 7 persons for 4 people; the 3 extra persons hold 5 to 11 s each. Attribution passes at 92.79 %. A long meeting can show a few extra persons holding seconds each.
- Only EN2005a has reference word times, so EN2004a, the Spanish set and the Russian set have no reference-matched live latency, only the latency of every published word.
- No controlled energy comparison exists: the live and after-Stop energy estimates were taken while the Mac was in use and moved between AC and battery, so live against after-Stop energy is unverified.
- The system hours ran on a host loaded by other work, so their wall times are upper bounds; a launch re-hash with a cold file cache was not measured.
