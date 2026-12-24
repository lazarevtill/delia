// Spec: docs/specs/updates.md
//! Delia's own updates (R1 to R6): a look at the signed release list once a day, the newer installer downloaded in the
//! background, and its install at the next launch or on Restart to update. Only a build made with `DELIA_UPDATE_URL`
//! and a public key in `shared/config/updates.json` has them, and only on Windows, whose installer replaces the app.

use crate::local_download::{CostWatch, metered};
use crate::login::LOGIN_ARG;
use crate::notes::NotesState;
use crate::strings::s;
use delia_core::log::log;
use delia_net::update::{Release, fetch_list};
use delia_net::{Http, NetError, download_file_until, sha256_of};
use delia_store::settings::save_settings;
use serde::{Deserialize, Serialize};
use std::ffi::OsString;
use std::fs;
use std::io;
use std::path::{Path, PathBuf};
use std::process::Command;
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::mpsc::{Receiver, Sender, channel};
use std::sync::{LazyLock, Mutex};
use std::time::Duration;
use tauri::{AppHandle, Emitter, Manager, State};

#[derive(Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
struct Config {
    public_key: String,
    check_hours: u64,
    retry_minutes: u64,
    manifest_max_bytes: u64,
}

static CONFIG: LazyLock<Config> = LazyLock::new(|| {
    serde_json::from_str(include_str!("../../../../shared/config/updates.json"))
        .expect("shared/config/updates.json is valid; a test parses it")
});

const RUNNING: &str = env!("CARGO_PKG_VERSION");
/// In the data folder: the downloaded installer, the signed list that names it, and the version an install was tried of.
const FOLDER: &str = "updates";
const LIST: &str = "latest.json";
const TRIED: &str = "tried";

/// R1: where this build looks for updates; none in a build made without it, or without a key to check them.
fn server() -> Option<&'static str> {
    option_env!("DELIA_UPDATE_URL")
        .map(|url| url.trim_end_matches('/'))
        .filter(|url| cfg!(windows) && url.starts_with("https://") && !CONFIG.public_key.is_empty())
}

#[derive(Clone, Debug, PartialEq, Serialize)]
#[serde(tag = "kind", rename_all = "camelCase")]
pub enum Phase {
    /// Nothing looked for yet in this run, or it waits for a call or a connection that is not metered.
    Idle,
    Checking,
    Current,
    Downloading {
        version: String,
        percent: u64,
    },
    Ready {
        version: String,
    },
    Failed,
}

static PHASE: Mutex<Phase> = Mutex::new(Phase::Idle);
/// Wakes the thread that looks: true for the user's click, which looks whatever the switch and the connection's cost.
static WAKE: Mutex<Option<Sender<bool>>> = Mutex::new(None);
/// R4: Restart to update was clicked: the installer starts as Delia exits.
static INSTALL: AtomicBool = AtomicBool::new(false);

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
pub struct UpdateView {
    /// Whether this build updates itself; without it Settings shows the version alone.
    available: bool,
    auto: bool,
    phase: Phase,
}

fn show(app: &AppHandle, phase: Phase) {
    *PHASE.lock().unwrap() = phase;
    let _ = app.emit("update-changed", ());
}

fn folder(app: &AppHandle) -> PathBuf {
    app.state::<NotesState>().data_dir.root().join(FOLDER)
}

/// R3, R4: the downloaded installer that may run: its list still carries Delia's signature and names a newer version,
/// and its bytes are the ones the list names.
fn staged(dir: &Path, running: &str, key: &str) -> Option<(Release, PathBuf)> {
    let release = Release::read(&fs::read(dir.join(LIST)).ok()?, key)?;
    let file = dir.join(&release.file);
    let whole = sha256_of(&file).is_ok_and(|hash| hash.eq_ignore_ascii_case(&release.sha256));
    (release.newer_than(running) && whole).then_some((release, file))
}

