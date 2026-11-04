//! The Windows app shell (design 6.2, 7.9, 7.11): startup, the main window, the tray and the guided setup.
//! Tauri commands only parse input, call a module and return.

mod export;
mod notes;
mod setup;
pub mod strings;
mod tray;

use delia_core::setup::SetupEvent;
use delia_store::DataDir;
use setup::Setup;
use std::os::windows::io::IntoRawHandle;
use std::path::{Path, PathBuf};
use std::sync::{Mutex, OnceLock};
use strings::s;
use tauri::webview::PageLoadEvent;
use tauri::{
    AppHandle, Emitter, Manager, RunEvent, WebviewUrl, WebviewWindow, WebviewWindowBuilder,
    WindowEvent,
};
use webview2_com::Microsoft::Web::WebView2::Win32::{
    COREWEBVIEW2_MEMORY_USAGE_TARGET_LEVEL_LOW, COREWEBVIEW2_MEMORY_USAGE_TARGET_LEVEL_NORMAL,
    ICoreWebView2_3, ICoreWebView2_19,
};
use webview2_com::TrySuspendCompletedHandler;
use windows::core::{BOOL, Interface};
use windows_sys::Win32::System::Console::{STD_ERROR_HANDLE, SetStdHandle};
use windows_sys::Win32::UI::WindowsAndMessaging::{MB_ICONERROR, MB_OK, MessageBoxW};

/// spike: the tray behaviour under measurement, from `DELIA_SPIKE`: `v0` (today: hide), `v1` (hide and suspend the
/// WebView2), `v1novis` (suspend without `IsVisible = false`), `v1b` (v1 plus memory target low), `v2` (destroy).
fn spike() -> &'static str {
    static VARIANT: OnceLock<String> = OnceLock::new();
    VARIANT.get_or_init(|| std::env::var("DELIA_SPIKE").unwrap_or_else(|_| "v0".into()))
}

/// spike: wall-clock milliseconds, so the measuring script can line `delia.log` up with its own clock.
fn now_ms() -> u128 {
    std::time::SystemTime::now()
        .duration_since(std::time::UNIX_EPOCH)
        .map_or(0, |d| d.as_millis())
}

/// spike: where the WebView2 keeps its data. The data folder, as Tauri's default is in normal use, but read from
/// `LOCALAPPDATA` as `DataDir` does, so a throwaway `LOCALAPPDATA` holds it too.
static WEBVIEW_DATA: OnceLock<PathBuf> = OnceLock::new();
/// spike v2: the page the destroyed window was on, so Open brings it back there.
static LAST_PAGE: Mutex<Option<String>> = Mutex::new(None);
/// spike v2: when Open asked for the window, to time the page load of a recreated one.
static OPEN_AT: Mutex<Option<u128>> = Mutex::new(None);

/// The log in the data folder: Delia's error lines, a new file at each launch.
const LOG_FILE: &str = "delia.log";
/// The log of the launch before, kept so a restart after a crash keeps the lines that tell why.
const PREVIOUS_LOG_FILE: &str = "delia.previous.log";

pub fn run() {
    tauri::Builder::default()
        .plugin(tauri_plugin_single_instance::init(|app, args, _| {
            second_launch(app, &args)
        }))
        .invoke_handler(tauri::generate_handler![
            setup::setup_view,
            setup::setup_retry,
            setup::setup_skip,
            setup::setup_rerun,
            setup::setup_card_done,
            notes::notes_list,
            notes::notes_get,
            notes::notes_start,
            notes::notes_stop,
            notes::notes_retry,
            notes::notes_export,
            notes::notes_status,
            notes::settings_get,
            notes::settings_set_meeting_language,
            notes::notes_set_language,
            notes::notes_retranscribe,
        ])
        .on_window_event(|window, event| {
            // Closing the window only hides it; Delia stays in the tray.
            if let WindowEvent::CloseRequested { api, .. } = event {
                if spike() == "v2" {
                    // spike v2: the window and its WebView2 go; Open makes them again on the same page.
                    if let Some(w) = window.app_handle().get_webview_window(window.label()) {
                        *LAST_PAGE.lock().unwrap() =
                            w.url().ok().and_then(|u| u.fragment().map(String::from));
                    }
                    eprintln!("spike {}: close destroys the window", now_ms());
                    return;
                }
                api.prevent_close();
                let _ = window.hide();
                if let Some(w) = window.app_handle().get_webview_window(window.label()) {
                    suspend(&w);
                }
            }
        })
        .setup(|app| {
            // Only the first copy gets here: a second launch hands over in the single-instance plugin and exits
            // before it touches the data folder, so the running copy's log and temp files stay as they are.
            let dir = DataDir::system()
                .unwrap_or_else(|e| data_folder_failed(&app.config().identifier, &e));
            log_to_data_folder(&dir);
            eprintln!("spike {}: variant {}", now_ms(), spike());
            let _ = WEBVIEW_DATA.set(dir.root().to_path_buf());
            tray::create(app)?;
            let store = delia_store::notes::NoteStore::open(&dir)?;
            let models = dir.root().join("models");
            let notes_dir = delia_store::DataDir::at(dir.root().to_path_buf())?;
            let setup = Setup::new(dir)?;
            let complete = setup.is_complete();
            app.manage(setup);
            // The notes open after the setup state: their runner then finds the models setup reports installed.
            app.manage(notes::open(app.handle(), models, store, notes_dir));
            // spike v2: no window at all while Delia sits in the tray.
            if !(spike() == "v2" && complete) {
                main_window(app.handle(), !complete, None)?;
            }
            app.state::<Setup>().apply(app.handle(), SetupEvent::Start);
            Ok(())
        })
        .build(tauri::generate_context!())
        .expect("the Tauri app builds")
        .run(|app, event| {
            // spike v2: the last window closing is not Quit; Quit (`app.exit(0)`) carries a code.
            if let RunEvent::ExitRequested {
                code: None, api, ..
            } = &event
                && spike() == "v2"
            {
                api.prevent_exit();
                return;
            }
            if let RunEvent::ExitRequested { .. } = event
                && let Some(notes) = app.try_state::<notes::NotesState>()
            {
                // Quit during a call stops it as Stop does: the WAVs are finished and the note is saved as
                // processing, so its transcript runs at the next launch (R22).
                let _ = notes.notes.stop();
            }
        });
}

