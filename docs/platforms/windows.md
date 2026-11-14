# Windows

The Windows app's identity, data folder, main window, tray icon and menu, the pill and its measured cost, single instance, launch at login, the microphone permission, shortcuts and audio devices, how to build and run it, the measurements behind its speech chunk length, and how its energy and idle are measured, with their baselines and what wakes at rest. Code: `apps/windows/shell`, `apps/windows/ui`, `apps/windows/crates/delia-audio`, `shared/config/speech.json`, `shared/config/presence.json`, `tools/windows-energy.py`.

## Identity

- The identifier is `cloud.lazarev.delia` and the product name `Delia`, from `shared/config/app.json`. `apps/windows/shell/tauri.conf.json` repeats both, and `python tools/delia.py check` compares them.
- The program is `delia.exe`, built from the package `delia` in `apps/windows/shell`.
- The app icon is `shared/brand/icons/windows/Delia.ico`, listed under `bundle.icon` in `tauri.conf.json`. The build puts it into `delia.exe`, and it is the icon of the window and the taskbar button.
- Delia needs Windows 11, build 22000 or later. The `os-version` setup step checks it against `minVersions.windows` in `shared/config/setup.json`.

## Data folder

- The data folder is `%LOCALAPPDATA%\cloud.lazarev.delia\`, found through the `LOCALAPPDATA` environment variable and created at startup. It is never under the roaming `%APPDATA%`.
- If it cannot be created, a native error dialog names the folder and the OS error (`error.data-folder`), and Delia exits with code 1. If its `notes\` folder cannot be created, the dialog names that folder as the notes folder, with the OS error (`error.notes-folder`), and Delia exits with code 1. Any other failure that stops a launch, of the setup steps, the tray or the global shortcut, says so in the same dialog with the error (`error.unexpected`), and Delia exits with code 1: nothing at startup dies silently. A window that fails to build is logged, and the tray icon stays to open it again. The dialog's catalog key, never its folder or the OS error's text, also goes to `delia.log` when the log could be made ([Privacy](../architecture/privacy.md#logging)).
- It holds `setup-state.json` ([Guided setup](../specs/setup.md)), `settings.json`, `notes\` ([Note file](../specs/note.md)), `models\` ([Model downloads](../specs/models.md)), `delia.log`, `delia.previous.log` and `EBWebView\`, the WebView2 profile ([Storage](../architecture/storage.md)). A tray app has no console, so error lines go to `delia.log`, created anew at each launch; the log of the launch before is kept as `delia.previous.log`, so a successful rotation keeps its lines after restart. Rotation and log creation errors do not stop startup ([Storage](../architecture/storage.md)). The shell names the data folder to WebView2 as its user data folder, and WebView2 puts its profile in `EBWebView\` there, so a launch with another `LOCALAPPDATA` keeps its profile under that one too.

## The main window

- There is at most one window, `main`, and it exists only while it is open. Its size comes from `tauri.conf.json`.
- At launch, if setup is not complete, the window opens, focused, on the first run's draft in Notes with the cursor in My notes ([Guided setup](../specs/setup.md) R13, [Note file](../specs/note.md) R14). Otherwise, and at a launch at login whatever setup's state, only the tray icon shows, and the window is made at the first Open; a launch at login makes no draft, and while setup is not complete the first Open opens on the draft.
- Closing the window destroys it and its WebView2; Delia keeps running in the tray. Process exit timing and memory use depend on the runtime and workload. The close waits for the page to save My notes, which then destroys the window; when the page has not done so within `closeSaveWaitMs` (`shared/config/notes.json`), the shell destroys it ([Note file](../specs/note.md) R12).
- Open, from the tray or a second launch, makes the window again. It opens at the URL of the window last closed, or for Open last note on that note in Notes ([Recording and transcription](../specs/recording.md) R37), so it comes back on the same page with the same note selected, and at its place as Windows keeps it (`GetWindowPlacement`): maximized if it was shown maximized or minimized from maximized, and Restore going back to the position and size it last had restored, wherever it was moved last, also when it was closed maximized or minimized. When that place is on no monitor any more, Windows moves the new window onto the screen. The shell keeps all this in memory, never on disk.
- Recording, transcription, live lines and setup steps go on with no window, and the events they send then go nowhere. A new window listens first, then asks for the steps, the note list, the recorder's status and the selected note, so it shows the current state at once.
- Quit is in the tray menu. With the window open, Quit closes it as its close button does, so My notes are saved, and exits once it is gone. Quit during a call stops the recording as Stop does, and its transcript runs at the next launch ([Recording and transcription](../specs/recording.md) R22).
- A sidebar leads to Home, Notes and Settings, and to Setup when setup was not complete at launch; every page works during setup. The shell tells the page whether setup was complete at launch as `globalThis.deliaSetupCompleteAtLaunch`, set when it makes the window. The page is the URL hash and the selected note the query, `?note=<id>` (`apps/windows/ui/src/lib/view.ts`), so a reload keeps both. Back and Forward change the page, not the note shown, and the URL keeps naming the note shown. With no window closed yet, the window opens on Home once setup is complete, else on `?note=<draft>#notes`, or on `#setup` when no draft can be made.
- Colours come from the brand tokens, `shared/brand/tokens/delia-colours.css`, built into the front end. The `data-theme` attribute on `<html>` follows the system's light or dark mode, also when it changes while Delia runs.
- In a Windows contrast theme WebView2 turns on forced colours (`forced-colors: active`): text, backgrounds and borders take the theme's system colours, and background gradients are dropped. Where a background, gradient or border colour alone carried meaning, the page draws it again in system colours under `@media (forced-colors: active)`:
  - a source's level meter: the fill in `Highlight`, the track outlined in `CanvasText`;
  - Record/Stop and Export: an edge in `ButtonText`, as the other buttons have;
  - the selected note: `Highlight` with `HighlightText`, with `forced-color-adjust: none` so its text gets no backplate in the window colour;
  - the sidebar: only the current page's bar shows, in `Highlight`; the other links' bars are `Canvas`;
  - the step list: only a failed step's bar shows, in `CanvasText`;
  - a button or drop-down list while an action runs (`aria-disabled`), which is otherwise dimmed: its text and edge in `GrayText`, at full opacity, as Windows draws a disabled control.

  Everything else, text, buttons with a border, fields and focus rings, takes the theme's colours as WebView2 forces them; the selected note, which is not forced, keeps Chromium's own two-tone focus ring. This was checked with forced colours emulated through the DevTools protocol (`Emulation.setEmulatedMedia`), with a dark and a light colour scheme, focus rings included; a real contrast theme has not been tried.
- No motion of Delia's own: the page has no CSS transitions or animations and no smooth scrolling, and the live transcript's jump to its bottom is instant; the pill draws only when what it shows changes, and opens and closes at once. Windows' Animation effects setting has nothing of Delia's to stop.
- Texts are in the system UI language ([Strings](../development/strings.md)), and `lang` on `<html>` names it.
- Screen readers get each control's state and value, not only its name:
  - Record/Stop and Pause/Resume say their state in their label, which changes with it; they carry no `aria-pressed`, which would name the opposite action as pressed.
  - The elapsed time is a `timer`, which is never announced by itself. "Paused" is a `status`, announced when Pause takes effect.
  - Each source's level is a `meter` from 0 to 1000, named by its source. Its state and warnings are a `status`, so "Not connected" or a new warning is announced.
  - The transcription progress and a model download's percent are progress bars with their value in words (`aria-valuetext`), never announced by themselves. The Setup page's "3 of 7 done" and a note's wait for its engine are a `status`.
  - The live lines are a polite live region while the note records ([Recording and transcription](../specs/recording.md) R34). Failures are `alert`s, and Ready and a finished export are a `status`.

## The tray icon and menu

The code is `apps/windows/shell/src/tray.rs`; what the menu holds is [Recording and transcription](../specs/recording.md) R37.

