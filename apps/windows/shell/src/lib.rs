//! The Windows app shell (design 6.2, 7.9, 7.11): startup, the main window, the tray and the guided setup.
//! Tauri commands only parse input, call a module and return.

mod appearance;
mod ask;
mod audio_copy;
mod calendar;
mod call;
#[cfg(target_os = "linux")]
#[path = "linux/child.rs"]
mod child;
mod collections;
#[cfg_attr(target_os = "linux", path = "linux/credentials.rs")]
mod credentials;
mod detection;
mod export;
mod fillers;
mod import;
#[cfg_attr(target_os = "linux", path = "linux/island.rs")]
mod island;
mod local_download;
mod local_engine;
#[cfg_attr(target_os = "linux", path = "linux/login.rs")]
mod login;
mod marks;
mod mcp;
mod microphone;
mod notes;
mod people;
#[cfg_attr(target_os = "linux", path = "linux/permissions.rs")]
mod permissions;
mod playback;
#[cfg_attr(target_os = "linux", path = "linux/recycle.rs")]
mod recycle;
mod retention;
mod search;
mod setup;
mod shortcuts;
pub use delia_strings as strings;
mod summary;
mod summary_auto;
mod summary_run;
#[cfg_attr(target_os = "linux", path = "linux/system.rs")]
mod system;
mod templates;
mod toast;
mod tray;
mod update;
mod vocabulary;
mod webhook;

use delia_core::log::log;
use delia_core::setup::SetupEvent;
use delia_store::DataDir;
use delia_store::notes::NoteStore;
use serde::Deserialize;
use setup::Setup;
#[cfg(windows)]
use std::os::windows::io::IntoRawHandle;
use std::path::{Path, PathBuf};
use std::sync::Mutex;
use std::sync::atomic::{AtomicBool, AtomicU64, Ordering};
use std::time::Duration;
use strings::s;
use tauri::{
    AppHandle, DragDropEvent, Emitter, Manager, RunEvent, Url, WebviewUrl, WebviewWindow,
    WebviewWindowBuilder, Window, WindowEvent,
};
#[cfg(windows)]
use windows_sys::Win32::System::Console::{STD_ERROR_HANDLE, SetStdHandle};
#[cfg(windows)]
use windows_sys::Win32::UI::WindowsAndMessaging::{
    GetWindowPlacement, MB_ICONERROR, MB_OK, MessageBoxW, SW_HIDE, SW_SHOWMAXIMIZED,
    SW_SHOWMINIMIZED, SetForegroundWindow, SetWindowPlacement, WINDOWPLACEMENT,
    WPF_RESTORETOMAXIMIZED,
};

/// The log in the data folder: Delia's error lines, a new file at each launch.
const LOG_FILE: &str = "delia.log";
/// The log of the launch before, kept so a restart after a crash keeps the lines that tell why.
const PREVIOUS_LOG_FILE: &str = "delia.previous.log";