/// Points the process's error output at `delia.log` in the data folder. A tray app has no console, so without it
/// every error line was lost. The lines hold note ids, device names and OS errors, never call content.
fn log_to_data_folder(dir: &DataDir) {
    let Ok(file) = new_log(dir.root()) else {
        return; // no log is better than no app
    };
    // SAFETY: the handle is an open file handle that is never closed, so it stays valid for the whole process.
    unsafe { SetStdHandle(STD_ERROR_HANDLE, file.into_raw_handle()) };
}

/// A new `delia.log` in `dir`, the one of the launch before moved to `delia.previous.log`.
fn new_log(dir: &Path) -> std::io::Result<std::fs::File> {
    let log = dir.join(LOG_FILE);
    // No log yet on the first launch; a log that can't be moved is replaced, as no log is better than no app.
    let _ = std::fs::rename(&log, dir.join(PREVIOUS_LOG_FILE));
    std::fs::File::create(log)
}

/// The window from tauri.conf.json, hidden; while setup is not complete it opens on the Setup page (setup R13).
/// spike v2: `page` reopens a recreated window on the page the destroyed one was on.
fn main_window(app: &AppHandle, show: bool, page: Option<String>) -> tauri::Result<()> {
    let mut config = app.config().app.windows[0].clone();
    config.visible = show;
    if show {
        let page = page.unwrap_or_else(|| "setup".into());
        config.url = WebviewUrl::App(format!("index.html#{page}").into());
    }
    // The page words itself in the shell's language (docs/development/strings.md), not the WebView's own.
    let mut builder = WebviewWindowBuilder::from_config(app, &config)?
        .title(s::app_name())
        .initialization_script(format!(
            "globalThis.deliaLanguage = {};",
            serde_json::Value::from(s::app_language())
        ))
        .on_page_load(|window, payload| {
            if payload.event() != PageLoadEvent::Finished {
                return;
            }
            let since = OPEN_AT.lock().unwrap().take().map(|t| now_ms() - t);
            eprintln!("spike {}: page loaded, {since:?} ms after Open", now_ms());
            // spike v1: the window built hidden at launch is suspended once its page is up.
            if !window.is_visible().unwrap_or(true) {
                suspend(&window);
            }
        });
    if let Some(dir) = WEBVIEW_DATA.get() {
        builder = builder.data_directory(dir.clone());
    }
    builder.build()?;
    Ok(())
}

/// Shows, restores and focuses the main window: from the tray, and when Delia is launched a second time.
fn show_main(app: &AppHandle) {
    *OPEN_AT.lock().unwrap() = Some(now_ms());
    eprintln!("spike {}: open", now_ms());
    if let Some(window) = app.get_webview_window("main") {
        let _ = window.unminimize();
        let _ = window.show();
        let _ = window.set_focus();
        resume(&window);
    } else if spike() == "v2" {
        let page = LAST_PAGE
            .lock()
            .unwrap()
            .take()
            .or_else(|| Some("home".into()));
        if let Err(e) = main_window(app, true, page) {
            eprintln!("spike: the window could not be made again: {e}");
        }
    }
}

