// Spec: docs/specs/recording.md
//! Each recorded call's audio also saved to a folder the user chooses (R47): the folder in Settings' Recordings'
//! audio, each copy owed in `settings.json` until it is in that folder, its note's audio held from the sweeps until
//! then, and the copies made one at a time at background priority. In that folder Delia only ever writes its own
//! unfinished copies, removes them, and publishes each finished copy under a name no file has.

use crate::notes::{Changed, NotesState};
use crate::strings::s;
use delia_audio::m4a::{Aac, m4a_duration_ms, write_m4a};
use delia_audio::mix::Tracks;
use delia_core::log::log;
use delia_core::note::SourceKind;
use delia_notes::OweCopy;
use delia_store::DataDir;
use delia_store::settings::{Settings, save_settings};
use serde::Serialize;
use std::collections::{HashMap, VecDeque};
use std::io;
use std::path::{Path, PathBuf};
use std::sync::{Arc, Condvar, LazyLock, Mutex};
use std::time::Duration;
use tauri::{AppHandle, Emitter, Manager, State};

/// What an unfinished copy's name starts with in the chosen folder, before the install's mark (`audioCopyWriter`),
/// `-` and its own id.
const UNFINISHED: &str = ".delia-unfinished-copy-";

/// The copies of this session.
#[derive(Default)]
struct Copier {
    /// The copies to make, in the order asked for; each is also owed in `settings.json` until it is made.
    queue: VecDeque<String>,
    /// The title each copy asked for this session takes: the note's when it was asked for.
    titles: HashMap<String, String>,
    /// Counts the folder choices, so a copy that fails under an earlier one is asked again under the later instead.
    choice: u64,
    /// The copies that failed, until each is made, asked again or no longer owed.
    failed: HashMap<String, Failed>,
}

/// R47: what a note's page says of its copy that failed: the folder's name, and whether Try again shows, which is only
/// while its audio is known kept.
#[derive(Clone, Debug, PartialEq, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct Failed {
    folder: String,
    retry: bool,
}

static COPIER: LazyLock<Mutex<Copier>> = LazyLock::new(Mutex::default);
static WAKE: Condvar = Condvar::new();

/// R47: the folder's name, as Settings and a note's line say it: its last part, or the whole path for a drive's root.
fn folder_name(folder: &str) -> String {
    Path::new(folder).file_name().map_or_else(
        || folder.to_string(),
        |name| name.to_string_lossy().into_owned(),
    )
}

/// R47: a copy's name, before ` 2`, ` 3`… and `.m4a`: the note's title and its local start, `<title> <YYYY-MM-DD
/// HH.mm>`, with `-` for each character a file name on any disk cannot hold, `/ \ : ? " * < > |` and the control
/// characters; the title starts with no dot or space, so the file never hides, ends with no space and holds at most
/// 200 bytes, so the name fits; a title with nothing left is `fallback`.
fn copy_name(title: &str, start_local: &str, fallback: &str) -> String {
    let held = |text: &str| -> String {
        text.chars()
            .map(|c| {
                if "/\\:?\"*<>|".contains(c) || c.is_control() {
                    '-'
                } else {
                    c
                }
            })
            .collect()
    };
    let mut name = held(title)
        .trim_start_matches(|c: char| c == '.' || c.is_whitespace())
        .to_string();
    while name.len() > 200 || name.ends_with(char::is_whitespace) {
        name.pop();
    }
    let name = if name.is_empty() { fallback } else { &name };
    format!("{name} {}", held(&start_local.replace(':', ".")))
}

