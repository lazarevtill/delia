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
use strings::s;
use tauri::{App, AppHandle, Manager, RunEvent, WebviewUrl, WebviewWindowBuilder, WindowEvent};
use windows_sys::Win32::System::Console::{STD_ERROR_HANDLE, SetStdHandle};
use windows_sys::Win32::UI::WindowsAndMessaging::{MB_ICONERROR, MB_OK, MessageBoxW};

/// The log in the data folder: Delia's error lines, a new file at each launch.
const LOG_FILE: &str = "delia.log";
/// The log of the launch before, kept so a restart after a crash keeps the lines that tell why.
const PREVIOUS_LOG_FILE: &str = "delia.previous.log";

pub fn run() {
    tauri::Builder::default()
        .plugin(tauri_plugin_single_instance::init(|app, _, _| {
            show_main(app)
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
                api.prevent_close();
                let _ = window.hide();
            }
        })
        .setup(|app| {
            // Only the first copy gets here: a second launch hands over in the single-instance plugin and exits
            // before it touches the data folder, so the running copy's log and temp files stay as they are.
            let dir = DataDir::system()
                .unwrap_or_else(|e| data_folder_failed(&app.config().identifier, &e));
            log_to_data_folder(&dir);
            tray::create(app)?;
            let store = delia_store::notes::NoteStore::open(&dir)?;
            let models = dir.root().join("models");
            let notes_dir = delia_store::DataDir::at(dir.root().to_path_buf())?;
            let webview_data = dir.root().to_path_buf();
            let setup = Setup::new(dir)?;
            let complete = setup.is_complete();
            app.manage(setup);
            // The notes open after the setup state: their runner then finds the models setup reports installed.
            app.manage(notes::open(app.handle(), models, store, notes_dir));
            main_window(app, !complete, webview_data)?;
            app.state::<Setup>().apply(app.handle(), SetupEvent::Start);
            Ok(())
        })
        .build(tauri::generate_context!())
        .expect("the Tauri app builds")
        .run(|app, event| {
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
/// Its WebView2 profile, `EBWebView`, goes in `data`, the data folder. Tauri's default is the same folder in normal
/// use, but found through the known folder rather than `LOCALAPPDATA`, so a test launch with its own `LOCALAPPDATA`
/// would write its profile into the real data folder.
fn main_window(app: &App, show: bool, data: PathBuf) -> tauri::Result<()> {
    let mut config = app.config().app.windows[0].clone();
    config.visible = show;
    if show {
        config.url = WebviewUrl::App("index.html#setup".into());
    }
    // The page words itself in the shell's language (docs/development/strings.md), not the WebView's own.
    WebviewWindowBuilder::from_config(app, &config)?
        .title(s::app_name())
        .initialization_script(format!(
            "globalThis.deliaLanguage = {};",
            serde_json::Value::from(s::app_language())
        ))
        .data_directory(data)
        .build()?;
    Ok(())
}

/// Shows, restores and focuses the main window: from the tray, and when Delia is launched a second time.
fn show_main(app: &AppHandle) {
    if let Some(window) = app.get_webview_window("main") {
        let _ = window.unminimize();
        let _ = window.show();
        let _ = window.set_focus();
    }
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