- The icon is the brand's tray art from `shared/brand/tray/`, built into `delia.exe` at 16, 20, 24, 32, 40, 48 and 64 px: `delia-tray-recording-<size>.png` from Record to Stop, paused or not, and `delia-tray-solid-<size>.png` otherwise.
- The size follows the primary monitor's scale, where the taskbar shows the tray: 100 % is 16 px, 125 % 20, 150 % 24, 200 % 32, 250 % 40, 300 % 48 and 400 % 64. Between two scales the larger size is used; below 100 % it is 16 px and above 400 % 64 px.
- The art is black. When `SystemUsesLightTheme` under `HKCU\Software\Microsoft\Windows\CurrentVersion\Themes\Personalize` is 0 or missing, the taskbar is dark and the icon's colours are inverted to white.
- The scale and the theme are read at startup and again at each message that can change them, and the icon changes when either did: `WM_SETTINGCHANGE`, which Windows broadcasts when the taskbar's theme changes, `WM_DISPLAYCHANGE`, and `WM_DPICHANGED`. They arrive at the tray's own window, tray-icon's hidden top-level window, which the shell subclasses as muda does for the menu; Tauri reports them only for its own windows, and with the main window closed there is none. Nothing runs between these messages. After Explorer restarts (`TaskbarCreated`), tray-icon adds the icon again and the shell sets the art again. A real change of scale or theme has not been tried with this code; the decisions are unit-tested.
- A left click opens the window and a right click the menu. tray-icon registers the icon without `NIM_SETVERSION`, and for such an icon Windows documents that Enter, Space and Shift+F10 on it, reached with Win+B, send a right click, so they open the menu too; this is not tried here, since it takes keyboard input.
- The menu is a native Win32 popup menu. Tauri's tray makes it through muda with `CreatePopupMenu` and shows it through tray-icon with `TrackPopupMenu`, so the arrow keys, Enter, Esc and access keys work in it, and screen readers read it, as any Windows menu. The elapsed time and the sources are disabled items.
- Each command has an access key, underlined when the menu is opened from the keyboard: the first letter starting a word of its text that no command before it has, else its first letter that none has. Open Delia, Open last note and Quit Delia get theirs first, so they keep them while recording. The catalog's texts carry no `&`, since the Mac shows its texts as they are; the shell marks the key, and doubles an `&` already in a text, as in a device name, so it shows as itself.
- The menu stays one menu for the whole run. A report that keeps its items changes only the texts and the enabled states that differ; one that changes them, at Record, Stop, Pause and Resume, replaces the items in it. A menu open during a report is changed, never destroyed. The menu changes on the main thread, and only at a recorder report, every `monitorIntervalMs` while recording, a theme or scale message, or the launch.
- A Record or Resume from the tray that fails shows its reason in an error dialog with no owner window.
- Record and Stop end with the global shortcut after a tab, which Windows shows in the menu's shortcut column, while Windows gives the shortcut to Delia ([Shortcuts](../specs/shortcuts.md) R8). The shell adds it after choosing the access key, so its letters are never one.

## The pill

The code is `apps/windows/shell/src/island.rs`; what the pill shows is [Recording and transcription](../specs/recording.md) R40, and its sizes `pill` in `shared/config/presence.json`.