pub fn run() {
    tauri::Builder::default()
        .plugin(tauri_plugin_single_instance::init(|app, args, _| {
            // A launch at login while Delia already runs hands over without a window (setup R18).
            if !login::is_login_launch(&args) {
                show_main(app)
            }
        }))
        .register_asynchronous_uri_scheme_protocol(playback::scheme(), |ctx, request, responder| {
            playback::serve(ctx.app_handle(), request, responder)
        })
        .invoke_handler(tauri::generate_handler![
            setup::setup_view,
            setup::setup_capture,
            setup::setup_retry,
            setup::setup_skip,
            setup::setup_rerun,
            setup::setup_card_done,
            notes::notes_list,
            notes::notes_get,
            notes::notes_start,
            notes::notes_new,
            notes::notes_audio_recycle,
            notes::notes_audio_left,
            notes::notes_stop,
            notes::notes_pause,
            notes::notes_resume,
            notes::notes_retry,
            notes::notes_export,
            notes::notes_status,
            notes::notes_retranscribe,
            search::notes_search,
            search::notes_people,
            notes::notes_insights,
            notes::notes_trash,
            marks::notes_marks,
            marks::notes_mark,
            vocabulary::vocabulary_get,
            vocabulary::vocabulary_set,
            collections::collections_get,
            collections::collections_change,
            import::import_get,
            import::notes_import_choose,
            playback::notes_save_clip,
            fillers::fillers_get,
            fillers::fillers_set,
            retention::retention_get,
            audio_copy::audio_copy_get,
            audio_copy::audio_copy_choose,
            audio_copy::audio_copy_clear,
            audio_copy::audio_copy_note,
            audio_copy::audio_copy_retry,
            retention::retention_set,
            notes::notes_audio_kept,
            notes::notes_stopped,
            notes::notes_losses,
            summary::summary_key_status,
            summary::summary_key_set,
            summary::summary_key_clear,
            summary::summary_engines,
            summary::summary_engine_choose,
            webhook::webhook_get,
            webhook::webhook_set,
            webhook::webhook_clear,
            webhook::webhook_test,
            webhook::notes_webhook,
            summary::summary_open_mail,
            summary::summary_open_key_page,
            templates::summary_templates,
            templates::summary_template_add,
            templates::summary_template_edit,
            templates::summary_template_delete,
            templates::summary_template_default,
            summary::summary_engine_edit,
            summary::summary_check,
            summary::summary_auto_set,
            local_download::summary_local,
            local_download::summary_local_remove,
            local_download::summary_local_download,
            local_download::summary_local_use,
            summary_run::notes_summary,
            summary_run::notes_summarize,
            summary_run::notes_follow_up,
            summary_run::notes_summary_cancel,
            summary_run::notes_title,
            summary_run::notes_summary_tick,
            ask::ask_plan,
            calendar::calendar_get,
            calendar::calendar_page_open,
            calendar::calendar_page,
            calendar::calendar_page_closed,
            people::notes_events,
            calendar::calendar_set_client,
            calendar::calendar_set_link,
            calendar::calendar_connect,
            calendar::calendar_cancel,
            calendar::calendar_disconnect,
            ask::ask_send,
            ask::ask_cancel,
            ask::brief_plan,
            ask::brief_send,
            mcp::mcp_get,
            people::notes_meeting,
            people::notes_attendees,
            people::notes_set_attendees,
            mcp::mcp_set,
            mcp::mcp_connect,
            notes::notes_set_my_notes,
            notes::notes_rename,
            notes::notes_merge_speakers,
            notes::notes_rename_speaker,
            notes::notes_unmerge_speakers,
            notes::notes_edit_line,
            login::login_get,
            login::login_set,
            login::login_open_startup_apps,
            permissions::permissions_check,
            permissions::permissions_open_settings,
            shortcuts::shortcut_get,
            shortcuts::shortcut_set,
            shortcuts::shortcut_capture,
            island::pill_get,
            island::pill_set,
            island::pill_mode_get,
            island::pill_mode_set,
            toast::toast_get,
            toast::toast_set,
            microphone::microphone_get,
            microphone::microphone_set,
            microphone::call_sound_get,
            microphone::call_sound_set,
            microphone::tip_headphones,
            microphone::tip_headphones_hide,
            appearance::appearance_get,
            appearance::theme_set,
            appearance::language_set,
            detection::detection_get,
            detection::detection_set,
            detection::record_meetings_set,
            update::update_get,
            update::update_auto_set,
            update::update_check,
            update::update_install,
        ])
        .on_window_event(|window, event| match event {
            // Closing destroys the window and its WebView2, which hold about 170 MB even hidden; Delia stays in the
            // tray, and Open makes the window again where this one was. The page's close listener holds the close
            // until My notes are saved, then destroys the window itself (note R12).
            WindowEvent::CloseRequested { .. } => {
                // Note R17: from here a move its page asks for is refused, so a delete's notice that ends during the
                // close, by the close button or by Quit, moves nothing.
                if let Some(state) = window.try_state::<MainWindow>() {
                    state.windows.close_began();
                    ask::window_gone(state.windows.last());
                }
                keep_closed(window);
                destroy_after(window, close_save_wait());
            }
            // Import R5: files dropped on the window become notes, one at a time.
            WindowEvent::DragDrop(DragDropEvent::Drop { paths, .. }) => {
                import::add(window.app_handle(), paths.clone());
            }
            WindowEvent::Destroyed => {
                // Calendar R16: the Meetings page that showed in it is gone, though it said nothing.
                calendar::main_window_gone(window.app_handle());
                // A window closed while Settings recorded a new combination gives the old one back (shortcuts R5).
                let number = window
                    .try_state::<MainWindow>()
                    .map_or(0, |state| state.windows.last());
                shortcuts::window_gone(window.app_handle(), number);
                if window
                    .try_state::<MainWindow>()
                    .is_some_and(|state| state.quitting.load(Ordering::SeqCst))
                {
                    window.app_handle().exit(0);
                }
            }
            _ => {}
        })
        .setup(|app| {
            // Design 7.11: nothing at startup dies silently. A failure that stops the launch says why in a dialog;
            // a window that fails to build is only logged (`show_window`), as the tray opens it again.
            if let Err((key, text)) = start(app) {
                startup_failed(key, &text);
            }
            Ok(())
        })
        .build(tauri::generate_context!())
        .unwrap_or_else(|e| {
            startup_failed("error.unexpected", &s::error_unexpected(&e.to_string()))
        })
        .run(|app, event| {
            // Quit: the pill goes with everything it holds (R40).
            if let RunEvent::Exit = event {
                island::quit();
                // Updates R4: last, once everything is saved.
                update::at_exit(app);
            }
            if let RunEvent::ExitRequested { code, api, .. } = &event {
                if code.is_none() {
                    // The last window closed: Delia stays in the tray. Quit (`app.exit(0)`) carries a code.
                    api.prevent_exit();
                } else if let Some(notes) = app.try_state::<notes::NotesState>() {
                    // Quit during a call stops it as Stop does: the WAVs are finished and the note is saved as
                    // processing, so its transcript runs at the next launch (R22).
                    let _ = notes.notes.stop();
                    // A recording a Stop took before is still being saved: Delia exits once it is, waiting off this
                    // thread, which that save may need.
                    if notes.notes.is_ending() {
                        api.prevent_exit();
                        let (app, code) = (app.clone(), code.unwrap_or_default());
                        std::thread::spawn(move || {
                            app.state::<notes::NotesState>().notes.wait_ended();
                            app.exit(code);
                        });
                    }
                }
            }
        });
}