/// R47: what Stop and launch recovery ask before a recording's note is saved complete: with a folder chosen, its copy
/// is owed, in `settings.json` and in this session's queue, with the title the note has now, and its audio is then
/// held. A settings file that cannot be saved is logged, and the copy is still owed this session.
pub(crate) fn owing(settings: Arc<Mutex<Settings>>, data_dir: DataDir) -> OweCopy {
    Arc::new(move |id, title| {
        let mut settings = settings.lock().unwrap();
        if settings.audio_copy_folder.is_none() {
            return false;
        }
        if !settings.audio_copies_owed.iter().any(|owed| owed == id) {
            let mut changed = settings.clone();
            changed.audio_copies_owed.push(id.to_string());
            if let Err(e) = save_settings(&data_dir, &changed) {
                log("could not keep a call's audio copy owed", &[("error", &e)]);
            }
            *settings = changed;
        }
        let mut copier = COPIER.lock().unwrap();
        copier.titles.insert(id.to_string(), title.to_string());
        if !copier.queue.iter().any(|queued| queued == id) {
            copier.queue.push_back(id.to_string());
        }
        WAKE.notify_all();
        true
    })
}

/// R47: at launch, once the notes are open, the copies owed are asked again in their order, and made one at a time,
/// each after the ones before it, on a thread of their own at background priority.
pub(crate) fn start(app: &AppHandle) {
    {
        let state = app.state::<NotesState>();
        let settings = state.settings.lock().unwrap();
        let mut copier = COPIER.lock().unwrap();
        copier.queue = owed_in_order(&settings);
    }
    let app = app.clone();
    if let Err(e) = std::thread::Builder::new()
        .name("delia-audio-copy".into())
        .spawn(move || work(&app))
    {
        log("could not start the audio copies", &[("error", &e)]);
    }
}

fn owed_in_order(settings: &Settings) -> VecDeque<String> {
    let mut queue = VecDeque::new();
    for id in &settings.audio_copies_owed {
        if !queue.contains(id) {
            queue.push_back(id.clone());
        }
    }
    queue
}

/// How a copy went.
enum Outcome {
    /// It is in the folder.
    Made,
    /// No folder is chosen any more: the list is empty.
    NoFolder,
    /// It is no longer owed, or a folder was chosen since it was taken, which asked it again if it is still owed.
    AskedAgain,
    /// Its note is gone, as moved to the Recycle Bin: it leaves the list.
    NoteGone,
    /// Its note's folder is there but its note cannot be read: it stays owed and held, with no line, as it has no page.
    NoteUnreadable,
    /// Its audio is gone: it leaves the list, and its page says so without Try again.
    AudioGone(String),
    /// It failed: it stays owed and held, and its page says so.
    Failed(String, io::Error),
}

fn work(app: &AppHandle) {
    background();
    loop {
        let (id, choice, title) = {
            let mut copier = COPIER.lock().unwrap();
            loop {
                if let Some(id) = copier.queue.pop_front() {
                    let title = copier.titles.get(&id).cloned();
                    break (id, copier.choice, title);
                }
                copier = WAKE.wait(copier).unwrap();
            }
        };
        let outcome = copy(app, &id, choice, title);
        settle(app, &id, choice, outcome);
    }
}

/// The copies run at background priority, so Stop, the transcription and the note becoming ready never wait for one.
#[cfg(windows)]
fn background() {
    use windows::Win32::System::Threading::{
        GetCurrentThread, SetThreadPriority, THREAD_MODE_BACKGROUND_BEGIN,
    };
    // SAFETY: the pseudo handle of the calling thread, which this thread alone changes.
    if let Err(e) = unsafe { SetThreadPriority(GetCurrentThread(), THREAD_MODE_BACKGROUND_BEGIN) } {
        log(
            "could not lower the audio copies' priority",
            &[("hresult", &e.code().0)],
        );
    }
}

/// R47: where a copy taken from the queue under the folder choice `choice` goes, with this install's mark, as the
/// folder choice is `now`: nowhere with no folder chosen, or once it is no longer owed or a folder was chosen since, so a
/// call Stop saving copies let go never goes to a folder chosen after.
fn destination(
    settings: &Settings,
    now: u64,
    id: &str,
    choice: u64,
) -> Result<(String, String), Outcome> {
    let (Some(folder), Some(writer)) = (&settings.audio_copy_folder, &settings.audio_copy_writer)
    else {
        return Err(Outcome::NoFolder);
    };
    if now != choice || !settings.audio_copies_owed.iter().any(|owed| owed == id) {
        return Err(Outcome::AskedAgain);
    }
    Ok((folder.clone(), writer.clone()))
}