- **The window:** a plain Win32 window of the class `DeliaPill`, made on the main thread, which Tauri's event loop runs: `WS_POPUP` with no caption, frame or child window, and `WS_EX_LAYERED | WS_EX_NOACTIVATE | WS_EX_TOOLWINDOW | WS_EX_TOPMOST`, unowned, so it has no taskbar button and is left out of Alt+Tab. It shows with `SW_SHOWNOACTIVATE`, answers `WM_MOUSEACTIVATE` with `MA_NOACTIVATE` and never calls `SetFocus`; it logs `the pill was activated` or `the pill took the focus` to `delia.log` if Windows ever activates or focuses it. Its name is "Delia toolbar" at rest and "Recording 1:01" or "Paused 1:01" while recording.
- **Left out of capture:** right after the window is made, `SetWindowDisplayAffinity` with `WDA_EXCLUDEFROMCAPTURE` has Windows leave it out of every capture of the screen: a screen shared in a call, a screen recording and a screenshot, the user's own too, while the user sees it. When Windows refuses, `delia.log` says `the pill could not be left out of screen capture` with the HRESULT, and the pill shows all the same, so a capture can show it: hiding it from the user too would lose the pill and its recording controls.
- **Its life:** made at launch while `showPill` is on, made or destroyed at once by the Settings switch, and destroyed at Quit, by Tauri's exit event; a window Windows refuses to make is logged and tried again at the next recorder report. It is drawn again at each recorder report, which reaches the main thread through `run_on_main_thread`, at the pointer entering or leaving, another button under the pointer, a press and its release, the close grace ending, UI Automation's Expand and Collapse, a full-screen app, Explorer starting again, and the display, scale, work area and theme messages below. At rest, the thin bar, the pill runs nothing between them: no timer, no poll, no thread of its own. Its timers run only while something moves or she shows (Motion, below).
- **Where:** on the primary monitor (`MonitorFromPoint` at (0, 0)), at its work area's right edge (`rcWork`), so a taskbar on the right is left free, centred on the work area's height, at the monitor's effective DPI (`GetDpiForMonitor`). A DIP is `DPI / 96` pixels; the window's size is rounded to the nearest pixel. At `WM_DISPLAYCHANGE`, `WM_DPICHANGED` and `WM_SETTINGCHANGE` (work area, theme, contrast) it reads the primary monitor and the contrast theme again and is placed and drawn again; `WM_DPICHANGED`'s suggested rectangle is not used.
- **Drawing:** while the pill is open or recording, the window keeps one single-threaded Direct2D factory: a factory made for each draw spent about 3 ms of the software rasterizer's setup on every draw, once a second while recording, which doubled Delia's processor cycles during a recording. The draw that brings it back to rest releases the factory, as at rest the pill draws seldom and a kept factory held about 1 MB of commit for nothing. Each draw makes a 32-bit top-down DIB in a memory DC, Direct2D's software DC render target (`D2D1_RENDER_TARGET_TYPE_SOFTWARE`) bound to it with premultiplied alpha, its brushes, its stroke style with round ends, and DirectWrite's layout of the clock: the message font's face (`SPI_GETNONCLIENTMETRICS`) at `clockDip`, semibold, with tabular figures, in grayscale antialiasing, as ClearType needs an opaque background. `UpdateLayeredWindow` with `ULW_ALPHA` then gives the window its pixels, its place and its size in one call, and every object of the draw is released: Windows keeps the image, so between draws the pill holds no drawing resources but the factory, and at rest none. The clock is measured before the layout, as its longest word (`DetermineMinWidth`) can widen the capsule beyond `openThicknessDip`, and its lines, broken between words at the capsule's insets, lengthen it. The icons are lines on a 24-unit grid, `iconDip` across: Record two circles, Open Delia a window, Pause two bars, Resume a triangle; Stop is a rounded square on a disc of its own. A unit test draws every look into pixels without a window and writes them as PNG files to `pill-looks\` in the cargo target folder.
- **The pointer:** the window is the capsule with `zoneDip` around it on three sides and the work area's edge on the fourth. The zone is drawn at alpha 1, which shows nothing but takes the pointer, as Windows passes the pointer through only the pixels of a layered window whose alpha is 0. `WM_MOUSEMOVE` opens the pill and asks `TrackMouseEvent` for `WM_MOUSELEAVE`; the leave starts a one-shot `SetTimer` of `closeGraceMs`, which a move back kills, and which closes the pill when it fires, so the timer exists only during the grace. The open window covers the resting one on every side at every scale, which a unit test checks, so opening never takes the window from under the pointer and makes no leave. The zone is the price of a target at the screen's edge: it lies over the right edge of a maximized window, where its scroll bar is, 24 x 72 DIPs at rest, centred on the screen's height, and 50 x 94 DIPs open, and that part of the scroll bar takes no click. `presence.json` keeps the zone at 14 DIPs, as the original toolbar has it.
- **Clicks without activation:** the left button down on a button shows it pressed and captures the mouse (`SetCapture`, which does not activate); the left button up on the same button posts the pill its own message (`WM_APP + 2`, the command in `wParam`), whose handler runs the command as the tray menu runs it (`tray::run`): Record, Open Delia, Pause, Resume or Stop. The command runs after the click's message has returned, as Open Delia makes the main window, which WebView2 starts while it runs messages.
- **Full screen:** the window registers as an appbar (`SHAppBarMessage` with `ABM_NEW`) and never sends `ABM_SETPOS`, so it reserves no space and only hears Explorer's `ABN_FULLSCREENAPP`: at rest the pill hides while a full-screen app covers its monitor and shows when it goes; while recording it shows. `ABM_REMOVE` unregisters it when the window is destroyed. When Explorer starts again, as after a crash, its appbars are gone: at `TaskbarCreated`, the message Explorer broadcasts then, the pill sends `ABM_REMOVE` for its old registration, registers again with `ABM_NEW`, forgets any full-screen app and is drawn again. Where Explorer's taskbar is not, as on a hidden desktop, `ABM_NEW` fails, `delia.log` says `the pill will not hide for a full-screen app: no appbar`, and the pill stays shown. An appbar registered the same way from a window never shown left the work area as it was, 0, 0, 2880, 1740 before, while registered and after `ABM_REMOVE`; a real full-screen app has not been tried with the pill.
- **Colours:** black and white at `presence.json`'s opacities, with the dark brand tokens `text`, `recording` and `muted` ([Brand colours](../brand/colours.md)), whatever Windows' app mode, as the Mac's island is always dark. In a contrast theme, when `SPI_GETHIGHCONTRAST`'s flags hold `HCF_HIGHCONTRASTON`, the pill is opaque in the theme's system colours (`GetSysColor`) instead: `COLOR_WINDOW` behind and under Stop, `COLOR_WINDOWTEXT` for the outline, the icons and the clock, `COLOR_HIGHLIGHT` under a button that is hovered or pressed, with `COLOR_HIGHLIGHTTEXT` for its icon, and the dot in `COLOR_HIGHLIGHT` while recording or `COLOR_GRAYTEXT` while paused. The colours are pinned by `island.json`'s replay and the drawing test; a real contrast theme has not been tried with the pill.
- **Motion:** with Windows' animation effects on (`SPI_GETCLIENTAREAANIMATION`, read at the window's making and at `WM_SETTINGCHANGE`), a change between the bar and the open capsule, or the recording, springs over `openMs`: the window and the capsule move together on the screen, a little past the end and back (an ease-out-back, about 10 %), drawn `waveFps` times a second by a timer that stops when the spring lands, and the parts appear at its end. While she shows, open or recording, paused too, one blink at a time: a one-shot timer waits a random `blinkMinMs` to `blinkMaxMs`, the eyes close for `blinkMs` and open, two draws a blink. While recording and not paused, a timer every `levelIntervalMs` reads the louder source's level from the recorder and draws her again only when the level, in twentieths, moved. The bar at rest runs none of these; with the effects off none run, and she stays still, eyes open and the wave flat.
- **The mascot:** at the top of the open capsule, `mascotDip` square: `delia_core::mascot::frame` fits the brand files, bundled at build time and read once, into that square in her pose, still at rest's open capsule, listening while recording with her wave flat, as the pill samples no level, paused while paused ([Brand identity](../brand/identity.md)). Direct2D fills her body as a path geometry with the base file's gradient, a linear gradient brush corner to corner of her body, her eyes in the brand's `eyes` and her light in the dot's colour at each circle's own opacity. In a contrast theme her body takes `COLOR_WINDOWTEXT` and her eyes `COLOR_WINDOW`. She is part of the picture, not of UI Automation: the pill's name says what she shows.
- **Screen readers:** the window answers `WM_GETOBJECT` for `UiaRootObjectId` with its own UI Automation provider (`UiaReturnRawElementProvider`), made at the first request: a fragment root with the control type Pane, the window's name and ExpandCollapse, whose Expand opens the pill and Collapse closes it at rest; while recording it is expanded. Its children are the buttons it shows, none at rest: each a Button with its name, the command as its automation id (`record`, `open`, `pause`, `resume`, `stop`), its rectangle on the screen in pixels and Invoke, which posts the same message as a click and returns at once, before the command runs. None is keyboard-focusable: keyboard focus never reaches the pill, and the tray menu has the same commands for the keyboard. The provider asks for COM's threading (`ProviderOptions_UseComThreading`), so UI Automation's calls arrive on the main thread, whose single-threaded apartment the pill makes sure of (`CoInitializeEx`); a call on another thread, or after the window or its button is gone, gets `UIA_E_ELEMENTNOTAVAILABLE`. While a client listens (`UiaClientsAreListening`), a change of the buttons raises a structure change, and a change of the name or of the expanded state a property change. When the window is destroyed, `UiaReturnRawElementProvider` with no provider and `UiaDisconnectProvider` release it. MSAA clients get Windows' default object for the window: a client with the window's name, without the buttons.
- **Settings:** the Settings page's switch "Show the floating toolbar at the right edge of the screen" reads `pill_get` when the page shows and calls `pill_set`, which saves `showPill` first. A click shows its choice at once; the changes are saved one after another in the order clicked, and after the newest the switch shows what `pill_get` reads, so a quick second click never loses to the first. The newest change that cannot be saved shows `settings.error.save`; an older one's failure, or a read that lands after a newer click, changes nothing (`apps/windows/ui/src/lib/pill.ts`).

### Measured cost

Checked on 2026-11-09 on the owner's PC, a debug build, with Delia on a hidden desktop (`CreateDesktop`; nothing on the owner's screen) and a throwaway data folder with every model step skipped. Nothing sent input: Record and Stop are `WM_HOTKEY` posted to the tray's window, the pill is driven through UI Automation's patterns by a process on the same desktop and by mouse messages posted to its own window, and the Settings switch through the WebView2 DevTools protocol.

- **Placement:** at 120 DPI on a 2880 x 1740 work area the pill at rest was 30 x 90 px at 2850, 825, and open 63 x 118 px at 2817, 811, as `presence.json` gives; recording 63 x 163 px, and paused 68 x 185 px, widened for "Paused".
- **The pointer:** a `WM_MOUSEMOVE` posted to the pill opened it within 80 ms; as the real pointer was elsewhere, the leave came at once and the pill was at rest again within a second. A left button down and up posted on Record inside the grace started a recording.
- **No activation:** a process on the same desktop read `GetForegroundWindow` and the active and focus windows of Delia's UI thread (`GetGUIThreadInfo`) every 50 ms, through hover, clicks, Expand, Collapse, Invoke, Record, Pause, Resume and Stop. The pill was never the active or the focus window; with the main window closed both stayed none, and the main window became active only when it opened. `delia.log` held none of the pill's activation or focus lines.
- **Accessibility:** UI Automation (`UIAutomationClient`) read the pill as a Pane named "Delia toolbar", Collapsed, with no children; Expand opened it to the open size with the Buttons Record and Open Delia, with Invoke, not keyboard-focusable, at their places on the screen; Collapse brought it back to rest. While recording it read "Recording 0:03", Expanded, with Pause and Stop; Invoke on Pause paused (the name became "Paused 0:06"), on Resume resumed, Collapse kept it open, Invoke on Stop stopped the recording and the pill was at rest within 3 s; Invoke on Open Delia opened the main window. MSAA read a client (role 10) named "Delia toolbar".
- **Capture, Explorer and Invoke:** on 2026-11-13, a debug build the same way: `GetWindowDisplayAffinity` read `0x11`, `WDA_EXCLUDEFROMCAPTURE`, from another process; a `TaskbarCreated` posted to the pill left the same window shown where it was, and `delia.log` said `the pill will not hide for a full-screen app: no appbar` a second time, from the registration tried again; UI Automation's Invoke on Pause, Resume, Stop and Open Delia returned within 2 ms, before the command ran, and Open Delia's window was open 0.4 s later.
- **Energy while recording:** on 2026-11-13, release builds on a hidden desktop, recording two minutes with the window never opened, three runs each, against the build before the pill (`12e7a20`): Delia's processor cycles were 1.18 billion per minute (1.17 to 1.58 billion) against 1.46 billion (1.30 to 1.50 billion), CPU time 383 ms per minute against 405, context switches 8,679 per minute against 10,256, and commit 13.6 MB against 14.1 MB, all within the 20 % rule. With a factory made for each draw the cycles had been twice the earlier build's, 2.36 against 1.18 billion per minute. A recording draws the pill once a second, at each recorder report, in about 0.9 ms of a release build; the open pill at rest in 0.7 ms and the resting one in 0.4 ms. With the mascot in the pill, three more runs each against the same build: cycles 1.24 billion per minute against 1.05 billion (+18 %), CPU time 281 ms per minute against 242 (+16 %), context switches +1 % and commit 15.2 MB against 13.8 MB (+10 %), within the rule.
- **Energy at rest:** the same builds, quiet 10 minutes, three runs each: no thread of Delia's woke, in either build. The commit was 4.8 MB (4.4 to 4.9) against 3.1 MB, and the context switches 3.8 per minute (3.6 to 5.0) against 2.2, all in workers of ntdll's thread pool, with 0.82 million cycles per minute against 0.45 million: beyond the 20 % rule, and the new quiet baseline. The reason: the pill stays on screen at rest, as the owner chose, and its window, Direct2D, DirectWrite and UI Automation hold the extra commit; the components it loads queue the pool's few extra work items. A factory kept at rest held about 1 MB more, which is why the draw that brings the pill to rest releases it.
- **The switch:** turned off in Settings, the pill's window was gone within 0.5 s and `settings.json` held `"showPill": false`; a recording then showed no pill; turned on during it, the pill came back at once, recording.
## Single instance

Only one Delia runs at a time. A second launch exits with code 0 before it touches the data folder, so the running Delia's log and files stay as they are, and the running Delia shows, restores and focuses its window, making it again if it was closed; a second launch at login shows nothing. The second launch waits for that, up to 10 s, before it exits. The window comes to the front with `SetForegroundWindow`, which the second launch's handover allows; Tauri's `set_focus` is not used, as when Windows refuses the foreground, tao, under it, presses and releases Alt with `SendInput`, and the key lands in whatever program the user is in. Refused, the window's taskbar button flashes instead. A second launch while the first still shows a startup error's dialog finds no window to show and leaves the dialog as it is.

## Launch at login

- Once setup is complete, at launch or when its last step ends, Delia adds itself to the programs Windows starts at login, once ([Guided setup](../specs/setup.md) R18): the string value `cloud.lazarev.delia`, the identifier from `shared/config/app.json`, under `HKCU\Software\Microsoft\Windows\CurrentVersion\Run`, holding `"<path of delia.exe>" --login`. `launchAtLoginRegistered` in `settings.json` records that it did, and Delia never adds the value again.
- A launch with `--login` makes no window, whatever setup's state.
- A user turns it off in Task Manager's Startup apps or in Settings > Apps > Startup. Windows keeps that choice in a binary value of the same name under `HKCU\Software\Microsoft\Windows\CurrentVersion\Explorer\StartupApproved\Run`: a first byte of 02 or 06 is on, 03 or 07 off, any other odd byte is read as off, and no value is on. Delia reads it and never writes it. A value turned off is left as it is, and when no Delia value was registered yet, a choice Windows kept from before stops the first registration too.
- While the value is there and not turned off, each time setup is complete Delia points it at the running `delia.exe`, so a new version in another folder still starts at login.
- Any `delia.exe` that runs with setup complete does this, a debug build too: a new data folder registers that exe, and a value already on is pointed at it.
- Settings has the switch "Start Delia when you sign in" (setup R19). It is read from the registry each time the Settings page is shown, when the window gets the focus back, as after a change in Windows' own switch, and on `login-changed`, which Delia sends when completing setup writes its value and when a change of the switch ends, also one that failed, so a Settings page opened during the change reads it again. Turning it on or off saves `launchAtLoginRegistered` first, so a choice that cannot be saved is refused with `settings.error.save` and changes nothing; then on writes the value with the running `delia.exe` and off deletes it. When Windows has Delia turned off, the switch shows off and is disabled, and Settings says so, with Open Startup apps, which opens `startupAppsUri` from `shared/config/setup.json`. Turning the switch on while Explorer still has Delia turned off from before adds the value, so Windows' own switch lists Delia, and Settings then says so.

| Command | What it does |
|---|---|
| `login_get()` | Returns `on`, `off` or `windowsOff`, read from the registry. |
| `login_set(on)` | Turns launch at login on or off, and returns the state it reads back. |
| `login_open_startup_apps()` | Opens Settings > Apps > Startup. |

- The code is `apps/windows/shell/src/login.rs`. Its tests use a key of their own under `HKCU\Software\<identifier>-tests\`, deleted afterwards, and never read or write the real `Run` or `StartupApproved\Run`.

## Microphone permission

- Windows asks nothing of a desktop app: the user turns microphone access off in Settings > Privacy & security > Microphone, and Delia reads the four `Value` strings of the consent store that setup R20 names, `Deny` meaning off. It never writes them. The computer's sound, a loopback, has no permission.
- The window reads them when it starts and each time it gets the focus, as after a change in Windows Settings: the page's `focus` event and the window's `tauri://focus`, Windows activating it, as either may come alone; `mic-test` reads them before it opens the device, and nothing reads them on a timer.
- While access is off, the Record control on Home and Notes shows the card "Microphone access is off, so Delia records only the computer's sound. …" with Open microphone settings, which opens `microphoneSettingsUri` from `shared/config/setup.json`, until a recording runs; then the microphone's line says "Access is off in Windows Settings". On Setup and in Settings, a `mic-test` failed while access is off shows the card's text with Open microphone settings and Skip.
- A check that finds access on after the one before found it off retries a failed `mic-test`, so it runs again by itself.