/// What a launch opens: the data folder and its note store, the setup state, the notes, the tray and the global
/// shortcut, then the window when it opens at launch; then setup starts. An error is the catalog key of its message,
/// for the log, and the text of the dialog that says why the launch stops. Only the first copy gets here: a second
/// launch hands over in the single-instance plugin and exits before it touches the data folder, so the running copy's
/// log and temp files stay as they are.
fn start(app: &mut tauri::App) -> Result<(), (&'static str, String)> {
    // Before any window shows: the id the installer's Start menu shortcut carries, which the ready notification
    // shows under (recording R44).
    toast::identify(&app.config().identifier);
    let dir = DataDir::system().map_err(|e| {
        (
            "error.data-folder",
            data_folder_text(&app.config().identifier, &e),
        )
    })?;
    log_to_data_folder(&dir);
    // Updates R3: an update downloaded earlier is installed before anything opens; its installer starts Delia again.
    let args = std::env::args().collect::<Vec<_>>();
    if update::at_launch(dir.root(), login::is_login_launch(&args)) {
        std::process::exit(0);
    }
    let store = open_store(&dir).map_err(|text| ("error.notes-folder", text))?;
    let models = dir.root().join("models");
    let notes_dir = DataDir::at(dir.root().to_path_buf()).map_err(|e| {
        let text = s::error_data_folder(&dir.root().display().to_string(), &e.to_string());
        ("error.data-folder", text)
    })?;
    let data = dir.root().to_path_buf();
    // Summary R28: the program of the engine on this PC, beside delia.exe, and its file in the data folder.
    let resource = app
        .path()
        .resource_dir()
        .map_err(|_| ("error.unexpected", s::error_unexpected("resources")))?;
    local_engine::init(&data, &resource);
    let setup = Setup::new(dir).map_err(|e| ("error.unexpected", s::error_unexpected(&e)))?;
    let complete = setup.is_complete();
    app.manage(setup);
    app.manage(MainWindow {
        data,
        closed: Mutex::default(),
        building: AtomicBool::new(false),
        quitting: AtomicBool::new(false),
        windows: WindowNumbers::default(),
        setup_complete_at_launch: complete,
    });
    // The notes open after the setup state: their runner then finds the models setup reports installed.
    app.manage(notes::open(app.handle(), models, store, notes_dir));
    // Recording R47: the copies owed, asked again once the notes are open.
    audio_copy::start(app.handle());
    // Collections R3: notes saved ready while the notes opened are sorted now, then summarized (summary R24).
    collections::notes_opened(app.handle());
    summary_auto::notes_opened(app.handle());
    // Summary R30: once the notes are open, the download goes on, or starts, at each launch, after a Download and use
    // of an earlier build is taken into the settings.
    local_download::start(app.handle());
    app.manage(import::Importer::default());
    // The tray after the notes: its menu reads the last note (recording R37).
    tray::create(app).map_err(|e| ("error.unexpected", s::error_unexpected(&e.to_string())))?;
    // The global shortcut on the tray's window, whatever setup's state and whether a window opens (shortcuts R3).
    shortcuts::open(app.handle())
        .map_err(|e| ("error.unexpected", s::error_unexpected(&e.to_string())))?;
    // The pill, while its switch is on (recording R40).
    island::start(app.handle());
    // Meeting detection, while its switch is on (detection R6).
    detection::follow(app.handle());
    // The calendar's reads, while one is connected (calendar R9).
    app.manage(calendar::CalendarState::open());
    #[cfg(target_os = "linux")]
    calendar::restore(app.handle());
    #[cfg(windows)]
    calendar::start(app.handle());
    // Every launch by the user opens the window, on the first run's draft while setup is not complete (setup R13). A
    // launch at login makes neither the window nor a draft (R18); the first Open does.
    if opens_at_launch(&args) {
        show_main(app.handle());
    }
    app.state::<Setup>().apply(app.handle(), SetupEvent::Start);
    update::start(app.handle());
    Ok(())
}

/// The note store in the data folder; a notes folder that can't be made is named, as the notes folder, with the OS
/// error (design 7.11).
fn open_store(dir: &DataDir) -> Result<NoteStore, String> {
    NoteStore::open(dir).map_err(|e| {
        s::error_notes_folder(
            &NoteStore::folder_in(dir).display().to_string(),
            &e.to_string(),
        )
    })
}

/// A launch that can't go on: the reason in a native dialog, its catalog key in the log, then Delia quits (design
/// 7.11). The dialog may name the folder and what Windows said; the log holds neither (docs/architecture/privacy.md).
fn startup_failed(key: &'static str, text: &str) -> ! {
    log("Delia could not start", &[("reason", &key)]);
    error_dialog(text);
    std::process::exit(1);
}