/// R47: one copy: the folder it goes to, then the note's tracks opened and checked kept, as Save clip checks them
/// (playback R4), each recorded source read as the recording's own, then the folder found, the unfinished copies left
/// there removed, and the copy written.
fn copy(app: &AppHandle, id: &str, choice: u64, title: Option<String>) -> Outcome {
    let state = app.state::<NotesState>();
    let (folder, writer) = {
        // The settings' lock, then the copier's, as a folder choice takes them, so neither changes in between.
        let settings = state.settings.lock().unwrap();
        let now = COPIER.lock().unwrap().choice;
        match destination(&settings, now, id, choice) {
            Ok(destination) => destination,
            Err(outcome) => return outcome,
        }
    };
    let notes = Arc::clone(&state.notes);
    let store = notes.store();
    let Some(note) = notes.get(id) else {
        return match store.root().join(id).try_exists() {
            Ok(false) => Outcome::NoteGone,
            _ => Outcome::NoteUnreadable,
        };
    };
    let name = folder_name(&folder);
    let failed = |e: io::Error| Outcome::Failed(name.clone(), e);
    let tracks = match Tracks::open(
        &store.audio_path(id, SourceKind::Microphone),
        &store.audio_path(id, SourceKind::System),
    ) {
        Ok(tracks) => tracks,
        Err(e) => return failed(e),
    };
    if !notes.audio_kept(id) {
        return Outcome::AudioGone(name);
    }
    for source in &note.sources {
        let path = store.audio_path(id, source.kind);
        if path.exists()
            && let Err(e) = delia_audio::own_wav_len(&path)
        {
            return failed(e);
        }
    }
    let fallback = app.package_info().name.clone();
    let base = copy_name(
        title.as_deref().unwrap_or(&note.title),
        &note.start_local,
        &fallback,
    );
    let copy = &delia_audio::config().copy;
    let aac = Aac {
        sample_rate: copy.sample_rate,
        bytes_per_second: copy.aac_bytes_per_second,
    };
    let folder = PathBuf::from(&folder);
    let written = (|| {
        if !std::fs::metadata(&folder)?.is_dir() {
            return Err(io::Error::new(io::ErrorKind::NotADirectory, "not a folder"));
        }
        remove_leftovers(
            &folder,
            &writer,
            Duration::from_secs(copy.leftover_hours * 3600),
        );
        write_copy(
            &tracks,
            crate::playback::clip_part(),
            &folder,
            &base,
            &writer,
            aac,
        )
    })();
    match written {
        Ok(_) => Outcome::Made,
        Err(e) => failed(e),
    }
}

/// R47: removes the unfinished copies left in `folder`, as when Delia quit or crashed while one was written: a plain
/// file of that name this install wrote (`writer`), or another's not changed for `older_than`, as one whose PC stopped
/// writing it; never a folder or a link, and never another install's copy under way.
fn remove_leftovers(folder: &Path, writer: &str, older_than: Duration) {
    let Ok(entries) = std::fs::read_dir(folder) else {
        return;
    };
    let ours = format!("{UNFINISHED}{writer}-");
    for entry in entries.flatten() {
        let name = entry.file_name();
        let Some(name) = name.to_str() else {
            continue;
        };
        if !name.starts_with(UNFINISHED) {
            continue;
        }
        let Ok(meta) = std::fs::symlink_metadata(entry.path()) else {
            continue;
        };
        if !meta.is_file() {
            continue;
        }
        let abandoned = meta
            .modified()
            .ok()
            .and_then(|at| at.elapsed().ok())
            .is_some_and(|age| age > older_than);
        if name.starts_with(&ours) || abandoned {
            let _ = std::fs::remove_file(entry.path());
        }
    }
}