| Command | What it does |
|---|---|
| `permissions_check()` | Reads the consent store and returns whether microphone access is off; retries a failed `mic-test` when access is back on. |
| `permissions_open_settings()` | Opens Settings > Privacy & security > Microphone. |

- The code is `apps/windows/shell/src/permissions.rs`, with the registry read and the Settings page opener in `apps/windows/shell/src/system.rs`, and `apps/windows/ui/src/lib/permissions.ts`. The tests read a key of their own under `HKCU\Software\<identifier>-tests-consent-…`, deleted afterwards, and never the real consent store.
- A debug build with `DELIA_TEST_CONSENT_KEY` set reads `HKCU\<that key>` and its `NonPackaged` subkey instead of the consent store, so a run check can show a denial from a throwaway key without changing privacy settings; a release build never reads the variable.

## Shortcuts

What the shortcuts do is [Shortcuts](../specs/shortcuts.md).

- The global shortcut is a `RegisterHotKey` hotkey, id 1, with `MOD_NOREPEAT`, on the tray's own window, which tray-icon makes at launch and keeps until Delia exits, so it needs no main window. The shell made that window's subclass for the theme (above), and its `WM_HOTKEY` runs Stop or Record off the main thread, as the tray's commands do. It needs no permission.
- Windows takes a hotkey only from the thread that made its window, the main thread, so each registration runs there; the commands below wait for it. Registering asks Windows whether another program holds the combination, and `delia.log` gets the OS error code when it does (`ERROR_HOTKEY_ALREADY_REGISTERED`, 1409).
- The window's shortcuts are the page's `keydown` listeners, matched on `keyCode`, which is the Windows virtual key in WebView2. WebView2's own browser keys are on, as wry leaves them, so the page cancels Ctrl+R, Ctrl+E and Ctrl+, before WebView2 acts on them. A real key press reaching WebView2 has not been tried here, since that takes desktop input; the page's handling was checked with key events dispatched in the page.

