// Spec: docs/specs/import.md
//! Import audio or video… and files dropped on the window (R1, R5): one file at a time, in the order they came, each
//! decoded off the window's thread into a new note; the window hears where the imports are (`import-changed`).

use crate::notes::{NotesState, local_stamp_at};
use crate::strings::s;
use delia_audio::{ImportError, import_file};
use delia_core::import::import_title;
use serde::{Deserialize, Serialize};
use std::collections::VecDeque;
use std::path::{Path, PathBuf};
use std::sync::{LazyLock, Mutex};
use std::time::UNIX_EPOCH;
use tauri::{AppHandle, Emitter, Manager, State};
#[cfg(windows)]
use windows::Win32::Foundation::{ERROR_CANCELLED, HWND};
#[cfg(windows)]
use windows::Win32::System::Com::{CLSCTX_INPROC_SERVER, CoCreateInstance, CoTaskMemFree};
#[cfg(windows)]
use windows::Win32::UI::Shell::Common::COMDLG_FILTERSPEC;
#[cfg(windows)]
use windows::Win32::UI::Shell::{
    FOS_FILEMUSTEXIST, FOS_FORCEFILESYSTEM, FOS_PATHMUSTEXIST, FOS_PICKFOLDERS, FileOpenDialog,
    IFileOpenDialog, SIGDN_FILESYSPATH,
};
#[cfg(windows)]
use windows::core::{HRESULT, HSTRING};

/// `shared/config/import.json`.
#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct Config {
    extensions: Vec<String>,
    max_sample_rate: u32,
}

static CONFIG: LazyLock<Config> = LazyLock::new(|| {
    serde_json::from_str(include_str!("../../../../shared/config/import.json"))
        .expect("shared/config/import.json is valid; a test parses it")
});

/// R5: what the page shows: the file being imported, how many wait after it, and why the last one that failed did.
#[derive(Clone, Default, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct ImportView {
    importing: Option<String>,
    waiting: usize,
    error: Option<String>,
}

#[derive(Default)]
struct Queue {
    files: VecDeque<PathBuf>,
    view: ImportView,
    running: bool,
}

/// R5: the files waiting to be imported and the one worker that imports them in turn.
#[derive(Default)]
pub struct Importer {
    queue: Mutex<Queue>,
}

#[tauri::command]
pub fn import_get(importer: State<Importer>) -> ImportView {
    importer.queue.lock().unwrap().view.clone()
}

/// R1: Import audio or video…: the Open dialog over the window; the file chosen joins the imports, a cancel adds none.
#[tauri::command]
pub async fn notes_import_choose(app: AppHandle) -> Result<(), String> {
    let owner = crate::dialog_owner(&app);
    let chosen = tauri::async_runtime::spawn_blocking(move || choose(owner))
        .await
        .map_err(|e| e.to_string())??;
    if let Some(path) = chosen {
        add(&app, vec![path]);
    }
    Ok(())
}

/// R1, R5: files join the imports in the order given; a folder is no file and is left out.
pub(crate) fn add(app: &AppHandle, paths: Vec<PathBuf>) {
    let importer = app.state::<Importer>();
    let mut queue = importer.queue.lock().unwrap();
    let before = queue.files.len();
    queue.files.extend(files_only(paths));
    if queue.files.len() == before {
        return;
    }
    queue.view.error = None;
    queue.view.waiting = queue.files.len();
    let _ = app.emit("import-changed", &queue.view);
    if !queue.running {
        queue.running = true;
        let app = app.clone();
        std::thread::Builder::new()
            .name("delia-import".into())
            .spawn(move || work(&app))
            .expect("the import thread");
    }
}

/// R1: the files of `paths`, in their order; a folder, or a path that is gone, is no file.
fn files_only(paths: Vec<PathBuf>) -> impl Iterator<Item = PathBuf> {
    paths.into_iter().filter(|path| path.is_file())
}

/// R5: imports the files in turn until none waits, opening each new note.
fn work(app: &AppHandle) {
    let importer = app.state::<Importer>();
    loop {
        let path = {
            let mut queue = importer.queue.lock().unwrap();
            let Some(path) = queue.files.pop_front() else {
                queue.running = false;
                queue.view.importing = None;
                queue.view.waiting = 0;
                let _ = app.emit("import-changed", &queue.view);
                return;
            };
            queue.view.importing = Some(file_name(&path));
            queue.view.waiting = queue.files.len();
            let _ = app.emit("import-changed", &queue.view);
            path
        };
        match import_one(app, &path) {
            Ok(id) => crate::show_note(app, &id),
            Err(error) => importer.queue.lock().unwrap().view.error = Some(error),
        }
    }
}

fn file_name(path: &Path) -> String {
    path.file_name()
        .map(|name| name.to_string_lossy().into_owned())
        .unwrap_or_default()
}