/// R47: writes the call into an unfinished file in `folder` marked with `writer`, flushes it to the disk and reads it
/// back whole, then publishes it under the first free name of `base`, `base 2`, `base 3`…, by a rename that never
/// replaces a file and returns once the move is on the disk. Whatever fails, the unfinished file goes. Returns the copy.
fn write_copy(
    tracks: &Tracks,
    part: usize,
    folder: &Path,
    base: &str,
    writer: &str,
    aac: Aac,
) -> io::Result<PathBuf> {
    let unique: String = crate::calendar::random::<16>()?
        .iter()
        .map(|b| format!("{b:02x}"))
        .collect();
    let temp = folder.join(format!("{UNFINISHED}{writer}-{unique}.m4a"));
    let written = (|| {
        let ms = write_m4a(tracks, part, &temp, aac)?;
        std::fs::OpenOptions::new()
            .write(true)
            .open(&temp)?
            .sync_all()?;
        // Read back whole, as a copy whose end never landed, as on a disk that filled, is never published.
        let len = std::fs::metadata(&temp)?.len();
        let read = io::copy(&mut std::fs::File::open(&temp)?, &mut io::sink())?;
        let said = m4a_duration_ms(&temp)?;
        if read != len || said.abs_diff(ms) > 100 {
            return Err(io::Error::new(
                io::ErrorKind::InvalidData,
                "the copy does not hold the whole call",
            ));
        }
        publish(&temp, folder, base)
    })();
    if written.is_err() {
        let _ = std::fs::remove_file(&temp);
    }
    written
}

/// R47: moves `temp` to the first free name of `base` in `folder`, never replacing a file there. The move takes both
/// paths in their extended-length form, as a folder's path and a title together may be longer than Windows' short paths.
#[cfg(windows)]
fn publish(temp: &Path, folder: &Path, base: &str) -> io::Result<PathBuf> {
    use std::os::windows::ffi::OsStrExt;
    use windows_sys::Win32::Foundation::{ERROR_ALREADY_EXISTS, ERROR_FILE_EXISTS};
    use windows_sys::Win32::Storage::FileSystem::{MOVEFILE_WRITE_THROUGH, MoveFileExW};
    let wide = |path: &Path| -> Vec<u16> { path.as_os_str().encode_wide().chain([0]).collect() };
    let from = wide(&std::fs::canonicalize(temp)?);
    let long = std::fs::canonicalize(folder)?;
    for number in 1..=10_000u32 {
        let name = if number == 1 {
            format!("{base}.m4a")
        } else {
            format!("{base} {number}.m4a")
        };
        let to = wide(&long.join(&name));
        let out = folder.join(name);
        // SAFETY: both paths are NUL-terminated and live through the call. Without MOVEFILE_REPLACE_EXISTING the move
        // fails on any file at `out`, and it returns once the move is on the disk.
        if unsafe { MoveFileExW(from.as_ptr(), to.as_ptr(), MOVEFILE_WRITE_THROUGH) } != 0 {
            return Ok(out);
        }
        let e = io::Error::last_os_error();
        match e.raw_os_error() {
            Some(code)
                if code == ERROR_ALREADY_EXISTS as i32 || code == ERROR_FILE_EXISTS as i32 =>
            {
                continue;
            }
            _ => return Err(e),
        }
    }
    Err(io::Error::new(
        io::ErrorKind::AlreadyExists,
        "every name is taken",
    ))
}