| Command | What it does |
|---|---|
| `shortcut_get()` | Returns `{"combination", "registered"}`, after registering again a combination Windows refused (R3). |
| `shortcut_capture(on, window)` | `true` releases the combination while Settings records a new one, `false` registers it again; returns the same shape (R5). `window` is the number of the window the page is in, which the shell gives each window it makes as `globalThis.deliaWindow`: a release from a window that is no longer open changes nothing, and a window's return or close gives back only its own release. |
| `shortcut_set(combination, window)` | Registers, saves and takes a new combination, and returns the same shape; refused with `settings.shortcut.taken` or `settings.error.save`, the old one kept (R6). One from a window that is no longer open changes nothing. |

## Setup on Windows

- Each automatic step runs on its own background thread. After every event it attempts to save `setup-state.json`, unless reading the saved state failed at launch. A save error is logged; it does not roll back the runner.
- A step that panics fails with the reason `setup.fail.crashed`, "The check stopped unexpectedly.", and its slot is freed (R4).
- `os-version` reads the version from `RtlGetVersion` as `10.0.<build>`.
- `model-diarizer`, `model-parakeet` and `model-gigaam` each download their set through `delia-net` into `models\<set>\`, one set at a time in the order of setup R17, and report their progress at most every `progressIntervalMs`, each report a `setup-changed` event. A note that records or waits with an engine not installed asks for that engine's set first.
- `mic-test` and `system-audio-test` open their device, as below, for `probeSeconds` and keep only whether audio arrived and how loud it was. `mic-test` first reads whether microphone access is off, and then fails with the card's text without opening the device ([Microphone permission](#microphone-permission)).
- `disk-space` reads the free bytes on the data folder's volume. A failure shows both sizes in decimal gigabytes with one decimal, rounded down, written as the UI language writes them (`unit.gigabytes`).
- The window talks to the setup through these commands. They run off the main thread, because a change saves the state to disk. Each returns every step, and every change also sends the event `setup-changed`.

| Command | What it does |
|---|---|
| `setup_view()` | Returns the steps. |
| `setup_retry(id)` | Retries a failed step (R4). |
| `setup_skip(id)` | Skips a failed step or a waiting card (R5). |
| `setup_rerun(id)` | Runs a done or skipped step again (R6). |
| `setup_card_done(id)` | Completes a waiting card (R3). |

A step is `{"id", "state", "reason", "needsUser", "progress"}`, with the state names of the fixtures, the reason only on a failed step and the progress, from 0 to 1, only on a running step that reports it. The event `setup-changed` carries `{"seq", "steps"}`: every step, and a number that starts at 1 and grows with each change.

The window shows the steps only from `setup-changed`, because events and command answers can arrive out of order. It keeps the list with the highest `seq`. At startup it listens first, then calls `setup_view()`, whose answer is shown only until the first event arrives. It never shows a command's own answer.

## Notes commands and events

The window talks to the recorder, the notes and the settings through these commands, in `apps/windows/shell/src/notes.rs`. Every one runs off the main thread. Note action errors are localized and shown by the action controls. Initial list/detail/status requests do not have a user-facing error handler.

| Command | What it does |
|---|---|
| `notes_list()` | Returns `{"notes", "unreadable"}`: every note's header in list order (note R7, R15), with `audioKept` read from the note's folder at each call, as `{"id", "title", "startMs", "endMs", "startLocal", "status", "audioKept", "waitingFor"}`, where `waitingFor` is the setup step of the engine a note waits for ([Recording and transcription](../specs/recording.md) R30) or `null`, and how many note files could not be opened at launch. |
| `notes_get(id)` | Returns the note in the file schema ([Note file](../specs/note.md)): the one held in memory while it records or processes or after a failed save, else the one its file holds (note R15); `null` when no note has that id or its file can't be read. |
| `notes_status()` | Returns the recorder's status, the same shape as `recorder-status`. |
| `notes_start(into)` | Starts a recording in the meeting language, whether or not its engine is installed, and returns its note's id ([Recording and transcription](../specs/recording.md) R25, R30): the draft `into` names, when it is one, else a new note ([Note file](../specs/note.md) R14). The Notes page passes the open note when it is a draft, Home passes `null`. |
| `notes_stop()` | Stops the recording and hands the note to the runner. |
| `notes_pause()` | Pauses the recording: both devices close and the pause becomes silence on its timeline; a second Pause changes nothing ([Recording and transcription](../specs/recording.md) R36). |
| `notes_resume()` | Resumes the paused recording on the same note and timeline; refused with `record.error.no-audio` when neither source reopens, which leaves it paused, and changes nothing while recording (R36). |
| `notes_retry(id)` | Runs a failed note again. |
| `notes_retranscribe(id, language)` | Transcribes a ready note again with the engine of `auto` or `ru` (R32). |
| `notes_set_language(id, language)` | Changes a recording or failed note's language (R29); refused with the words of R30 when that language's engine is not installed. |
| `notes_export(id)` | Asks where with the Save As dialog and writes the Markdown; returns the path, or `null` when cancelled (note R9). |
| `settings_get()` | Returns the meeting language, `auto` or `ru`. |
| `settings_set_meeting_language(language)` | Saves the meeting language (R28). |

| Event | Payload |
|---|---|
| `notes-changed` | `{"id"}`: refresh the note and list. Sent for note updates, a skipped queued re-transcription, or a fully successful retention deletion (R31). It does not prove a successful save. |
| `notes-progress` | `{"id", "stage", "doneMs", "totalMs"}`, the stage `microphone`, `system`, `speakers` or `saving` (R2, R33). Auto's detection reports the microphone's progress too; when it switches to GigaAM (R29), the progress starts over. |
| `recorder-status` | `{"seq", "recording", "elapsedMs", "paused", "sources", "progress"}`: the recording's id or `null`, the elapsed time on its timeline, which counts a pause, whether it is paused (R36), and each source as `{"kind", "connected", "device", "level", "warnings"}` with `level` in permille. Sent every `monitorIntervalMs` while recording. |
| `open-note` | `{"id"}`: Open last note in the tray (R37): the window selects that note and shows Notes, as a click in the list and the sidebar does. Sent only while the window is open; a closed window is made again on `?note=<id>#notes`. A window being made by another Open at that moment shows where that Open makes it. |

`ui/tests/fixtures/events.json` holds one payload of each event; a shell test serializes the shell's types against it and the page's tests type-check against it. Events and command answers can arrive in either order: the window keeps the status with the highest `seq`. The shell allocates this number while serializing a status, after the recorder snapshot was read, so it orders serialization rather than capture. The window asks `notes_status()` again after a note change. Until its first `notes-progress` event, it shows the progress of the status answer: a note resumed at launch reports progress before the window listens. At each `notes-changed` it asks `notes_list()` again, and `notes_get(id)` when the note is the one the user picked last; when two answers of one kind cross, it keeps the answer to the newer ask.

## Audio devices