/// Points the process's error output at `delia.log` in the data folder. A tray app has no console, so without it
/// every error line was lost. The lines hold only what `delia_core::log` takes: codes, kinds, counts and durations.
fn log_to_data_folder(dir: &DataDir) {
    let Ok(file) = new_log(dir.root()) else {
        return; // no log is better than no app
    };
    // SAFETY: the handle is an open file handle that is never closed, so it stays valid for the whole process.
    #[cfg(windows)]
    unsafe {
        SetStdHandle(STD_ERROR_HANDLE, file.into_raw_handle())
    };
    #[cfg(target_os = "linux")]
    {
        use std::os::fd::AsRawFd;
        // SAFETY: dup2 duplicates this open descriptor; File closes only the original.
        unsafe { libc::dup2(file.as_raw_fd(), libc::STDERR_FILENO) };
    }
}

/// A new `delia.log` in `dir`, the one of the launch before moved to `delia.previous.log`.
fn new_log(dir: &Path) -> std::io::Result<std::fs::File> {
    let log = dir.join(LOG_FILE);
    // No log yet on the first launch; a log that can't be moved is replaced, as no log is better than no app.
    let _ = std::fs::rename(&log, dir.join(PREVIOUS_LOG_FILE));
    std::fs::File::create(log)
}

/// The main window's WebView2 profile folder, and what a closed window leaves for the next one, in memory only.
struct MainWindow {
    /// The data folder. Tauri's default is the same folder in normal use, but found through the known folder rather
    /// than `LOCALAPPDATA`, so a test launch with its own `LOCALAPPDATA` would write its profile into the real one.
    data: PathBuf,
    closed: Mutex<Closed>,
    /// Whether a window is being made. WebView2 runs Windows messages while it starts, so a second Open can come in
    /// on the same thread in the middle; a second build there would wait forever on the first.
    building: AtomicBool,
    /// Whether Quit is closing the window, after which Delia exits.
    quitting: AtomicBool,
    windows: WindowNumbers,
    /// Whether setup was complete at launch: the page then leaves Setup out of its sidebar and never says Ready
    /// (setup R13).
    setup_complete_at_launch: bool,
}

/// The numbers of the windows: of the one made last, which its page sends with its shortcut commands (shortcuts R5)
/// and its moves to the Recycle Bin, and of the last whose close began (note R17).
#[derive(Default)]
struct WindowNumbers {
    made: AtomicU64,
    closing: AtomicU64,
}

impl WindowNumbers {
    /// A window is made: its number.
    fn made(&self) -> u64 {
        self.made.fetch_add(1, Ordering::SeqCst) + 1
    }

    /// The number of the window made last.
    fn last(&self) -> u64 {
        self.made.load(Ordering::SeqCst)
    }

    /// The close of the window made last began, by its close button or by Quit, which closes it.
    fn close_began(&self) {
        self.closing.fetch_max(self.last(), Ordering::SeqCst);
    }

    /// Ask R3: only a click from the current window, before its close began.
    fn open(&self, window: u64) -> bool {
        self.last() == window && window > self.closing.load(Ordering::SeqCst)
    }

    /// Note R17: whether the page of window `window` may still move a note to the Recycle Bin: not once that window's
    /// close began, so a delete's notice that ends during a close or a Quit moves nothing; nor a page with no number (0).
    fn trash_allowed(&self, window: u64) -> bool {
        window > self.closing.load(Ordering::SeqCst)
    }
}

/// Note R17: `WindowNumbers::trash_allowed` for the page of window `window`.
pub(crate) fn trash_allowed(app: &AppHandle, window: u64) -> bool {
    app.try_state::<MainWindow>()
        .is_some_and(|state| state.windows.trash_allowed(window))
}

/// How long a close waits for the page to save My notes before the window is destroyed anyway (note R12).
fn close_save_wait() -> Duration {
    #[derive(Deserialize)]
    #[serde(rename_all = "camelCase")]
    struct Config {
        close_save_wait_ms: u64,
    }
    let config: Config = serde_json::from_str(include_str!("../../../../shared/config/notes.json"))
        .expect("shared/config/notes.json holds closeSaveWaitMs; a test reads it");
    Duration::from_millis(config.close_save_wait_ms)
}

/// Destroys the window after `wait`, so a page that never answers a close still loses it: a close never hangs. The
/// handle names this window only, so a window made again in the meantime is not touched.
fn destroy_after(window: &Window, wait: Duration) {
    let later = window.clone();
    let waiting = std::thread::Builder::new()
        .name("delia-close".into())
        .spawn(move || {
            std::thread::sleep(wait);
            let _ = later.destroy();
        });
    if let Err(e) = waiting {
        log(
            "could not wait for the page to save before the close",
            &[("error", &e)],
        );
        let _ = window.destroy();
    }
}