/// R47: what a copy's end changes: made, it leaves the list and its hold goes; failed under the folder chosen now, it
/// stays owed and held and its page says so; failed under an earlier choice, the choice asked it again already.
fn settle(app: &AppHandle, id: &str, choice: u64, outcome: Outcome) {
    let state = app.state::<NotesState>();
    let leaves = match outcome {
        Outcome::Made | Outcome::NoteGone => Some(None),
        Outcome::AudioGone(folder) => Some(Some(Failed {
            folder,
            retry: false,
        })),
        Outcome::NoFolder | Outcome::NoteUnreadable | Outcome::AskedAgain => None,
        Outcome::Failed(folder, e) => {
            log("audio-copy-failed", &[("error", &e)]);
            let mut copier = COPIER.lock().unwrap();
            if copier.choice == choice {
                let retry = state.notes.audio_kept(id);
                copier
                    .failed
                    .insert(id.to_string(), Failed { folder, retry });
            }
            None
        }
    };
    if let Some(line) = leaves {
        {
            let mut settings = state.settings.lock().unwrap();
            if settings.audio_copies_owed.iter().any(|owed| owed == id) {
                let mut changed = settings.clone();
                changed.audio_copies_owed.retain(|owed| owed != id);
                // The limit: a copy made whose list could not be saved is made again, under the next name, at the next
                // launch.
                if let Err(e) = save_settings(&state.data_dir, &changed) {
                    log(
                        "could not save a call's audio copy as made",
                        &[("error", &e)],
                    );
                }
                *settings = changed;
            }
            let mut copier = COPIER.lock().unwrap();
            copier.queue.retain(|queued| queued != id);
            copier.titles.remove(id);
            match line {
                Some(line) => copier.failed.insert(id.to_string(), line),
                None => copier.failed.remove(id),
            };
        }
        state.notes.release_audio(&[id.to_string()]);
    }
    let _ = app.emit("notes-changed", &Changed { id });
}

/// R47: what Settings shows: the folder chosen, by its name and its path, or none.
#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
pub struct CopyView {
    folder: Option<String>,
    path: Option<String>,
}

fn view(settings: &Settings) -> CopyView {
    CopyView {
        folder: settings.audio_copy_folder.as_deref().map(folder_name),
        path: settings.audio_copy_folder.clone(),
    }
}

#[tauri::command]
pub fn audio_copy_get(state: State<NotesState>) -> CopyView {
    view(&state.settings.lock().unwrap())
}

/// R47: Choose folder…: the folder dialog over the window, on its click only; the folder chosen is saved before it is
/// taken, with this install's mark the first time, and every copy owed keeps its hold and is asked again, in its
/// order, into it. A cancel changes nothing.
#[tauri::command]
pub async fn audio_copy_choose(app: AppHandle) -> Result<CopyView, String> {
    let owner = crate::dialog_owner(&app);
    let chosen = tauri::async_runtime::spawn_blocking(move || crate::import::choose_folder(owner))
        .await
        .map_err(|e| e.to_string())??;
    let state = app.state::<NotesState>();
    let mut settings = state.settings.lock().unwrap();
    let Some(folder) = chosen else {
        return Ok(view(&settings));
    };
    let mut changed = settings.clone();
    changed.audio_copy_folder = Some(folder.to_string_lossy().into_owned());
    if changed.audio_copy_writer.is_none() {
        let mark: String = crate::calendar::random::<8>()
            .map_err(|e| s::settings_error_save(&e.to_string()))?
            .iter()
            .map(|b| format!("{b:02x}"))
            .collect();
        changed.audio_copy_writer = Some(mark);
    }
    save_settings(&state.data_dir, &changed).map_err(|e| s::settings_error_save(&e.to_string()))?;
    *settings = changed;
    let mut copier = COPIER.lock().unwrap();
    copier.choice += 1;
    copier.queue = owed_in_order(&settings);
    copier.failed.clear();
    WAKE.notify_all();
    Ok(view(&settings))
}

/// R47: Stop saving copies: the folder and every copy owed go in the same save, and every note held goes to the sweep;
/// no copy queued is written, while one being written ends and counts as made.
#[tauri::command(async)]
pub fn audio_copy_clear(state: State<NotesState>) -> Result<CopyView, String> {
    let released = {
        let mut settings = state.settings.lock().unwrap();
        let mut changed = settings.clone();
        changed.audio_copy_folder = None;
        let released = std::mem::take(&mut changed.audio_copies_owed);
        save_settings(&state.data_dir, &changed)
            .map_err(|e| s::settings_error_save(&e.to_string()))?;
        *settings = changed;
        let mut copier = COPIER.lock().unwrap();
        copier.choice += 1;
        copier.queue.clear();
        copier.titles.clear();
        copier.failed.clear();
        released
    };
    state.notes.release_audio(&released);
    Ok(view(&state.settings.lock().unwrap()))
}