- Delia records through WASAPI in shared mode, with cpal, in each device's own format, and turns it into 16 kHz mono. The rate goes down through a Blackman-windowed sinc whose cutoff is 92 % of the output's Nyquist frequency, 32 taps up to 48 kHz and 32 more for every three input samples per output sample beyond, so a 12 kHz tone from a 96 or 192 kHz device is suppressed as from a 48 kHz one; the filter is computed when the device opens, not on the audio thread.
- The microphone is the default communications capture device, else the default capture device. The computer's sound is the loopback of the default communications playback device, else of the default playback device ([Recording and transcription](../specs/recording.md) R15). There is no device picker.
- The loopback hears the playback mix before the master volume. Whether it still hears it while the output is muted or at zero volume is not verified.
- While nothing plays, the loopback delivers no audio at all. The recording's timeline fills that time with silence (R13), and `system-audio-test` passes if the loopback opens and reports no stream error during the probe.
- WASAPI flags the first packet of every stream as a discontinuity. It is not an `interrupted` warning, because nothing came before it. A loopback that starts delivering again after `loopbackIdleMs` or more with no packet was idle — nothing was playing — so its discontinuity is not a warning either; a discontinuity while packets were flowing stays `interrupted`. cpal tells of a discontinuity on the audio thread itself, so that thread only marks it on the source's ring, with no lock, and the writer turns the mark into the warning at its next look, every `writerPollMs` and at Stop.
- While recording, Delia is registered for Windows' endpoint notifications (`IMMNotificationClient` on an `IMMDeviceEnumerator`), from Record, before the devices open, until Stop. A notification only marks the sources it may concern, on Windows' thread, with no lock, allocation or log. The recorder's check every `monitorIntervalMs`, which also reports the levels, asks for a marked source's default device; a source that records nothing asks each time `reopenAfterMs` allows another open. A stream error, a device that is gone or a default that moved reopens the source on the current default (R16). If the registration fails, every check asks for both devices.
- The microphone needs Windows Settings → Privacy & security → Microphone: "Microphone access" and "Let desktop apps access your microphone" on. With either off, the microphone is expected not to open — that path is not verified on real hardware — and `mic-test` then fails with `setup.fail.mic`, which names that page; Retry works once access is on. The computer's sound needs no permission.

## Speech chunk length