/// Quit from the tray: the window closes first, so the page saves My notes (note R12), and Delia exits once it is
/// destroyed; with no window, at once.
fn quit(app: &AppHandle) {
    app.state::<MainWindow>()
        .quitting
        .store(true, Ordering::SeqCst);
    match app.get_webview_window("main") {
        Some(window) if window.close().is_ok() => {}
        _ => app.exit(0),
    }
}

/// What the window last closed leaves for the next one.
#[derive(Clone, Default)]
struct Closed {
    /// Its URL: its page in the hash and its selected note in the query (`apps/windows/ui/src/lib/view.ts`).
    url: Option<Url>,
    /// Its place from Windows: where it stood restored, in workspace coordinates, which Restore takes it back to also
    /// when it was closed maximized or minimized.
    #[cfg(windows)]
    placement: Option<WINDOWPLACEMENT>,
    /// Whether it was shown maximized, or minimized from maximized.
    maximized: bool,
}

/// Keeps the URL of the window being closed and its place, for the next one.
fn keep_closed(window: &Window) {
    let webview = window.app_handle().get_webview_window(window.label());
    let url = webview.and_then(|webview| webview.url().ok());
    let state = window.state::<MainWindow>();
    let mut closed = state.closed.lock().unwrap();
    if url.is_some() {
        closed.url = url;
    }
    #[cfg(windows)]
    if let Some(placement) = placement_of(window) {
        closed.maximized = shown_maximized(&placement);
        closed.placement = Some(placement);
    }
    #[cfg(target_os = "linux")]
    {
        closed.maximized = window.is_maximized().unwrap_or(false);
    }
}

#[cfg(windows)]
fn placement_of(window: &Window) -> Option<WINDOWPLACEMENT> {
    let hwnd = window.hwnd().ok()?;
    // SAFETY: a zeroed WINDOWPLACEMENT is valid plain data, and GetWindowPlacement only writes into it.
    let mut placement: WINDOWPLACEMENT = unsafe { std::mem::zeroed() };
    placement.length = std::mem::size_of::<WINDOWPLACEMENT>() as u32;
    // SAFETY: the handle is this live window's, and the struct carries its own length.
    (unsafe { GetWindowPlacement(hwnd.0, &mut placement) } != 0).then_some(placement)
}

/// Whether a window with this placement was shown maximized, or minimized from maximized.
#[cfg(windows)]
fn shown_maximized(placement: &WINDOWPLACEMENT) -> bool {
    placement.showCmd == SW_SHOWMAXIMIZED as u32
        || (placement.showCmd == SW_SHOWMINIMIZED as u32
            && placement.flags & WPF_RESTORETOMAXIMIZED != 0)
}

/// A new main window, hidden, at the path `at` or else where the closed one was; `None` when one is already being
/// made, which then shows itself as its caller does.
fn main_window(app: &AppHandle, at: Option<String>) -> tauri::Result<Option<WebviewWindow>> {
    // None before the startup stored it, as while a startup error's dialog waits and a second launch hands over.
    let Some(state) = app.try_state::<MainWindow>() else {
        return Ok(None);
    };
    if state.building.swap(true, Ordering::SeqCst) {
        return Ok(None);
    }
    let made = make_window(app, &state, at);
    state.building.store(false, Ordering::SeqCst);
    made.map(Some)
}

/// The window from tauri.conf.json, hidden, at the path `at` or else where the closed one was: at its URL
/// (`window_path`), and at its place on the screen. Its WebView2 profile, `EBWebView`, goes in the data folder.
fn make_window(
    app: &AppHandle,
    state: &MainWindow,
    at: Option<String>,
) -> tauri::Result<WebviewWindow> {
    let number = state.windows.made();
    let closed = state.closed.lock().unwrap().clone();
    let path = at.unwrap_or_else(|| {
        window_path(
            closed.url.as_ref(),
            app.state::<Setup>().technical_complete(),
            || notes::first_run_draft(app),
        )
    });
    let mut config = app.config().app.windows[0].clone();
    config.url = WebviewUrl::App(path.into());
    let window = WebviewWindowBuilder::from_config(app, &config)?
        .title(s::app_name())
        .initialization_script(page_globals(
            &s::app_language(),
            state.setup_complete_at_launch,
            number,
        ))
        .data_directory(state.data.clone())
        .on_page_load(move |_, payload| {
            if matches!(payload.event(), tauri::webview::PageLoadEvent::Started) {
                ask::window_gone(number);
            }
        })
        .build()?;
    // The event can arrive after a replacement was built. Keep the number of this window.
    window.on_window_event(move |event| {
        if matches!(event, WindowEvent::Destroyed) {
            ask::window_gone(number);
        }
    });
    // Settings in this window may record a new combination (shortcuts R5).
    shortcuts::window_made(app, number);
    #[cfg(windows)]
    if let (Some(mut placement), Ok(hwnd)) = (closed.placement, window.hwnd()) {
        // Still hidden: shown later where it stood. Windows moves a place on a monitor unplugged since the close back
        // onto the screen.
        placement.showCmd = SW_HIDE as u32;
        placement.flags = 0;
        // SAFETY: the handle is the window just built, and the placement came from GetWindowPlacement.
        unsafe { SetWindowPlacement(hwnd.0, &placement) };
    }
    // A hidden window takes this when it is shown.
    if closed.maximized {
        window.maximize()?;
    }
    Ok(window)
}