/// R3: the installer to run at this launch, marked as tried first: an install that did not take is not tried again by
/// itself, so a launch never loops. An installer that no longer serves is deleted.
fn due(dir: &Path, running: &str, key: &str) -> Option<PathBuf> {
    let Some((release, file)) = staged(dir, running, key) else {
        // A download still under way has its `.part` and no list, and is kept to go on from.
        if dir.join(LIST).exists() {
            clear(dir);
        }
        return None;
    };
    let tried = dir.join(TRIED);
    if fs::read_to_string(&tried).is_ok_and(|version| version == release.version) {
        return None;
    }
    // Without the mark on disk the install could repeat at every launch, so it does not run.
    fs::write(&tried, &release.version).ok()?;
    Some(file)
}

/// R3: deletes what an update left. The installer that started this launch may still be ending, and its file held: the
/// list then stays, so the next launch deletes the rest.
fn clear(dir: &Path) {
    let Ok(entries) = fs::read_dir(dir) else {
        return;
    };
    let held = entries
        .flatten()
        .filter(|entry| entry.file_name() != LIST)
        .any(|entry| fs::remove_file(entry.path()).is_err());
    if !held {
        let _ = fs::remove_dir_all(dir);
    }
}

/// R3, R4: the installer's options: silent at a launch at login, else its small progress window; then Delia again, in
/// the tray after a launch at login.
fn options(login: bool) -> Vec<OsString> {
    let quiet = if login { "/S" } else { "/P" };
    let mut args: Vec<OsString> = vec![quiet.into(), "/UPDATE".into(), "/R".into()];
    if login {
        args.extend(["/ARGS".into(), LOGIN_ARG.into()]);
    }
    args
}

fn install(file: &Path, login: bool) -> bool {
    match Command::new(file).args(options(login)).spawn() {
        Ok(_) => true,
        Err(e) => {
            log("an update's installer did not start", &[("error", &e)]);
            false
        }
    }
}

/// R3: at launch, before anything opens: installs the update downloaded earlier. True when the installer started, and
/// this launch ends for it.
pub(crate) fn at_launch(data: &Path, login: bool) -> bool {
    server().is_some()
        && due(&data.join(FOLDER), RUNNING, &CONFIG.public_key)
            .is_some_and(|file| install(&file, login))
}

/// R4: as Delia exits after Restart to update, once everything is saved.
pub(crate) fn at_exit(app: &AppHandle) {
    if INSTALL.load(Ordering::SeqCst)
        && let Some((release, file)) = staged(&folder(app), RUNNING, &CONFIG.public_key)
    {
        let _ = fs::write(folder(app).join(TRIED), release.version);
        install(&file, false);
    }
}

/// R1: looks at launch, then every `checkHours`, or `retryMinutes` after a look that could not end.
pub(crate) fn start(app: &AppHandle) {
    let Some(server) = server() else {
        return;
    };
    let (wake, woken) = channel();
    *WAKE.lock().unwrap() = Some(wake);
    let app = app.clone();
    let started = std::thread::Builder::new()
        .name("delia-update".into())
        .spawn(move || follow(&app, server, &woken));
    if started.is_err() {
        log("could not start the update check", &[]);
    }
}

fn follow(app: &AppHandle, server: &str, woken: &Receiver<bool>) {
    let mut asked = false;
    loop {
        let auto = app
            .state::<NotesState>()
            .settings
            .lock()
            .unwrap()
            .auto_update;
        let done = !(asked || auto) || look(app, server, asked);
        let wait = if done {
            CONFIG.check_hours * 60
        } else {
            CONFIG.retry_minutes
        };
        asked = woken
            .recv_timeout(Duration::from_secs(wait * 60))
            .unwrap_or(false);
    }
}

/// R1, R2: one look: the list, and the installer when it names a newer Delia. Whether it came to an end; one that waits
/// for a call, for a connection that is not metered or for the server did not.
fn look(app: &AppHandle, server: &str, asked: bool) -> bool {
    if crate::call::on() || (!asked && metered().unwrap_or(true)) {
        // Said to a click only: what an earlier look found stays.
        if asked {
            show(app, Phase::Failed);
        }
        return false;
    }
    show(app, Phase::Checking);
    let dir = folder(app);
    match get(app, server, &dir, asked) {
        Ok(phase) => {
            show(app, phase);
            true
        }
        Err(e) => {
            let ready = staged(&dir, RUNNING, &CONFIG.public_key);
            show(
                app,
                match (ready, &e) {
                    (Some((release, _)), _) => Phase::Ready {
                        version: release.version,
                    },
                    (None, NetError::Stopped) => Phase::Idle,
                    (None, _) => Phase::Failed,
                },
            );
            log("the update check did not end", &[]);
            false
        }
    }
}