/// R47: the note's copy that failed, for its page; none when it did not.
#[tauri::command(async)]
pub fn audio_copy_note(state: State<NotesState>, id: String) -> Option<Failed> {
    let failed = COPIER.lock().unwrap().failed.get(&id).cloned()?;
    Some(offered(failed, || state.notes.audio_kept(&id)))
}

/// R47: a failed copy as its page offers it: Try again only while the note's audio is still kept, as Delete audio may
/// have taken it since the copy failed.
fn offered(failed: Failed, kept: impl FnOnce() -> bool) -> Failed {
    Failed {
        retry: failed.retry && kept(),
        ..failed
    }
}

/// R47: Try again: a copy still owed is asked once more, after the ones queued.
#[tauri::command(async)]
pub fn audio_copy_retry(app: AppHandle, state: State<NotesState>, id: String) {
    let owed = state
        .settings
        .lock()
        .unwrap()
        .audio_copies_owed
        .contains(&id);
    let mut copier = COPIER.lock().unwrap();
    copier.failed.remove(&id);
    if owed && !copier.queue.contains(&id) {
        copier.queue.push_back(id.clone());
        WAKE.notify_all();
    }
    drop(copier);
    let _ = app.emit("notes-changed", &Changed { id: &id });
}

#[cfg(target_os = "linux")]
fn background() {
    crate::system::background();
}

#[cfg(target_os = "linux")]
fn publish(temp: &Path, folder: &Path, base: &str) -> io::Result<PathBuf> {
    // RENAME_NOREPLACE publishes atomically on FAT/exFAT too, where hard links do not exist.
    // Both paths belong to the chosen folder; an existing destination is never replaced.
    use std::ffi::CString;
    use std::os::unix::ffi::OsStrExt;
    let source = CString::new(temp.as_os_str().as_bytes())?;
    for number in 1..=10_000u32 {
        let name = if number == 1 {
            format!("{base}.m4a")
        } else {
            format!("{base} {number}.m4a")
        };
        let destination = folder.join(name);
        let target = CString::new(destination.as_os_str().as_bytes())?;
        // SAFETY: both C strings remain live for this call; no pointers escape.
        let result = unsafe {
            libc::renameat2(
                libc::AT_FDCWD,
                source.as_ptr(),
                libc::AT_FDCWD,
                target.as_ptr(),
                libc::RENAME_NOREPLACE,
            )
        };
        match if result == 0 {
            Ok(())
        } else {
            Err(io::Error::last_os_error())
        } {
            Ok(()) => {
                std::fs::File::open(folder)?.sync_all()?;
                return Ok(destination);
            }
            Err(e) if e.kind() == io::ErrorKind::AlreadyExists => continue,
            Err(e) => return Err(e),
        }
    }
    Err(io::Error::new(
        io::ErrorKind::AlreadyExists,
        "every name is taken",
    ))
}

#[cfg(test)]
mod tests {
    use super::{
        Failed, Outcome, UNFINISHED, copy_name, destination, folder_name, offered, publish,
        remove_leftovers, write_copy,
    };
    use delia_audio::WavWriter;
    use delia_audio::m4a::{Aac, m4a_duration_ms};
    use delia_audio::mix::Tracks;
    use delia_store::settings::Settings;
    use std::path::{Path, PathBuf};
    use std::time::{Duration, SystemTime};

    fn folder(name: &str) -> PathBuf {
        let dir =
            std::env::temp_dir().join(format!("delia-audio-copy-{}-{name}", std::process::id()));
        let _ = std::fs::remove_dir_all(&dir);
        std::fs::create_dir_all(&dir).unwrap();
        dir
    }