Parakeet decodes chunks of at most 14.96 s, `engines.parakeet.maxChunkSeconds` in `shared/config/speech.json` (239,360 samples, the Mac's length), and GigaAM chunks of at most 20 s ([Speech to text](../specs/speech.md) R2, R8). The Parakeet length was chosen among 14.96, 20 and 28 s with the [Windows speech bench](../development/hardware-tests.md#windows-speech-bench) and its `--max-chunk-seconds`, built from commit `db643b55d7fe48165005a74159f25a2b67f4c7dc` with a clean tree, on 2026-11-06, on an Intel Core Ultra 7 255H (16 logical processors, 4 sherpa-onnx threads) on AC power. The inputs are the meeting set, rebuilt and checked by `--verify-only` against the Windows pins, and the speech fixtures. Decoding is deterministic, so each engine, length and input ran once. Parakeet v3 (`parakeet-tdt-0.6b-v3-int8`, the installed set) decides. Parakeet Ultra, a community sherpa-onnx int8 export (`tpmaerk/parakeet-ultra-sherpa-onnx-int8` at `b86784a`) loaded with `--set-dir`, and GigaAM are measured for information.

Meeting word error rate per language, each language's errors over its normalized reference words (English 4,343, Spanish 3,426, Russian 3,882), with insertions / deletions / substitutions:

| Engine | Chunk | English | Spanish | Russian | Three-language mean |
|---|---:|---|---|---|---:|
| v3 | 14.96 s | 24.82 % (23 / 837 / 218) | 6.48 % (67 / 53 / 102) | 19.09 % (275 / 153 / 313) | 16.80 % |
| v3 | 20 s | 26.69 % (35 / 906 / 218) | 6.54 % (64 / 56 / 104) | 19.78 % (268 / 193 / 307) | 17.67 % |
| v3 | 28 s | 25.56 % (15 / 870 / 225) | 6.36 % (62 / 55 / 101) | 19.91 % (240 / 230 / 303) | 17.28 % |
| Ultra | 14.96 s | 20.10 % (14 / 610 / 249) | 5.78 % (54 / 51 / 93) | 17.83 % (281 / 121 / 290) | 14.57 % |
| Ultra | 20 s | 20.24 % (27 / 638 / 214) | 5.87 % (54 / 54 / 93) | 17.77 % (280 / 131 / 279) | 14.63 % |
| Ultra | 28 s | 19.39 % (14 / 637 / 191) | 5.58 % (53 / 52 / 86) | 17.80 % (272 / 123 / 296) | 14.25 % |
| GigaAM | 14.96 s | – | – | 19.71 % (524 / 62 / 179) | – |
| GigaAM | 20 s | – | – | 19.35 % (524 / 59 / 168) | – |
| GigaAM | 28 s | – | – | 18.08 % (479 / 64 / 159) | – |

The fixtures, as errors over normalized reference words: R7 allows 6 % on English and R10 at most 5 errors on Spanish; R11 counts the reference words matched in order, each starting within 0.5 s of its reference time.

| Engine | Chunk | English (R7) | Spanish (R10) | Russian (FLEURS) | Word times (R11) |
|---|---:|---|---|---|---|
| v3 | 14.96 s | 1/126 | 2/52 | 5/60 | 125/126, worst 0.21 s |
| v3 | 20 s | 2/126 | 2/52 | 6/60 | 124/126, worst 0.21 s |
| v3 | 28 s | 1/126 | 4/52 | 16/60 | 125/126, worst 0.21 s |
| Ultra | 14.96 s | 0/126 | 1/52 | 3/60 | 126/126, worst 0.21 s |
| Ultra | 20 s | 0/126 | 1/52 | 2/60 | 126/126, worst 0.21 s |
| Ultra | 28 s | 0/126 | 3/52 | 5/60 | 126/126, worst 0.21 s |
| GigaAM | 14.96, 20 and 28 s | – | – | 2/60 | – |

The R11 column comes from the bench's word times, aligned as `parakeet_times_the_words` aligns them. For v3 at 14.96 s and at 28 s the hardware tests `parakeet_reads_the_reference`, `parakeet_reads_the_spanish_reference` and `parakeet_times_the_words` give the same numbers and pass.

- v3 at 14.96 s has the lowest meeting mean and is best or level on every fixture. At 28 s, FLEURS Russian loses a whole sentence in its second chunk (8 of its 16 errors are deletions) and Spanish has 4 errors against the limit of 5.
- The meeting means move by under a point between lengths, and not steadily with the length: 20 s is the worst. They depend on where the cuts fall as much as on the length, so the fixtures and the length shared with the Mac weigh as much as the mean.
- Most of v3's English meeting errors are deletions at every length, 837 to 906 of 4,343 words, so its gap to the Mac's 18.42 % ([Mac](mac.md)) does not come from the chunk length.
- Ultra's meeting mean is lowest at 28 s, 0.31 points under 14.96 s, while its fixtures are better at 14.96 s and 20 s.
- GigaAM's Russian meetings measure 18.08 % at 28 s against 19.35 % at its 20 s, mostly fewer insertions; FLEURS Russian is 2 errors at every length.
- R2's cut fits a 14.96 s chunk: with `cut.searchSeconds` at 8, each cut falls in the chunk's last 8 s, so every chunk but the last is at least 7 s long.
- The real-time factors are not compared: other work shared the PC during the runs. v3's meeting runs decoded at 14.7, 23.2 and 12.2 times real time at 14.96, 20 and 28 s.

## Energy and idle

The rule is the Mac's ([Mac](mac.md)), for both apps. **Quiet** is Delia with no recording, no processing, no setup step or download running, and its window closed: in the tray and the pill, at rest. Then Delia runs no timer, no polling and no thread that wakes on its own; it only waits on messages and events. A window open is not quiet. Each measurement is the median of three runs, and no later change may make a baseline more than 20 % worse (`energy.worseLimit` in `shared/config/speech.json`) without a reason recorded with the new baseline.

### What is measured

`tools/windows-energy.py` ([The delia.py tool](../development/tools.md#the-windows-energy-tool)) measures `delia.exe` and every process it started, its WebView2 while the window is open, in a normal user session, without administrator rights:

- **Wakeups:** each thread's context switches, from the system's process snapshot (`NtQuerySystemInformation` with `SystemProcessInformation`), which any user may read. A thread that waits on messages or events switches only when one comes, so at rest each switch is a wakeup. With each thread go its name, the module its start address is in, its wait reason, and in how many one-second samples it woke, which tells a timer from a burst.
- **CPU:** each process's and thread's kernel and user time from the same snapshot, which Windows counts in clock ticks of 15.625 ms, and processor cycles (`CycleTime`, `QueryThreadCycleTime`), which it counts exactly.
- **Memory:** the private bytes (commit) of the process and its children at each sample and the largest of them, and each process's peak commit (`PeakPagefileUsage`) and peak working set.
- **Energy:** the Energy Meter Interface, which a normal user can read: on this PC the processor's RAPL counters `RAPL_Package0_PKG` (the package), `PP0` (the cores), `PP1` (the graphics) and `DRAM` (0 here). They cover the whole package, Delia and everything else running, so the result keeps them under `machine` as information, and the 20 % rule does not apply to them. On a PC whose meter does not open, the result says why.

Without administrator rights Windows gives no per-process energy: the Energy Estimation Engine's per-app estimates are in SRUM, which `powercfg /srumutil` reads only as administrator (as a normal user it ends with status 5, access denied), and which Windows writes about once an hour. Which timer or call woke a thread takes an ETW trace with stacks (Windows Performance Recorder, as administrator). Both are the owner's to run, by hand, when a wakeup needs more than its thread's name and module.

### How to measure

From the repository root, after `npm run tauri build -- --no-bundle` in `apps/windows/` from a clean tree, with no other Delia running, since a second launch hands over to it. Results go to `_prive\energy\<commit>\`, which git ignores; a result is never replaced.

1. Point `LOCALAPPDATA` at an empty temporary folder. In its `cloud.lazarev.delia\` put the `settings.json` of the UI run check below and a `setup-state.json` with `os-version` and `disk-space` done and the other five steps skipped, so nothing downloads and no device opens at launch.
2. Start `apps\windows\target\release\delia.exe` on a desktop of its own (`CreateDesktop`, then `CreateProcess` with that desktop in `lpDesktop`), so nothing shows on the screen and no input reaches it. Setup is complete, so Delia makes only its tray icon, for which that desktop has no taskbar: `delia.log` says `could not change the tray icon`.
3. **Quiet:** wait 60 s, then `python tools/windows-energy.py measure --pid <pid> --label quiet --output <folder>\quiet-<n>.json`, 10 minutes.
4. **Window open, idle:** start `delia.exe` again on that desktop; it hands over, and the first opens its window on Home. After 10 s, `measure --label window --seconds 60`. Close the window with `WM_CLOSE` and wait until no `msedgewebview2.exe` names the data folder's `EBWebView\`.
5. **Quiet after the window:** wait 60 s, then `measure --label after-window`, 10 minutes.
6. **Recording:** post `WM_HOTKEY` with id 1 to Delia's tray window, of the class `tray_icon_app`, the message the global shortcut brings. Delia records the real microphone and the computer's sound with its window closed, its pill shown. After 3 s, `measure --label recording --seconds 120`, then post it again to Stop. Play nothing; the recordings go with the temporary folder.
7. **Transcription:** in a new temporary folder, with `model-parakeet` and `model-gigaam` done and their sets in `models\` as hard links to a copy of the installed sets, and `model-diarizer` skipped, put a `note.json` left `recording`, its microphone received, in `notes\<id>\`, with a meeting WAV of `_prive\meetings\` copied as its `mic.wav`: `en-ami-en2004a.wav` (12 minutes) with the language `auto`, or `ru-kremlin-20230729.wav` (17 minutes) with `ru`. Start `delia.exe` on its own desktop: it transcribes the note at launch, as after a Stop ([Recording and transcription](../specs/recording.md) R22), and right away `measure --label english --until-ready <data folder>\notes\<id>\note.json --seconds 3600` (or `russian`) measures it from the launch to the ready note.
8. Three runs of each, each with its own launch and folder. `python tools/windows-energy.py compare --baseline <the baseline's results> --runs <the new results>` applies the 20 % rule to one label's metrics.

### Baselines

Measured on 2026-11-07 on the owner's PC: an Intel Core Ultra 7 255H with 16 logical processors and 31.4 GB of memory, Windows 11 Enterprise build 26300, on AC power, in a normal user session. The build is release, `npm run tauri build -- --no-bundle` from commit `7a7bf47ff2497386614c1b4301c1a5f6e0c0624c` with a clean tree, `delia.exe` SHA-256 `77ccc6d1a2d3439bf79c79598a81f53ac7840f3ede3eb772f88dc915360d9180`; the results are in `_prive\energy\7a7bf47ff2497386614c1b4301c1a5f6e0c0624c\` on that PC. Each figure is the median of three launches, the lowest and the highest in parentheses where they differ; the launches took turns, rest, English, Russian. Other work shared the PC throughout, the busiest of it Task Manager, another program's WebView2, Microsoft Defender (`MsMpEng.exe`) and the kernel (`System`), so CPU time, wall time and energy vary from run to run; wakeups do not.

| State | CPU time | Cycles | Context switches | Commit |
|---|---|---|---|---|
| Quiet, the window never opened, 10 minutes | 0 ms in every run | 4.1 million (3.7 to 8.3 million) | 18 (11 to 34), all in workers of ntdll's thread pool | 3.1 MB |
| Quiet after the window was open, 10 minutes | 16 ms (0 to 16) | 27 million (26 to 55 million) | 95 (91 to 106) | 6.7 MB |
| Window open, idle on Home, `delia.exe` and its WebView2 | 203 ms per minute (141 to 297) | 895 million per minute (889 million to 1.03 billion) | 2,298 per minute (2,137 to 2,364) | 191 MB (180 to 191) |
| Recording, the window closed, the island shown | 430 ms per minute (398 to 523) | 1.82 billion per minute (1.81 to 1.82 billion) | 15,617 per minute (15,597 to 15,809) | 16.1 MB (15.6 to 16.4) |

| Transcription, from the launch to the ready note | CPU time | Wall time | Peak commit | Package energy |
|---|---|---|---|---|
| English meeting, 12.0 minutes, language `auto` | 230.1 s (229.1 to 230.9) | 28.3 s (28.2 to 28.5) | 966 MB (965 to 966) | 861 J (860 to 916), 29.7 W |
| Russian meeting, 17.1 minutes, language `ru` | 234.0 s (233.2 to 235.0) | 27.2 s (27.1 to 27.4) | 337 MB (337 to 339) | 899 J (883 to 941), 32.7 W |

Commit is the largest private bytes of the process and its children at one sample, in MB of 1,048,576 bytes; for a transcription, the process's peak commit. Package energy is the whole processor package, every process on the PC: 10.5 W on average during the quiet intervals, the floor the others stand on; 10.7 W after the window, 10.2 W with it open and 11.9 W (11.4 to 12.7) while recording. A transcription's CPU time is about eight processors' worth of its wall time, spent in nine onnxruntime threads, three sessions of three, and the runner. The English run is Auto's path, Parakeet, whose first 20 s of speech also tell that the meeting is not Russian ([Recording and transcription](../specs/recording.md) R29); the Russian one is GigaAM.

### Wakeups at rest

Delia's own threads at rest are three: the main thread, which runs Tauri's event loop with `ControlFlow::Wait` and waits for messages (`WrUserRequest`); tao's wait thread, which waits for messages too and serves only `ControlFlow::WaitUntil`, which Tauri does not use; and `delia-notes`, the runner, which waits for its next job. None of them woke in any quiet interval with the window never opened; after the window was open, the main thread woke once in each run, 2 or 3 switches, for a reason not found. Delia's code and the crates that run at rest (tao 0.37.2, tray-icon 0.25.1, muda 0.20.0, wry 0.57.1, Tauri 2.12.5, its single-instance plugin 2.5.5) set no Win32 timer and no thread-pool timer or wait, apart from tray-icon's timer for the pointer leaving the icon. What woke at rest is Windows' and WebView2's:

- **ntdll's thread pool, at launch and every 5 minutes:** three workers (start `ntdll.dll+0x24990`) wake once each to exit about 25 to 30 s after the launch, when the pool's idle time runs out; the 60 s before the quiet interval covers them. Then, with the window never opened, workers start, run a few work items and exit later, 11 to 34 switches per 10 minutes. In a timeline run of one-second samples they came 300 and 600 s after the launch, and the power source and battery level did not change then. Delia queues no work there; a Windows component loaded in `delia.exe` does, and naming it takes an ETW trace with stacks.
- **After the window was open:** WebView2 and COM leave threads in `delia.exe` that wake on their own after the window and its WebView2 processes are gone. A thread of `combase.dll` (start `combase.dll+0x1121e0`) wakes every 64 s and exited within the 10 minutes in every run. WebView2's `MojoThread` (`EmbeddedBrowserWebView.dll`) woke 2, 10, 26, 58, 122 and 250 s after the close in the timeline run, each wait twice the one before, and was still there after 10 minutes. Thread-pool workers start and exit around them. Ending these takes WebView2 out of `delia.exe`: a WinUI window, or the window in a process of its own.
- **After a recording,** with the window never opened: the thread pool runs a few work items, at five moments in the 7 minutes of the timeline run, after the Windows audio components the recording used; no Delia thread wakes.
- **After a command from the window or the shortcut:** the tokio runtime Tauri starts at the first command keeps its workers, which did not wake at rest; a blocking thread wakes once to exit, after tokio's keep-alive of 10 s.
- **Window open, which is not quiet:** the main thread woke about 6 times a second, in every second, with no CPU time Windows counted, in the same seconds as the Text Services Framework's monitor thread in the WebView2 browser process (`msctfmonitor.dll`), which suggests that one but does not show it; Chromium's thread pools in the WebView2 processes wake most. A hidden desktop is not the input desktop, so text services may behave otherwise on the screen.
- **Recording, which is not quiet either:** the microphone's capture thread wakes at each WASAPI packet, about 100 times a second, and the loopback's not at all, as nothing played; each source's writer takes the ring every `writerPollMs` (100 ms), whether or not audio came, about 10 times a second; the recorder's watch and the live transcript wake every second, and the main thread about 5 times a second for the tray menu and the pill.

### Limits

- A thread that starts and exits between two one-second samples is not in the thread table; its CPU time and cycles are in its process's totals. A child process that starts and exits between two samples is not counted at all.
- CPU time comes in clock ticks of 15.625 ms, so a few short wakeups read 0 ms; cycles beside it count them.
- Over a baseline of 0, as quiet's CPU time, the 20 % rule fails on any increase. Quiet's context switches and cycles come from Windows' thread pool and spread widely between runs, 11 to 34 switches and 3.7 to 8.3 million cycles, so a quiet comparison that fails on them alone needs the thread table read before it counts as a regression.
- One PC, on AC power; battery power was not measured.
- On the hidden desktop Delia's tray icon is not shown, the pill and the window draw there, not on the screen, and the pill is no appbar.

## Build and run

Run these from `apps/windows/`. Node comes from `apps/windows/.nvmrc` and Rust from `apps/windows/rust-toolchain.toml`.

| Command | What it does |
|---|---|
| `node scripts/check-all.mjs` | Runs every check of the repository and the app, in CI's order, and stops at the first that fails, or when a crate passed no test ([Build](../operations/build.md)). Run it before every pull request: CI runs only the Linux checks on its own ([CI](../operations/ci.md)). |
| `npm ci` | Installs the npm packages pinned in `apps/windows/package-lock.json`. |
| `npm test` | Runs the front-end tests and the test of `scripts/test-counts.mjs` with `node --test`. |
| `npx svelte-check` | Type-checks the front end and its tests. |
| `npm run build` | Builds the front end into `dist` in `apps/windows/`. |
| `cargo test --workspace --locked` | Runs the Rust tests of every crate and the shell. |
| `npm run tauri build -- --debug --no-bundle` | Builds the front end and `target\debug\delia.exe` with the front end inside. |
| `npm run tauri build` | Builds the release `target\release\delia.exe` and its unsigned installer, `target\release\bundle\nsis\Delia_<version>_x64-setup.exe` ([Build](../operations/build.md#the-installer)). |
| `npm run tauri dev` | Runs Delia against the Vite dev server on port 5173. |

A plain `cargo build` makes a `delia.exe` that loads the dev server instead of its own front end; build with `npm run tauri build` to run it on its own.

Building `delia-speech`, which `cargo test --workspace --locked` does, needs `SHERPA_ONNX_ARCHIVE_DIR` to name a folder with the checked sherpa-onnx static archive: [Build](../operations/build.md) says how to set it up once.

After a change to `shared/strings/catalog.json`, run `python tools/delia.py strings` from the repository root to regenerate the string accessors.

### The UI run check

`scripts/ui-check.mjs` drives Delia's own page for one launch: it opens the Notes page, selects a note and waits for a line of its transcript, then takes a screenshot. With `--selected` it clicks nothing and waits for the Notes page with the note already selected, as a window made again after a close shows it. The clicks are DOM events sent through the WebView2 DevTools protocol, which answers only for a launch started with `WEBVIEW2_ADDITIONAL_BROWSER_ARGUMENTS=--remote-debugging-port=<port>`; no OS input is synthesized, and the script does not use UI Automation. The separate window checks below use UI Automation patterns. The whole check, from `apps/windows/` after `npm run tauri build -- --debug --no-bundle`, with no other Delia running, since a second launch hands over to it:

1. Point `LOCALAPPDATA` at an empty temporary folder. In its `cloud.lazarev.delia\` put `notes\1762070400000\note.json`, a copy of `shared/fixtures/note/valid/ready-call.json`, and a `setup-state.json` with all seven steps `skipped`, so nothing downloads and no device opens. A model step marked `done` runs again when its model files are missing. Add a `settings.json` of `{"version": 1, "meetingLanguage": "auto", "launchAtLoginRegistered": true}`, so the launch does not add itself to the user's Run key (launch at login above); if that key holds Delia's value turned on, the launch points it at the test build, so save the value first and put it back afterwards.
2. Set `WEBVIEW2_ADDITIONAL_BROWSER_ARGUMENTS=--remote-debugging-port=<port>` and start `target\debug\delia.exe`. Setup is complete, so it makes no window and stays in the tray.
3. Start it a second time: the second copy hands over to the first, which makes and shows its window, and exits.
4. Find the window through UI Automation by the first copy's process id; its name is `Delia`.
5. Run `node scripts/ui-check.mjs --port <port> --note 1762070400000 --line "Ставим релиз на пятницу." --shot <png>`. Non-ASCII lines go through `--line-file <utf8 file>`, whose first line is the one waited for, because Windows PowerShell 5.1 passes arguments in the system code page.
6. Every `msedgewebview2.exe` of the launch names the temporary data folder's `EBWebView\` in its `--user-data-dir`.
7. The reopen check, when the change touches the window: move and resize the window through UI Automation's TransformPattern, then close it through its WindowPattern. Within a few seconds no `msedgewebview2.exe` names that `EBWebView\` any more, and `delia.exe` still runs. Start `delia.exe` again: UI Automation finds the window at the same bounds and the selected note's lines in it, and `node scripts/ui-check.mjs --port <port> --note 1762070400000 --line "Ставим релиз на пятницу." --shot <png> --selected` passes. Moved and resized again, maximized through the WindowPattern, closed and started again, the window comes back maximized, and restoring it gives the bounds it was last moved to.
8. Two Opens while the window is made, when the change touches the window: with setup complete and Delia in the tray, start `delia.exe` twice 100 ms apart. The window shows, both launches hand over and exit, a third launch hands over too, and Delia still answers.
9. Stop the first copy by its process id. `delia.log` is in the data folder, empty when nothing failed.

The UI shows the recording state in Record/Stop, Pause/Resume and its source meters, the tray in its art and its menu, and the pill. `npm run tauri build` makes an unsigned per-user installer ([Build](../operations/build.md#the-installer)); no workflow builds, signs or publishes a release.