/// R3, R5: whether a download under way stops: for a call always; one the user did not ask for also once the switch is
/// off or the connection turned metered.
fn pauses(call: bool, asked: bool, auto: bool, metered: impl FnOnce() -> bool) -> bool {
    call || (!asked && (!auto || metered()))
}

fn get(app: &AppHandle, server: &str, dir: &Path, asked: bool) -> Result<Phase, NetError> {
    let io = |e: io::Error| NetError::Io(e.to_string());
    let http = Http::new();
    let list = fetch_list(&http, server, CONFIG.manifest_max_bytes)?;
    let release = Release::read(&list, &CONFIG.public_key)
        .ok_or_else(|| NetError::Checksum { file: LIST.into() })?;
    if !release.newer_than(RUNNING) {
        return Ok(Phase::Current);
    }
    let version = release.version.clone();
    fs::create_dir_all(dir).map_err(io)?;
    // An installer of another version goes, its list first, so no launch takes the one for the other.
    if staged(dir, RUNNING, &CONFIG.public_key).is_none_or(|(old, _)| old != release) {
        for entry in fs::read_dir(dir).map_err(io)?.flatten() {
            let name = entry.file_name();
            let name = name.to_string_lossy();
            if name != TRIED && !name.starts_with(&release.file) {
                let _ = fs::remove_file(entry.path());
            }
        }
        let stop = AtomicBool::new(false);
        let (mut shown, mut cost) = (u64::MAX, CostWatch::new());
        let mut progress = |done: u64| {
            // Recording R45: a call comes first; the bytes so far stay for the next look.
            let auto = app
                .state::<NotesState>()
                .settings
                .lock()
                .unwrap()
                .auto_update;
            if pauses(crate::call::on(), asked, auto, || cost.turned_metered()) {
                stop.store(true, Ordering::SeqCst);
            }
            let percent = done * 100 / release.size.max(1);
            if percent != shown {
                shown = percent;
                show(
                    app,
                    Phase::Downloading {
                        version: version.clone(),
                        percent,
                    },
                );
            }
        };
        download_file_until(&http, &release.installer(server), dir, &mut progress, &stop)?;
        fs::write(dir.join(LIST), &list).map_err(io)?;
    }
    Ok(Phase::Ready { version })
}

#[tauri::command(async)]
pub fn update_get(state: State<NotesState>) -> UpdateView {
    UpdateView {
        available: server().is_some(),
        auto: state.settings.lock().unwrap().auto_update,
        phase: PHASE.lock().unwrap().clone(),
    }
}

/// R5: the Settings switch, saved before it is taken (recording R28); on looks at once.
#[tauri::command(async)]
pub fn update_auto_set(state: State<NotesState>, on: bool) -> Result<(), String> {
    let mut settings = state.settings.lock().unwrap();
    let mut changed = settings.clone();
    changed.auto_update = on;
    save_settings(&state.data_dir, &changed).map_err(|e| s::settings_error_save(&e.to_string()))?;
    *settings = changed;
    drop(settings);
    if on {
        wake(false);
    }
    Ok(())
}

fn wake(asked: bool) {
    if let Some(sender) = &*WAKE.lock().unwrap() {
        let _ = sender.send(asked);
    }
}

/// R1: Check for updates.
#[tauri::command(async)]
pub fn update_check() {
    wake(true);
}