    // spec: recording R47
    #[test]
    fn a_copys_name_is_its_title_and_start_that_any_disk_takes() {
        assert_eq!(
            copy_name("Weekly sync", "2026-12-02 10:30", "Delia"),
            "Weekly sync 2026-12-02 10.30"
        );
        assert_eq!(
            copy_name("a/b\\c:d?e\"f*g<h>i|j\u{7}k", "2026-12-02 10:30", "Delia"),
            "a-b-c-d-e-f-g-h-i-j-k 2026-12-02 10.30"
        );
        // No dot or space starts it, no space ends it, and a title with nothing left is the fallback.
        assert_eq!(
            copy_name(" ..hidden ", "2026-12-02 10:30", "Delia"),
            "hidden 2026-12-02 10.30"
        );
        assert_eq!(
            copy_name(" . ", "2026-12-02 10:30", "Delia"),
            "Delia 2026-12-02 10.30"
        );
        // At most 200 bytes of title, never cut inside a character.
        let long = "й".repeat(150);
        let name = copy_name(&long, "2026-12-02 10:30", "Delia");
        let title = name.strip_suffix(" 2026-12-02 10.30").unwrap();
        assert_eq!(title.len(), 200);
        #[cfg(windows)]
        {
            assert_eq!(folder_name("D:\\Calls\\Audio"), "Audio");
            assert_eq!(folder_name("E:\\"), "E:\\");
        }
        #[cfg(target_os = "linux")]
        {
            assert_eq!(folder_name("/home/test/Calls/Audio"), "Audio");
            assert_eq!(folder_name("/"), "/");
        }
    }

    // spec: recording R47
    #[test]
    fn a_copy_is_published_under_a_free_name_and_never_replaces_a_file() {
        let dir = folder("publish");
        std::fs::write(dir.join("Call 2026-12-02 10.30.m4a"), b"the user's").unwrap();
        std::fs::create_dir(dir.join("Call 2026-12-02 10.30 2.m4a")).unwrap();
        let temp = dir.join(format!("{UNFINISHED}w-1.m4a"));
        std::fs::write(&temp, b"copy").unwrap();
        let out = publish(&temp, &dir, "Call 2026-12-02 10.30").unwrap();
        assert_eq!(out, dir.join("Call 2026-12-02 10.30 3.m4a"));
        assert_eq!(std::fs::read(&out).unwrap(), b"copy");
        assert_eq!(
            std::fs::read(dir.join("Call 2026-12-02 10.30.m4a")).unwrap(),
            b"the user's"
        );
        assert!(!temp.exists());
        let _ = std::fs::remove_dir_all(dir);
    }

    // spec: recording R47
    #[test]
    fn a_copy_is_published_where_its_path_is_longer_than_windows_short_paths() {
        let dir = folder("long").join("a".repeat(120)).join("b".repeat(60));
        std::fs::create_dir_all(&dir).unwrap();
        let temp = dir.join(format!("{UNFINISHED}w-1.m4a"));
        std::fs::write(&temp, b"copy").unwrap();
        let base = "c".repeat(150);
        let out = publish(&temp, &dir, &base).unwrap();
        assert!(out.as_os_str().len() > 260);
        assert_eq!(out, dir.join(format!("{base}.m4a")));
        assert_eq!(std::fs::read(&out).unwrap(), b"copy");
        let _ = std::fs::remove_dir_all(folder("long"));
    }

    /// A second of a 16 kHz track, not silence.
    fn track(path: &Path) {
        let mut wav = WavWriter::create(path).unwrap();
        let samples: Vec<f32> = (0..16_000)
            .map(|i| ((i % 40) as f32 / 40.0) - 0.5)
            .collect();
        wav.write(&samples).unwrap();
        wav.finish().unwrap();
    }