/// Whether the window opens at launch: at every launch by the user, whatever setup's state (setup R13), never at
/// login, which starts in the tray (R18).
fn opens_at_launch(args: &[String]) -> bool {
    !login::is_login_launch(args)
}

/// What the page reads before it starts: the shell's language, in which it words itself
/// (docs/development/strings.md), not the WebView's own, whether setup was complete at launch (setup R13), and its
/// window's number, which it sends with its shortcut commands (shortcuts R5).
fn page_globals(language: &str, setup_complete_at_launch: bool, window: u64) -> String {
    format!(
        "globalThis.deliaPlatform = \"{}\"; globalThis.deliaLanguage = {}; globalThis.deliaSetupCompleteAtLaunch = {setup_complete_at_launch}; globalThis.deliaWindow = {window};",
        std::env::consts::OS,
        serde_json::Value::from(language)
    )
}

/// Where a new window opens: at the closed window's query and hash, so on its page with its note selected; with no
/// window closed yet, on Home once setup is complete, else on the first run's draft in Notes (setup R13, note R14),
/// or on Setup when `draft` could not make one.
fn window_path(
    closed: Option<&Url>,
    setup_complete: bool,
    draft: impl FnOnce() -> Option<String>,
) -> String {
    match closed {
        Some(url) => {
            let query = url.query().map(|q| format!("?{q}")).unwrap_or_default();
            let hash = url.fragment().map(|f| format!("#{f}")).unwrap_or_default();
            format!("index.html{query}{hash}")
        }
        None if setup_complete => "index.html".into(),
        None => match draft() {
            Some(id) => note_path(&id),
            None => "index.html#setup".into(),
        },
    }
}

/// The window's path on a note in Notes (`apps/windows/ui/src/lib/view.ts`).
fn note_path(id: &str) -> String {
    format!("index.html?note={id}#notes")
}

/// Shows, restores and focuses the main window, made again if it was closed: from the tray, and when Delia is
/// launched a second time.
fn show_main(app: &AppHandle) {
    show_window(app, None);
}

/// Calendar R12: the window on Home, where a heads-up's meetings each have their Record. An open window goes there as a
/// click in the sidebar does; a closed one is made again on it.
pub(crate) fn show_home(app: &AppHandle) {
    if app.get_webview_window("main").is_some() {
        let _ = app.emit("open-home", ());
    }
    show_window(app, Some("index.html#home".into()));
}

/// Open last note (recording R37): the window on that note in Notes. An open window goes there as a click in its list
/// does, so the My notes it leaves are saved (note R12); a closed one is made again on it.
pub(crate) fn show_note(app: &AppHandle, id: &str) {
    if app.get_webview_window("main").is_some() {
        let _ = app.emit("open-note", &notes::Changed { id });
    }
    show_window(app, Some(note_path(id)));
}

/// Shows, restores and focuses the main window, made again at the path `at`, or where the closed one was, if it was
/// closed.
fn show_window(app: &AppHandle, at: Option<String>) {
    let window = match app.get_webview_window("main") {
        Some(window) => window,
        None => match main_window(app, at) {
            Ok(Some(window)) => window,
            // Another Open is making the window, and shows it when it is made.
            Ok(None) => return,
            // Its text can name the data folder: the log holds none of it.
            Err(_) => {
                log("could not open the window", &[]);
                return;
            }
        },
    };
    let _ = window.unminimize();
    let _ = window.show();
    // Not Tauri's set_focus: when Windows refuses the foreground, tao presses and releases Alt with SendInput, which
    // lands in whatever program the user is in. Refused, the window's taskbar button flashes instead.
    #[cfg(windows)]
    if let Ok(hwnd) = window.hwnd() {
        // SAFETY: the handle is this live window's.
        unsafe { SetForegroundWindow(hwnd.0) };
    }
    #[cfg(target_os = "linux")]
    let _ = window.set_focus();
}

/// Nothing works without the data folder: the dialog names it and the OS error (design 7.11).
#[cfg(windows)]
fn data_folder_text(identifier: &str, error: &std::io::Error) -> String {
    let base = std::env::var_os("LOCALAPPDATA")
        .filter(|v| !v.is_empty())
        .unwrap_or_else(|| "%LOCALAPPDATA%".into());
    let folder = PathBuf::from(base).join(identifier);
    s::error_data_folder(&folder.display().to_string(), &error.to_string())
}

/// A native error dialog with no owner window, for what has no window to say it in.
#[cfg(windows)]
fn error_dialog(text: &str) {
    let text: Vec<u16> = text.encode_utf16().chain([0]).collect();
    let caption: Vec<u16> = s::app_name().encode_utf16().chain([0]).collect();
    // SAFETY: both buffers are NUL-terminated UTF-16 that outlive the call; the dialog has no owner window.
    unsafe {
        MessageBoxW(
            std::ptr::null_mut(),
            text.as_ptr(),
            caption.as_ptr(),
            MB_OK | MB_ICONERROR,
        )
    };
}