/// spike: a second launch is Open, as today. `--quit` is the tray's Quit. `--poke <id>` sends `notes-changed` for
/// that note without showing anything; `--page <p> [--note <id>]` also moves the shown page there and selects the
/// note, as the WinUI spike's flags did, without UI Automation (which makes Chromium build its accessibility tree).
fn second_launch(app: &AppHandle, args: &[String]) {
    let arg = |name: &str| {
        args.iter()
            .position(|a| a == name)
            .and_then(|i| args.get(i + 1))
            .cloned()
    };
    if args.iter().any(|a| a == "--quit") {
        eprintln!("spike {}: quit", now_ms());
        app.exit(0); // what the tray's Quit does
        return;
    }
    if let Some(id) = arg("--poke") {
        // `--times n`: n events at once, as an hour of recording while hidden sends one a second.
        let times: u32 = arg("--times").and_then(|t| t.parse().ok()).unwrap_or(1);
        eprintln!("spike {}: poke {id} x{times}", now_ms());
        for _ in 0..times {
            let _ = app.emit("notes-changed", serde_json::json!({ "id": id }));
        }
        return;
    }
    if let Some(page) = arg("--page") {
        LAST_PAGE.lock().unwrap().get_or_insert(page);
    }
    show_main(app);
    if let (Some(page), Some(window)) = (arg("--page"), app.get_webview_window("main")) {
        let note = serde_json::Value::from(arg("--note").unwrap_or_default());
        let page = serde_json::Value::from(format!("#{page}"));
        let _ = window.eval(format!(
            "location.hash = {page}; (function pick(n) {{ const b = document.querySelector('[data-note-id=\"' + {note} + '\"]'); if (b) b.click(); else if ({note} && n) setTimeout(() => pick(n - 1), 50); }})(100);"
        ));
    }
}

/// spike v1: hide the WebView2 from the browser and suspend it, so its renderer can be frozen and trimmed.
fn suspend(window: &WebviewWindow) {
    let variant = spike();
    if !variant.starts_with("v1") {
        return;
    }
    let _ = window.with_webview(move |webview| unsafe {
        let controller = webview.controller();
        if variant != "v1novis" {
            let _ = controller.SetIsVisible(false);
        }
        let Ok(core) = controller.CoreWebView2() else {
            return;
        };
        if variant == "v1b" {
            let low = core.cast::<ICoreWebView2_19>().and_then(|c| {
                c.SetMemoryUsageTargetLevel(COREWEBVIEW2_MEMORY_USAGE_TARGET_LEVEL_LOW)
            });
            eprintln!("spike {}: memory target low: {low:?}", now_ms());
        }
        let handler = TrySuspendCompletedHandler::create(Box::new(|result, suspended| {
            eprintln!(
                "spike {}: TrySuspend done: {result:?}, suspended {suspended}",
                now_ms()
            );
            Ok(())
        }));
        let call = core
            .cast::<ICoreWebView2_3>()
            .and_then(|c| c.TrySuspend(&handler));
        eprintln!("spike {}: TrySuspend called: {call:?}", now_ms());
    });
}

/// spike v1: visible again resumes the WebView2 on its own; `IsSuspended` is logged to see that it was suspended.
fn resume(window: &WebviewWindow) {
    let variant = spike();
    if !variant.starts_with("v1") {
        return;
    }
    let _ = window.with_webview(move |webview| unsafe {
        let controller = webview.controller();
        let Ok(core) = controller.CoreWebView2() else {
            return;
        };
        let mut suspended = BOOL::default();
        let read = core
            .cast::<ICoreWebView2_3>()
            .and_then(|c| c.IsSuspended(&mut suspended));
        eprintln!(
            "spike {}: on Open IsSuspended {read:?} {}",
            now_ms(),
            suspended.as_bool()
        );
        if variant == "v1b" {
            let _ = core.cast::<ICoreWebView2_19>().and_then(|c| {
                c.SetMemoryUsageTargetLevel(COREWEBVIEW2_MEMORY_USAGE_TARGET_LEVEL_NORMAL)
            });
        }
        let _ = controller.SetIsVisible(true);
    });
}

/// Nothing works without the data folder: name it and the OS error in a native dialog, then quit (design 7.11).
fn data_folder_failed(identifier: &str, error: &std::io::Error) -> ! {
    let base = std::env::var_os("LOCALAPPDATA")
        .filter(|v| !v.is_empty())
        .unwrap_or_else(|| "%LOCALAPPDATA%".into());
    let folder = PathBuf::from(base).join(identifier);
    let text = s::error_data_folder(&folder.display().to_string(), &error.to_string());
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
    std::process::exit(1);
}

#[cfg(test)]
mod tests {
    use super::{LOG_FILE, PREVIOUS_LOG_FILE, new_log};
    use std::io::Write;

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