/// R2: when the call was: the earlier of the file's creation and last change, as a copy keeps the change and a
/// download the creation; now when Windows gives neither.
fn start_ms(path: &Path) -> i64 {
    let ms = |time: std::io::Result<std::time::SystemTime>| {
        time.ok()
            .and_then(|t| t.duration_since(UNIX_EPOCH).ok())
            .and_then(|d| i64::try_from(d.as_millis()).ok())
    };
    std::fs::metadata(path)
        .ok()
        .and_then(|m| match (ms(m.created()), ms(m.modified())) {
            (Some(a), Some(b)) => Some(a.min(b)),
            (a, b) => a.or(b),
        })
        .unwrap_or_else(delia_store::now_ms)
}

/// R2, R3, R4: one file decoded into a new note's sound, or why not.
fn import_one(app: &AppHandle, path: &Path) -> Result<String, String> {
    let state = app.state::<NotesState>();
    let name = file_name(path);
    let start = start_ms(path);
    let stamp = local_stamp_at(start);
    let title = import_title(&name)
        .unwrap_or_else(|| s::notes_title_default(stamp.get(5..).unwrap_or(&stamp)));
    let store = state.notes.store();
    let temp = store
        .import_temp()
        .map_err(|e| s::import_error_save(&name, &e.to_string()))?;
    let free = delia_store::free_bytes(store.root()).unwrap_or(u64::MAX);
    match import_file(path, &temp, free, CONFIG.max_sample_rate) {
        Ok(length_ms) => state
            .notes
            .import(title, start, stamp, &temp, length_ms)
            .map_err(|e| s::import_error_save(&name, &e)),
        Err(e) => {
            let _ = std::fs::remove_file(&temp);
            Err(match e {
                ImportError::Unavailable => s::import_error_unavailable(),
                ImportError::NoAudio => s::import_error_no_audio(&name),
                ImportError::Protected => s::import_error_protected(&name),
                ImportError::Unreadable(code) => s::import_error_unreadable(&name, &code),
                ImportError::Disk => s::import_error_disk(&name),
                ImportError::Write(e) => s::import_error_save(&name, &e.to_string()),
            })
        }
    }
}

/// R1: the Open dialog on its own single-threaded apartment, as Save As is (note R9). A debug build with
/// `DELIA_TEST_IMPORT` set takes that file instead, so a run check needs no input; a release build never reads it.
#[cfg(windows)]
fn choose(owner: isize) -> Result<Option<PathBuf>, String> {
    #[cfg(debug_assertions)]
    if let Some(path) = std::env::var_os("DELIA_TEST_IMPORT") {
        return Ok(Some(PathBuf::from(path)));
    }
    let (send, receive) = std::sync::mpsc::channel();
    let title = s::import_dialog_title();
    let (filter, all) = (s::import_filter(), s::import_filter_all());
    std::thread::Builder::new()
        .name("delia-import-dialog".into())
        .spawn(move || {
            let types = [
                (filter, pattern(&CONFIG.extensions)),
                (all, "*.*".to_string()),
            ];
            let _ = send.send(show(owner, &title, &types).map_err(|e| e.to_string()));
        })
        .map_err(|e| e.to_string())?;
    receive.recv().map_err(|e| e.to_string())?
}

/// The `*.mp3;*.m4a;…` of `extensions`.
#[cfg(any(windows, test))]
fn pattern(extensions: &[String]) -> String {
    extensions
        .iter()
        .map(|e| format!("*.{e}"))
        .collect::<Vec<_>>()
        .join(";")
}

/// Recording R47: the folder dialog over `owner`, for Choose folder…, on a thread of its own, as the Open dialog is;
/// none when it is cancelled.
#[cfg(windows)]
pub(crate) fn choose_folder(owner: isize) -> Result<Option<PathBuf>, String> {
    let (send, receive) = std::sync::mpsc::channel();
    std::thread::Builder::new()
        .name("delia-folder-dialog".into())
        .spawn(move || {
            let _ = send.send(dialog(owner, None, &[]).map_err(|e| e.to_string()));
        })
        .map_err(|e| e.to_string())?;
    receive.recv().map_err(|e| e.to_string())?
}

/// The Open dialog over `owner`, on the calling thread's own single-threaded apartment, offering `types`, each a name
/// and its `*.ext;…` pattern, the first chosen; none when it is cancelled. Settings › AI apps' Choose… opens it too.
#[cfg(windows)]
pub(crate) fn show(
    owner: isize,
    title: &str,
    types: &[(String, String)],
) -> windows::core::Result<Option<PathBuf>> {
    dialog(owner, Some(title), types)
}