/// A native owner handle on Windows; Linux dialogs use the desktop portal.
fn dialog_owner(app: &AppHandle) -> isize {
    #[cfg(windows)]
    {
        app.get_webview_window("main")
            .and_then(|window| window.hwnd().ok())
            .map_or(0, |hwnd| hwnd.0 as isize)
    }
    #[cfg(target_os = "linux")]
    {
        let _ = app;
        0
    }
}

#[cfg(target_os = "linux")]
fn error_dialog(text: &str) {
    rfd::MessageDialog::new()
        .set_title(s::app_name())
        .set_description(text)
        .set_level(rfd::MessageLevel::Error)
        .show();
}

#[cfg(target_os = "linux")]
fn data_folder_text(identifier: &str, error: &std::io::Error) -> String {
    let base = std::env::var_os("XDG_DATA_HOME")
        .map(PathBuf::from)
        .filter(|p| p.is_absolute())
        .or_else(|| std::env::var_os("HOME").map(|p| PathBuf::from(p).join(".local/share")));
    let folder = base
        .map(|p| p.join(identifier))
        .unwrap_or_else(|| PathBuf::from(identifier));
    s::error_data_folder(&folder.display().to_string(), &error.to_string())
}

#[cfg(test)]
mod tests {
    use super::{
        LOG_FILE, PREVIOUS_LOG_FILE, WindowNumbers, close_save_wait, new_log, open_store,
        opens_at_launch, page_globals, window_path,
    };
    use crate::strings::s;
    use delia_store::DataDir;
    use std::io::Write;
    use tauri::Url;
    #[cfg(windows)]
    use windows_sys::Win32::UI::WindowsAndMessaging::{
        SW_SHOWMAXIMIZED, SW_SHOWMINIMIZED, SW_SHOWNORMAL, WINDOWPLACEMENT, WPF_RESTORETOMAXIMIZED,
    };

    // spec: note R17. A delete's notice that ends while its window closes, by the close button or by Quit (which closes
    // the window, so both reach CloseRequested), moves nothing; the window made again moves notes as before.
    #[test]
    fn a_close_or_quit_during_a_delete_notice_moves_nothing() {
        let windows = WindowNumbers::default();
        assert!(!windows.trash_allowed(0), "a page with no number");
        let first = windows.made();
        assert_eq!(first, 1);
        assert!(windows.trash_allowed(first), "the first window, open");
        windows.close_began();
        assert!(
            !windows.trash_allowed(first),
            "its close began: the notice ending then moves nothing"
        );
        let second = windows.made();
        assert_eq!(windows.last(), second);
        assert!(!windows.open(0) && !windows.open(first) && !windows.open(second + 1));
        assert!(windows.open(second));
        assert!(windows.trash_allowed(second), "the window made again");
        assert!(
            !windows.trash_allowed(first),
            "the closed window's page, still refused"
        );
    }

    // A window closed maximized, or minimized from maximized, comes back maximized; Restore then takes it to the
    // placement's restored place, kept whatever the window's state at the close.
    #[test]
    #[cfg(windows)]
    fn a_window_closed_maximized_comes_back_maximized() {
        use super::shown_maximized;
        let placement = |show: i32, flags: u32| {
            // SAFETY: plain data, as GetWindowPlacement fills it.
            let mut p: WINDOWPLACEMENT = unsafe { std::mem::zeroed() };
            p.showCmd = show as u32;
            p.flags = flags;
            p
        };
        assert!(shown_maximized(&placement(SW_SHOWMAXIMIZED, 0)));
        assert!(shown_maximized(&placement(
            SW_SHOWMINIMIZED,
            WPF_RESTORETOMAXIMIZED
        )));
        assert!(!shown_maximized(&placement(SW_SHOWMINIMIZED, 0)));
        assert!(!shown_maximized(&placement(SW_SHOWNORMAL, 0)));
    }

    // The page keeps its page in the hash and the selected note in the query (ui/src/lib/view.ts).
    #[test]
    fn a_window_made_again_opens_where_the_closed_one_was() {
        let closed =
            Url::parse("http://tauri.localhost/index.html?note=1762070400000#notes").unwrap();
        let no_draft =
            || -> Option<String> { panic!("only a first window of a first run makes a draft") };
        assert_eq!(
            window_path(Some(&closed), true, no_draft),
            "index.html?note=1762070400000#notes"
        );
        assert_eq!(
            window_path(Some(&closed), false, no_draft),
            "index.html?note=1762070400000#notes",
            "the closed window's page and note: during the first run, its draft and the text typed in it"
        );
        let home = Url::parse("http://tauri.localhost/").unwrap();
        assert_eq!(window_path(Some(&home), false, no_draft), "index.html");
        // No window was closed yet, and setup is complete: Home.
        assert_eq!(window_path(None, true, no_draft), "index.html");
    }