/// R4: Restart to update: quits as Quit does and starts the installer once everything is saved; refused while a
/// recording runs or is being saved.
#[tauri::command(async)]
pub fn update_install(app: AppHandle, state: State<NotesState>) -> Result<(), String> {
    if state.notes.status().recording.is_some() || state.notes.is_ending() {
        return Err(s::update_recording().to_string());
    }
    if staged(&folder(&app), RUNNING, &CONFIG.public_key).is_none() {
        show(&app, Phase::Failed);
        return Err(s::update_failed().to_string());
    }
    INSTALL.store(true, Ordering::SeqCst);
    crate::quit(&app);
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::{CONFIG, LIST, TRIED, due, options, pauses, staged};
    use std::fs;
    use std::path::PathBuf;

    /// The key and the list of `shared/fixtures/updates/lists.json` that names 0.4.0, whose installer's sha256 is not
    /// that of any bytes here; `whole.json` beside it is signed for the bytes `an installer`.
    struct Case {
        dir: PathBuf,
        key: String,
        file: String,
    }

    fn case(name: &str) -> Case {
        let fixture: serde_json::Value = serde_json::from_str(include_str!(
            "../../../../shared/fixtures/updates/staged.json"
        ))
        .unwrap();
        let dir = std::env::temp_dir().join(format!("delia-update-{name}-{}", std::process::id()));
        let _ = fs::remove_dir_all(&dir);
        fs::create_dir_all(&dir).unwrap();
        let file = fixture["file"].as_str().unwrap().to_string();
        fs::write(dir.join(LIST), fixture["list"].to_string()).unwrap();
        fs::write(dir.join(&file), fixture["bytes"].as_str().unwrap()).unwrap();
        Case {
            dir,
            key: fixture["publicKey"].as_str().unwrap().into(),
            file,
        }
    }

    // spec: updates R3
    #[test]
    fn a_launch_installs_a_downloaded_update_once() {
        let c = case("once");
        assert_eq!(due(&c.dir, "0.3.0", &c.key), Some(c.dir.join(&c.file)));
        assert_eq!(
            due(&c.dir, "0.3.0", &c.key),
            None,
            "an install that did not take is not tried again at each launch"
        );
        assert!(
            staged(&c.dir, "0.3.0", &c.key).is_some(),
            "Restart to update still can"
        );
        assert_eq!(due(&c.dir, "0.4.0", &c.key), None);
        assert!(!c.dir.exists(), "once it runs, its installer goes");
    }

    // spec: updates R2 R3
    #[test]
    fn an_installer_whose_bytes_changed_never_runs() {
        let c = case("changed");
        fs::write(c.dir.join(&c.file), "another one!").unwrap();
        assert_eq!(due(&c.dir, "0.3.0", &c.key), None);
        assert!(!c.dir.join(TRIED).exists());
    }

    // spec: updates R3
    #[cfg(windows)]
    #[test]
    fn an_installer_still_ending_is_deleted_at_a_later_launch() {
        use std::os::windows::fs::OpenOptionsExt;
        let c = case("held");
        let held = fs::OpenOptions::new()
            .read(true)
            .share_mode(1)
            .open(c.dir.join(&c.file))
            .unwrap();
        assert_eq!(due(&c.dir, "0.4.0", &c.key), None);
        assert!(c.dir.join(&c.file).exists());
        drop(held);
        assert_eq!(due(&c.dir, "0.4.0", &c.key), None);
        assert!(!c.dir.exists());
    }

    // spec: updates R3
    #[test]
    fn a_download_under_way_is_kept() {
        let c = case("part");
        fs::remove_file(c.dir.join(LIST)).unwrap();
        assert_eq!(due(&c.dir, "0.3.0", &c.key), None);
        assert!(c.dir.join(&c.file).exists());
        fs::remove_dir_all(&c.dir).unwrap();
    }

    // spec: updates R3 R5
    #[test]
    fn the_switch_a_call_and_a_metered_connection_stop_a_download() {
        assert!(!pauses(false, false, true, || false));
        assert!(pauses(true, true, true, || false), "a call stops both");
        assert!(pauses(false, false, true, || true));
        assert!(pauses(false, false, false, || false), "the switch went off");
        assert!(
            !pauses(false, true, false, || true),
            "the user asked for this one"
        );
    }

    // spec: updates R3 R4
    #[test]
    fn delia_comes_back_as_it_was_started() {
        assert_eq!(options(true), ["/S", "/UPDATE", "/R", "/ARGS", "--login"]);
        assert_eq!(options(false), ["/P", "/UPDATE", "/R"]);
        assert!(CONFIG.check_hours > 0 && CONFIG.retry_minutes > 0);
    }
}
