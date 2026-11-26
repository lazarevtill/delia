# Shortcuts

Use and change recording shortcuts, and troubleshoot key conflicts. Start in `apps/windows/crates/delia-core/src/shortcut.rs`.

Distinguish the global Record/Stop shortcut from actions that only work inside the main window. Use the actual platform defaults below; an OS or another app can prevent a shortcut from registering.

The sections below describe Windows, except the Mac's lines under Settings and defaults and Code. The Mac has one global Record/Stop shortcut, ⌃⌥⌘R by default (`recordStop.mac`), which Settings changes; [Mac](../platforms/mac.md#keyboard) describes it. In the Mac's menu bar, while its window is open: ⌘N makes a new note, ⌘R records or stops, ⌘E exports the note shown when it can be exported, ⌘⌫ moves the note shown to the Trash after one question, except while text has the cursor, when the key stays with the text ([Note file](note.md) R17), ⌥⌘T shows or hides the transcript and ⌘, opens Settings ([Mac](../platforms/mac.md#keyboard)).

## What the user sees

- Ctrl+Alt+Shift+R starts a recording from any program and stops it, while Delia runs: with its window open or closed, during setup and after a launch at login.
- In the window, Ctrl+R is Record or Stop on Home and Notes, Ctrl+E exports the ready note shown in Notes, Ctrl+F finds in the transcript of the note shown in Notes, and Ctrl+, opens Settings. The Record and Stop button, Export and the Settings link show their shortcut on hover and name it to screen readers.
- The tray menu shows the global shortcut beside Record or Stop.
- Settings shows the global shortcut with Change, which records a new one. When another program holds it, Settings says so, and Delia works on without it.

## Rules

- **R1** A global combination is two or more of Ctrl, Alt and Shift, then one key: a letter A to Z, a digit 0 to 9 on the main keys, or F1 to F11. It is written with its modifiers in the order Ctrl, Alt, Shift, joined to the key by `+`, as `Ctrl+Alt+Shift+R`; any other text is not a combination. A key alone or with Shift alone types text, and with Ctrl or Alt alone it is what other programs use to copy, save and open menus, so none of them is ever global. The Windows key is never part of one, as Windows keeps its combinations for itself, and neither is F12, which Windows keeps for debuggers. Keys are Windows virtual keys, as `RegisterHotKey` reads them: a letter is the key that types it on a Latin layout, AZERTY and QWERTZ included, and the key in the same place on a Cyrillic layout. A combination's text is a key name, the same in every UI language, not a catalog string.
- **R2** The global combination is `recordShortcut` in `settings.json`; a file without it has `recordStop.windows` from `shared/config/shortcuts.json`. It loads and saves as recording R28 says, with one difference: a value that is not a combination (R1), as a newer Delia may write one this version cannot read, does not make the file invalid. It reads as the default, the file and its other settings are kept, so launch at login's record stays ([Guided setup](setup.md) R18), `delia.log` gets one line without the value, and the next save of the settings writes the default; adding `mcpServer` to a file from before it keeps the value as it is ([Local MCP server](mcp.md) R1).
- **R3** Delia registers the global combination at launch, whatever setup's state and whether a window opens, on the tray's own window, so it works for as long as Delia runs, with only the tray. A held combination's auto-repeat is not a second press. When Windows refuses it, as when another program holds it, Delia logs the OS error code and runs on without it: Settings says that another program uses it (`settings.shortcut.taken`), and the tray menu shows no shortcut. The registration is tried again each time Settings is shown and when the window gets the focus back while Settings is shown, never on a timer.
- **R4** The global combination is Stop while a recording runs, paused or not; otherwise it is Record. Record goes into the note the window shows in Notes when it is a draft ([Note file](note.md) R14), as Ctrl+R and the Record button there do; otherwise, and with no window, it makes a new note, as the tray's Record does. A Record that fails says why in a dialog, in the words the window uses, as the tray's does ([Recording and transcription](recording.md) R37). It works wherever the focus is, in Delia's window too, where it reaches Windows before the page.
- **R5** Settings shows the global combination and Change. Change records the next key press in Delia's window only: Delia never watches keys outside its window. While Change records, the old combination is released, so its own keys reach the page, and pressing it elsewhere does nothing. Modifiers held alone wait for the key. A combination (R1) is taken as R6 says, and ends the recording. Any other key, with or without modifiers, shows what a combination is (`settings.shortcut.invalid`), and Change keeps recording. Esc, a second click on Change, Tab, or anything else that moves the focus away, the window's included, ends the recording with nothing changed, and the old combination is registered again; a window closed while Change records gives it back too. The releases, returns and new combinations of every Settings page go out one after another, each after the one before, and each names its window: a release or a new combination that comes after its window closed changes nothing, and only the window that released the combination gives it back. A combination another program holds never reaches the window, so pressing it records nothing.
- **R6** A new combination is registered first, then saved, then taken: Delia releases the old one and registers the new one. When Windows refuses the new one, the change is refused with `settings.shortcut.taken` naming it, and the old one is registered again. When the save fails, the new one is released, the old one registered again, and the change is refused with `settings.error.save`. Either way `settings.json` and Delia keep the old combination.
- **R7** In the window, Ctrl with R, E, F or `,` and no other modifier is a shortcut. Ctrl+R is the Record or Stop button of Home and Notes, with its rules: into the draft shown in Notes ([Note file](note.md) R14), and nothing while an action of that control runs; Settings and Setup have no Record control, and there it does nothing. Ctrl+E exports the note shown in Notes when it is ready, as Export does ([Note file](note.md) R9), and does nothing otherwise. Ctrl+F finds in the transcript of the note shown in Notes, unless it is a draft, which has none ([Note file](note.md) R26), and does nothing otherwise. Ctrl+, opens Settings from any page. They work while typing in My notes, where these keys type nothing. They never fire with Alt held, so AltGr, which Windows reports as Ctrl+Alt and which types letters on many layouts, keeps typing them; nor for a held key's auto-repeat, whose repeats still never reach WebView2's own action, while an input method composes text, or while Change records (R5). The keys are Windows virtual keys, as in R1. None of them does what WebView2 would do with its keys: Ctrl+R never reloads the page, and Ctrl+F never opens WebView2's own find.
- **R8** Each command shows its shortcut where it is: the Record and Stop button, Export and the sidebar's Settings link carry it as their `title`, `Ctrl+R`, and as `aria-keyshortcuts`, `Control+R`. The transcript's find field names Control+F in its `aria-keyshortcuts`. The tray menu shows the global combination after Record or Stop in the menu's shortcut column, while Windows gives it to Delia.

## Settings and defaults

`shared/config/shortcuts.json`:

| Key | Default | Meaning |
|---|---|---|
| `recordStop.windows` | `Ctrl+Alt+Shift+R` | The global combination of a `settings.json` without one (R2). R stands for Record, as in Ctrl+R. It takes three modifiers because the shorter ones are in use: Win+Alt+R records with the Xbox Game Bar and Win+Shift+R with the Snipping Tool, and Windows keeps Win combinations for itself (R1); Ctrl+Alt+R types ® in Word and is AltGr+R on layouts where AltGr types characters; Ctrl+Shift+R reloads a page in browsers; Alt+R records in Zoom. The Mac does not read it. |
| `recordStop.mac` | ⌃⌥⌘R (`keyCode` 15, `control`, `option`, `command`) | The Mac's global shortcut of a `settings.json` without one. It takes three modifiers because the shorter ones are in use: ⇧⌘R is Safari's Reader and reloads pages in browsers, and ⌘R records or refreshes in many apps. Windows does not read it. |

The combination the user chose is `recordShortcut` in `settings.json` ([Storage](../architecture/storage.md)).

## Failure and privacy

- Delia reads key presses only while its own window has the focus, and from Windows only the one combination it registered. It keeps no key press and sends none anywhere.
- A combination Windows refuses leaves everything else working: the window's Record, the tray's and Ctrl+R (R3).
- `delia.log` holds the OS error code of a refused registration, never a key press.

## Fixtures

`shared/fixtures/shortcuts/`, pending on the Mac:

| File | Rules | Cases |
|---|---|---|
| `combinations.json` | R1 R5 R7 | `texts`: what is and is not a combination, among them a single modifier, another order, a repeated or unknown modifier, Win, F12, F0, lowercase, spaces and a Cyrillic letter. `presses`: what the Settings recorder makes of a key press, as its Windows virtual key and modifiers: a combination, `wait` for modifiers alone, `invalid`, `cancel` for Esc and `pass` for Tab. `window`: the window command of a key press, or none, for AltGr, auto-repeat, an input method composing and the global combination among others |

## Code

- Mac: `Shortcut`, `ShortcutsConfig`, the exclusive registration, its replacement order (the new combination reserved and doing nothing until it is saved) and the Settings field in `apps/mac/App/HotKey.swift`; the change and its messages in `apps/mac/App/Pages/SettingsPage.swift`; the menu bar's window commands (⌘N, ⌘R, ⌘E, ⌘⌫, ⌥⌘T) in `apps/mac/App/AppCommands.swift`, with ⌘, the system's own item of the `Settings` scene in `apps/mac/App/DeliaApp.swift`; tests in `apps/mac/AppTests/AppSettingsTests.swift`.
- Windows: the combination (R1) in `apps/windows/crates/delia-core/src/shortcut.rs`; the saved combination and its default (R2) in `apps/windows/crates/delia-store/src/settings.rs`; the registration on the tray's window behind a registrar the tests replace, the Settings commands, Stop or Record and the window's note (R3 to R6) in `apps/windows/shell/src/shortcuts.rs`, its `WM_HOTKEY` and the menu's shortcut column (R8) in `apps/windows/shell/src/tray.rs`; the key handling (R1, R5, R7, R8) in `apps/windows/ui/src/lib/shortcuts.ts`, used by `apps/windows/ui/src/App.svelte`, `apps/windows/ui/src/components/RecordControl.svelte`, `apps/windows/ui/src/pages/Notes.svelte`, `apps/windows/ui/src/components/NoteDetail.svelte` and `apps/windows/ui/src/pages/Settings.svelte`, with Export's condition in `apps/windows/ui/src/lib/notes.ts`; the commands are listed in [Windows](../platforms/windows.md).

## Source reference

The global Record/Stop shortcut and the window's shortcuts: the combination rules in `apps/windows/crates/delia-core/src/shortcut.rs`, the saved combination in `apps/windows/crates/delia-store/src/settings.rs`, the default in `shared/config/shortcuts.json`, the registration in `apps/windows/shell/src/shortcuts.rs`, the key handling in `apps/windows/ui/src/lib/shortcuts.ts` and the fixtures in `shared/fixtures/shortcuts/`; the Mac's global shortcut in `apps/mac/App/HotKey.swift` and `apps/mac/App/Pages/SettingsPage.swift`, and its window commands in `apps/mac/App/AppCommands.swift`.