    // spec: recording R47
    #[test]
    fn a_whole_copy_is_written_read_back_and_published_where_its_path_is_longer_than_windows_short_paths()
     {
        let dir = folder("whole-long")
            .join("a".repeat(120))
            .join("b".repeat(60));
        std::fs::create_dir_all(&dir).unwrap();
        let (mic, system) = (dir.join("mic.wav"), dir.join("system.wav"));
        track(&mic);
        track(&system);
        let tracks = Tracks::open(&mic, &system).unwrap();
        let copy = &delia_audio::config().copy;
        let aac = Aac {
            sample_rate: copy.sample_rate,
            bytes_per_second: copy.aac_bytes_per_second,
        };
        let base = "c".repeat(80);
        let out = write_copy(&tracks, 1000, &dir, &base, "w", aac).unwrap();
        assert_eq!(out, dir.join(format!("{base}.m4a")));
        assert!(out.as_os_str().len() > 260);
        assert!(m4a_duration_ms(&out).unwrap().abs_diff(1000) <= 100);
        drop(tracks);
        let leftovers = std::fs::read_dir(&dir)
            .unwrap()
            .flatten()
            .filter(|entry| entry.file_name().to_string_lossy().starts_with(UNFINISHED))
            .count();
        assert_eq!(leftovers, 0);
        let _ = std::fs::remove_dir_all(folder("whole-long"));
    }

    // spec: recording R47
    #[test]
    fn a_copy_taken_from_the_queue_goes_only_to_the_folder_it_is_owed_to() {
        let mut settings = Settings {
            audio_copy_folder: Some("D:\\Calls".into()),
            audio_copy_writer: Some("w".into()),
            audio_copies_owed: vec!["n1".into()],
            ..Settings::default()
        };
        assert!(matches!(
            destination(&settings, 1, "n1", 1),
            Ok((folder, writer)) if folder == "D:\\Calls" && writer == "w"
        ));
        // Stop saving copies and another folder chosen while it waited: no longer owed, it goes nowhere.
        settings.audio_copies_owed.clear();
        settings.audio_copy_folder = Some("E:\\Other".into());
        assert!(matches!(
            destination(&settings, 3, "n1", 1),
            Err(Outcome::AskedAgain)
        ));
        // Another folder chosen while it waited: that choice asked it again.
        settings.audio_copies_owed = vec!["n1".into()];
        assert!(matches!(
            destination(&settings, 2, "n1", 1),
            Err(Outcome::AskedAgain)
        ));
        settings.audio_copy_folder = None;
        assert!(matches!(
            destination(&settings, 2, "n1", 2),
            Err(Outcome::NoFolder)
        ));
    }

    // spec: recording R47
    #[test]
    fn try_again_is_offered_only_while_the_notes_audio_is_still_kept() {
        let failed = Failed {
            folder: "Calls".into(),
            retry: true,
        };
        assert!(offered(failed.clone(), || true).retry);
        // Delete audio took it since the copy failed.
        assert!(!offered(failed, || false).retry);
        let never = Failed {
            folder: "Calls".into(),
            retry: false,
        };
        assert!(!offered(never, || true).retry);
    }

    // spec: recording R47
    #[test]
    fn only_unfinished_copies_left_behind_are_removed() {
        let dir = folder("leftovers");
        let ours = dir.join(format!("{UNFINISHED}mine-1.m4a"));
        let others_new = dir.join(format!("{UNFINISHED}theirs-1.m4a"));
        let others_old = dir.join(format!("{UNFINISHED}theirs-2.m4a"));
        let a_folder = dir.join(format!("{UNFINISHED}mine-2.m4a"));
        let users = dir.join("Call.m4a");
        for file in [&ours, &others_new, &others_old, &users] {
            std::fs::write(file, b"x").unwrap();
        }
        std::fs::create_dir(&a_folder).unwrap();
        let old = SystemTime::now() - Duration::from_secs(3 * 3600);
        std::fs::File::options()
            .write(true)
            .open(&others_old)
            .unwrap()
            .set_modified(old)
            .unwrap();
        remove_leftovers(&dir, "mine", Duration::from_secs(2 * 3600));
        assert!(!ours.exists(), "this install's");
        assert!(
            !others_old.exists(),
            "another install's, unchanged for longer"
        );
        assert!(others_new.exists(), "another install's, maybe under way");
        assert!(a_folder.is_dir(), "never a folder");
        assert!(users.exists(), "never the user's");
        let _ = std::fs::remove_dir_all(dir);
    }
}