    // spec: setup R13 R15, speech R12
    #[test]
    fn after_an_update_that_changes_the_engines_set_a_window_opens_on_home() {
        use crate::setup::tests::{earlier_sets, saved_complete};
        let complete = crate::setup::launch_runner(&saved_complete(), earlier_sets)
            .unwrap()
            .is_complete();
        assert_eq!(
            window_path(None, complete, || panic!("no draft once setup is complete")),
            "index.html"
        );
    }

    // spec: setup R13, note R14
    #[test]
    fn a_pending_assistant_invitation_never_creates_an_extra_draft_after_technical_setup() {
        use crate::setup::{
            technical_complete,
            tests::{earlier_sets, saved_complete},
        };
        let mut saved = saved_complete();
        saved.remove("ai-assistants");
        saved.insert(
            "ai-assistants-introduced".into(),
            delia_core::setup::StepState::Done,
        );
        let runner = crate::setup::launch_runner(&saved, earlier_sets).unwrap();
        assert!(!runner.is_complete());
        assert_eq!(
            window_path(None, technical_complete(&runner.states()), || panic!(
                "no new draft"
            )),
            "index.html"
        );
    }

    // spec: setup R13, note R14
    #[test]
    fn the_first_window_of_a_first_run_opens_on_its_draft() {
        assert_eq!(
            window_path(None, false, || Some("1762419600000".into())),
            "index.html?note=1762419600000#notes"
        );
        // A draft that could not be made: Setup, which needs no note.
        assert_eq!(window_path(None, false, || None), "index.html#setup");
    }

    // spec: setup R13, shortcuts R5. The page reads these globals by these names (ui/src/lib/strings.ts,
    // ui/src/lib/setup.ts, ui/src/pages/Settings.svelte).
    #[test]
    fn the_page_learns_the_language_whether_setup_was_complete_at_launch_and_its_window() {
        assert_eq!(
            page_globals("ru", false, 3),
            format!(
                "globalThis.deliaPlatform = \"{}\"; globalThis.deliaLanguage = \"ru\"; globalThis.deliaSetupCompleteAtLaunch = false; globalThis.deliaWindow = 3;",
                std::env::consts::OS
            )
        );
        assert!(
            page_globals("en", true, 1).contains("globalThis.deliaSetupCompleteAtLaunch = true;")
        );
    }

    // spec: setup R13 R18
    #[test]
    fn a_launch_by_the_user_opens_the_window_and_one_at_login_starts_in_the_tray() {
        assert!(opens_at_launch(&["delia.exe".to_string()]));
        assert!(!opens_at_launch(&[
            "delia.exe".to_string(),
            "--login".to_string()
        ]));
    }

    // spec: note R12
    #[test]
    fn a_close_waits_for_my_notes_as_long_as_shared_config_says() {
        let config: serde_json::Value =
            serde_json::from_str(include_str!("../../../../shared/config/notes.json")).unwrap();
        let ms = config["closeSaveWaitMs"].as_u64().expect("closeSaveWaitMs");
        assert!(ms > 0);
        assert_eq!(close_save_wait(), std::time::Duration::from_millis(ms));
    }

    // Design 7.11: a notes folder that can't be made stops the launch with a dialog that names it, as the notes
    // folder, and the OS error.
    #[test]
    fn a_notes_folder_that_cannot_be_made_is_named_with_the_os_error() {
        let dir = std::env::temp_dir().join(format!("delia-startup-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&dir);
        std::fs::create_dir_all(&dir).unwrap();
        let data = DataDir::at(dir.clone()).unwrap();
        std::fs::write(dir.join("notes"), b"a file where the folder goes").unwrap();

        let notes = dir.join("notes").display().to_string();
        let os_error = std::fs::create_dir(dir.join("notes"))
            .unwrap_err()
            .to_string();
        let Err(text) = open_store(&data) else {
            panic!("a notes folder that is a file opened");
        };
        assert_eq!(text, s::error_notes_folder(&notes, &os_error));

        std::fs::remove_file(dir.join("notes")).unwrap();
        assert!(open_store(&data).is_ok());
        std::fs::remove_dir_all(&dir).unwrap();
    }

    #[test]
    fn a_launch_keeps_the_log_of_the_launch_before() {
        let dir = std::env::temp_dir().join(format!("delia-log-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&dir);
        std::fs::create_dir_all(&dir).unwrap();

        new_log(&dir).unwrap().write_all(b"first launch\n").unwrap();
        assert!(
            !dir.join(PREVIOUS_LOG_FILE).exists(),
            "nothing before the first launch"
        );
        new_log(&dir)
            .unwrap()
            .write_all(b"second launch\n")
            .unwrap();
        new_log(&dir).unwrap();

        assert_eq!(std::fs::read_to_string(dir.join(LOG_FILE)).unwrap(), "");
        assert_eq!(
            std::fs::read_to_string(dir.join(PREVIOUS_LOG_FILE)).unwrap(),
            "second launch\n"
        );
        std::fs::remove_dir_all(&dir).unwrap();
    }
}