/// The Open dialog of `show`, or with no `types` the folder dialog, titled `title` or as Windows titles it.
#[cfg(windows)]
fn dialog(
    owner: isize,
    title: Option<&str>,
    types: &[(String, String)],
) -> windows::core::Result<Option<PathBuf>> {
    let _apartment = crate::export::Apartment::enter()?;
    let texts: Vec<(HSTRING, HSTRING)> = types
        .iter()
        .map(|(name, spec)| (HSTRING::from(name), HSTRING::from(spec)))
        .collect();
    let specs: Vec<COMDLG_FILTERSPEC> = texts
        .iter()
        .map(|(name, spec)| COMDLG_FILTERSPEC {
            pszName: windows::core::PCWSTR(name.as_ptr()),
            pszSpec: windows::core::PCWSTR(spec.as_ptr()),
        })
        .collect();
    unsafe {
        let dialog: IFileOpenDialog =
            CoCreateInstance(&FileOpenDialog, None, CLSCTX_INPROC_SERVER)?;
        let options = dialog.GetOptions()?;
        if types.is_empty() {
            dialog
                .SetOptions(options | FOS_FORCEFILESYSTEM | FOS_PICKFOLDERS | FOS_PATHMUSTEXIST)?;
        } else {
            dialog.SetOptions(options | FOS_FORCEFILESYSTEM | FOS_FILEMUSTEXIST)?;
            dialog.SetFileTypes(&specs)?;
            dialog.SetFileTypeIndex(1)?;
        }
        if let Some(title) = title {
            dialog.SetTitle(&HSTRING::from(title))?;
        }
        if let Err(error) = dialog.Show(Some(HWND(owner as *mut _))) {
            return if error.code() == HRESULT::from_win32(ERROR_CANCELLED.0) {
                Ok(None)
            } else {
                Err(error)
            };
        }
        let raw = dialog.GetResult()?.GetDisplayName(SIGDN_FILESYSPATH)?;
        let path = raw.to_string();
        CoTaskMemFree(Some(raw.0.cast()));
        Ok(Some(PathBuf::from(path?)))
    }
}

#[cfg(target_os = "linux")]
fn choose(_owner: isize) -> Result<Option<PathBuf>, String> {
    Ok(rfd::FileDialog::new()
        .add_filter(s::import_filter(), &CONFIG.extensions)
        .pick_file())
}

#[cfg(target_os = "linux")]
pub(crate) fn choose_folder(_owner: isize) -> Result<Option<PathBuf>, String> {
    Ok(rfd::FileDialog::new().pick_folder())
}

#[cfg(target_os = "linux")]
pub(crate) fn show(
    _owner: isize,
    title: &str,
    _filters: &[(String, String)],
) -> std::io::Result<Option<PathBuf>> {
    Ok(rfd::FileDialog::new().set_title(title).pick_file())
}

#[cfg(test)]
mod tests {
    use super::{CONFIG, files_only, pattern, start_ms};
    use crate::notes::{local_stamp, local_stamp_at};

    // spec: import R2
    #[test]
    fn a_time_is_written_as_the_computers_clock_shows_it() {
        let before = local_stamp();
        let at = local_stamp_at(delia_store::now_ms());
        let after = local_stamp();
        assert!(
            at == before || at == after,
            "{at} between {before} and {after}"
        );
    }

    // spec: import R1
    #[test]
    fn the_dialog_offers_the_configured_types_and_a_dropped_folder_is_no_file() {
        assert!(!CONFIG.extensions.is_empty());
        assert!(CONFIG.extensions.iter().all(|e| {
            !e.is_empty()
                && e.chars()
                    .all(|c| c.is_ascii_lowercase() || c.is_ascii_digit())
        }));
        assert_eq!(pattern(&["mp3".into(), "mp4".into()]), "*.mp3;*.mp4");
        let dir = std::env::temp_dir().join(format!("delia-import-drop-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&dir);
        std::fs::create_dir_all(dir.join("folder")).unwrap();
        std::fs::write(dir.join("b.mp3"), b"x").unwrap();
        std::fs::write(dir.join("a.mp4"), b"x").unwrap();
        let dropped = vec![
            dir.join("b.mp3"),
            dir.join("folder"),
            dir.join("gone.wav"),
            dir.join("a.mp4"),
        ];
        let kept: Vec<_> = files_only(dropped).collect();
        assert_eq!(
            kept,
            vec![dir.join("b.mp3"), dir.join("a.mp4")],
            "in the order dropped"
        );
        let _ = std::fs::remove_dir_all(dir);
    }

    // spec: import R2
    #[test]
    fn a_file_starts_at_the_earlier_of_its_creation_and_last_change() {
        let dir = std::env::temp_dir().join(format!("delia-import-start-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&dir);
        std::fs::create_dir_all(&dir).unwrap();
        let file = dir.join("call.mp3");
        std::fs::write(&file, b"x").unwrap();
        // A copy keeps the change time of the call, earlier than its own creation.
        let changed =
            std::time::SystemTime::UNIX_EPOCH + std::time::Duration::from_secs(1_762_070_400);
        std::fs::File::options()
            .write(true)
            .open(&file)
            .unwrap()
            .set_modified(changed)
            .unwrap();
        assert_eq!(start_ms(&file), 1_762_070_400_000);
        let _ = std::fs::remove_dir_all(dir);
    }
}
