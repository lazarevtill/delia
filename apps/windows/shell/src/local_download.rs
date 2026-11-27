// Spec: docs/specs/summary.md
//! R30: the file the program on this PC writes with, downloaded by itself once setup is complete, with no decision
//! asked: through the model download path (models R1 to R6), only while the connection is not metered, and not on a PC
//! that cannot run it. When it is in place and no engine was ever chosen, the engine on this PC becomes the engine,
//! once. Remove ends the program, deletes the file and its `.part`, and is remembered until Download.

use crate::notes::NotesState;
use crate::setup::Setup;
use crate::strings::s;
use delia_net::{Http, NetError, install_set_until, set_files, set_installed};
use serde::{Deserialize, Serialize};
use std::fs;
use std::io;
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{LazyLock, Mutex};
use std::thread::JoinHandle;
use std::time::{Duration, Instant};
use tauri::{AppHandle, Emitter, Manager};

#[derive(Deserialize)]
struct ConfigFile {
    download: DownloadConfig,
}

/// `download` of `shared/config/llama-server.json`.
#[derive(Deserialize)]
#[serde(deny_unknown_fields, rename_all = "camelCase")]
struct DownloadConfig {
    min_memory_bytes: u64,
    reserve_bytes: u64,
    cost_check_seconds: u64,
}

static CONFIG: LazyLock<DownloadConfig> = LazyLock::new(|| {
    serde_json::from_str::<ConfigFile>(include_str!("../../../../shared/config/llama-server.json"))
        .expect("shared/config/llama-server.json is valid; a test parses it")
        .download
});

/// In the data folder while the user removed the file, until Download.
const REMOVED: &str = "on-this-pc.removed";

static HTTP: LazyLock<Http> = LazyLock::new(Http::new);

/// What the download is doing now.
#[derive(Clone, Debug, PartialEq)]
enum Phase {
    Idle,
    Running { done: u64, total: u64 },
    Metered,
    Failed(String),
}

struct Driver {
    phase: Phase,
    thread: Option<JoinHandle<()>>,
}

static DRIVER: Mutex<Driver> = Mutex::new(Driver {
    phase: Phase::Idle,
    thread: None,
});
/// Remove, or a metered connection, stops the download; its bytes so far stay (models R5).
static STOP: AtomicBool = AtomicBool::new(false);
static METERED: AtomicBool = AtomicBool::new(false);

/// Why this PC gets no download.
#[derive(Debug, PartialEq, Eq)]
enum Unfit {
    Arm,
    Memory { has: u64 },
    Space { needs: u64, has: u64 },
}

/// Windows on ARM, less memory than the floor, or less free space than the bytes still missing and the reserve.
fn unfit(arm: bool, memory: u64, free: u64, missing: u64) -> Option<Unfit> {
    let needs = missing.saturating_add(CONFIG.reserve_bytes);
    if arm {
        Some(Unfit::Arm)
    } else if memory < CONFIG.min_memory_bytes {
        Some(Unfit::Memory { has: memory })
    } else if missing > 0 && free < needs {
        Some(Unfit::Space { needs, has: free })
    } else {
        None
    }
}

/// What Settings › Summaries and the note's summary area show: one sentence, the share downloaded while it runs, and
/// whether Remove and Download are offered.
#[derive(Debug, PartialEq, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct LocalView {
    sentence: String,
    percent: Option<u8>,
    remove: bool,
    download: bool,
}

fn view(
    installed: bool,
    removed: bool,
    setup_done: bool,
    phase: &Phase,
    why: Option<Unfit>,
    total: u64,
) -> LocalView {
    let gb = crate::setup::gb;
    let shown = |sentence: String, remove: bool, download: bool| LocalView {
        sentence,
        percent: None,
        remove,
        download,
    };
    if installed {
        return shown(s::summary_local_ready(&gb(total)), true, false);
    }
    if removed {
        return shown(s::summary_local_removed(&gb(total)), false, true);
    }
    match (phase, why) {
        (Phase::Running { done, total }, _) => LocalView {
            sentence: s::summary_local_downloading(&gb(*done), &gb(*total)),
            percent: Some(u8::try_from(done.saturating_mul(100) / (*total).max(1)).unwrap_or(100)),
            remove: true,
            download: false,
        },
        (Phase::Metered, _) => shown(s::summary_local_metered(&gb(total)), true, false),
        (_, Some(Unfit::Arm)) => shown(s::summary_local_arm(), false, false),
        (_, Some(Unfit::Memory { has })) => shown(
            s::summary_local_memory(&gb(CONFIG.min_memory_bytes), &gb(has)),
            false,
            false,
        ),
        (_, Some(Unfit::Space { needs, has })) => {
            shown(s::summary_local_space(&gb(needs), &gb(has)), true, true)
        }
        (Phase::Failed(words), None) => shown(words.clone(), true, true),
        (Phase::Idle, None) if !setup_done => {
            shown(s::summary_local_waiting(&gb(total)), false, false)
        }
        (Phase::Idle, None) => shown(s::summary_local_idle(&gb(total)), false, true),
    }
}

/// What a start does: the file is in place, so the default (R30); nothing, as it was removed, this PC cannot run it or
/// a download runs; wait for a connection that is not metered, also when Windows does not say; or download.
#[derive(Debug, PartialEq, Eq)]
enum Begin {
    Default,
    Nothing,
    Metered,
    Download,
}

fn begin(
    installed: bool,
    removed: bool,
    unfit: bool,
    running: bool,
    metered: impl FnOnce() -> Option<bool>,
) -> Begin {
    if installed {
        Begin::Default
    } else if removed || unfit || running {
        Begin::Nothing
    } else if metered().unwrap_or(true) {
        Begin::Metered
    } else {
        Begin::Download
    }
}

/// Whether the user removed the file, until Download.
fn removed(data: &Path) -> bool {
    data.join(REMOVED).exists()
}

/// The folder of the program's file, the set of `shared/config/models.json` it is in.
fn set() -> &'static str {
    crate::local_engine::model_set()
}

/// The bytes of the set's files, all of them.
fn total() -> u64 {
    set_files(set()).iter().map(|f| f.size).sum()
}

/// The bytes still to download: a file's size less what is in place or in its `.part` (models R5).
fn missing(models: &Path) -> u64 {
    let dir = models.join(set());
    set_files(set())
        .iter()
        .map(|f| {
            let have = fs::read_dir(&dir)
                .into_iter()
                .flatten()
                .flatten()
                .filter(|e| e.file_name().to_string_lossy().starts_with(f.file()))
                .filter_map(|e| e.metadata().ok())
                .map(|m| m.len())
                .max()
                .unwrap_or(0);
            f.size - have.min(f.size)
        })
        .sum()
}

/// This PC now: Windows on ARM, its installed memory, and the free space of the data folder's volume.
fn unfit_now(data: &Path) -> Option<Unfit> {
    // Free space Windows does not tell is none: no download, and the next launch looks again.
    let free = delia_store::free_bytes(data).unwrap_or(0);
    unfit(on_arm(), memory(), free, missing(&data.join("models")))
}

/// Windows on ARM runs Delia emulated, where the program would be too slow.
fn on_arm() -> bool {
    use windows_sys::Win32::System::SystemInformation::IMAGE_FILE_MACHINE_ARM64;
    use windows_sys::Win32::System::Threading::{GetCurrentProcess, IsWow64Process2};
    let (mut process, mut native) = (0u16, 0u16);
    // SAFETY: the pseudo handle of this process and two valid out pointers.
    let known = unsafe { IsWow64Process2(GetCurrentProcess(), &mut process, &mut native) } != 0;
    known && native == IMAGE_FILE_MACHINE_ARM64
}

/// The memory installed, in bytes; when Windows does not say, as much as can be, so nothing is refused for it.
fn memory() -> u64 {
    use windows_sys::Win32::System::SystemInformation::GetPhysicallyInstalledSystemMemory;
    let mut kilobytes = 0u64;
    // SAFETY: a valid out pointer.
    if unsafe { GetPhysicallyInstalledSystemMemory(&mut kilobytes) } != 0 {
        kilobytes.saturating_mul(1024)
    } else {
        u64::MAX
    }
}

/// Windows' connection cost: a fixed or variable cost, roaming, or over its data limit is metered; none when Windows
/// does not say, as with no connection, which waits as a metered one does, until the next launch. The speech set that
/// replaces an installed one waits the same way (speech R12).
pub(crate) fn metered() -> Option<bool> {
    use windows::Networking::Connectivity::NetworkInformation;
    let cost = NetworkInformation::GetInternetConnectionProfile()
        .and_then(|p| p.GetConnectionCost())
        .ok()?;
    cost_metered(
        cost.NetworkCostType().ok()?,
        cost.Roaming().ok()?,
        cost.OverDataLimit().ok()?,
    )
}

/// R30: a fixed or variable cost, roaming or over its data limit is metered, an unrestricted cost is not, and an
/// unknown one is not known: no download for it either.
fn cost_metered(
    kind: windows::Networking::Connectivity::NetworkCostType,
    roaming: bool,
    over_limit: bool,
) -> Option<bool> {
    use windows::Networking::Connectivity::NetworkCostType;
    match kind {
        _ if roaming || over_limit => Some(true),
        NetworkCostType::Fixed | NetworkCostType::Variable => Some(true),
        NetworkCostType::Unrestricted => Some(false),
        _ => None,
    }
}

fn data(app: &AppHandle) -> Option<PathBuf> {
    app.try_state::<NotesState>()
        .map(|notes| notes.data_dir.root().to_path_buf())
}

fn emit(app: &AppHandle) {
    let _ = app.emit("summary-local-changed", ());
}

/// At launch once the notes are open, and when setup completes: the download starts unless the file is in place,
/// the user removed it, this PC cannot run it, the connection is metered, or it runs already.
pub(crate) fn start(app: &AppHandle) {
    let (Some(data), Some(setup)) = (data(app), app.try_state::<Setup>()) else {
        return;
    };
    if !setup.is_complete() {
        return;
    }
    let models = data.join("models");
    let installed = set_installed(&models, set());
    let unfit = !installed && unfit_now(&data).is_some();
    {
        // Under the driver's lock, which Remove takes to leave its mark: a start never begins after it.
        let mut driver = DRIVER.lock().unwrap();
        let running = driver.thread.as_ref().is_some_and(|t| !t.is_finished());
        match begin(installed, removed(&data), unfit, running, metered) {
            Begin::Default => {
                drop(driver);
                crate::summary::choose_by_default(app);
            }
            Begin::Nothing => {}
            Begin::Metered => driver.phase = Phase::Metered,
            Begin::Download => {
                STOP.store(false, Ordering::SeqCst);
                METERED.store(false, Ordering::SeqCst);
                driver.phase = Phase::Running {
                    done: 0,
                    total: total(),
                };
                let worker = app.clone();
                driver.thread = std::thread::Builder::new()
                    .name("delia-on-this-pc".into())
                    .spawn(move || run(&worker, &models))
                    .ok();
                if driver.thread.is_none() {
                    driver.phase = Phase::Idle;
                }
            }
        }
    }
    emit(app);
}

/// A look at the connection's cost every `costCheckSeconds` of a download, as its progress comes in: here and for the
/// speech set that replaces an installed one (speech R12).
pub(crate) struct CostWatch(Instant);

impl CostWatch {
    pub(crate) fn new() -> CostWatch {
        CostWatch(Instant::now())
    }

    /// True once the connection is metered, or Windows no longer says, which stops the download.
    pub(crate) fn turned_metered(&mut self) -> bool {
        if self.0.elapsed() < Duration::from_secs(CONFIG.cost_check_seconds) {
            return false;
        }
        self.0 = Instant::now();
        metered().unwrap_or(true)
    }
}

/// The download, its progress at most every `progressIntervalMs`, and a look at the connection's cost every
/// `costCheckSeconds`, which stops it when it turned metered.
fn run(app: &AppHandle, models: &Path) {
    let every = crate::setup::progress_interval();
    let (mut shown, mut watch) = (Instant::now(), CostWatch::new());
    let mut report = |done: u64, total: u64| {
        if watch.turned_metered() {
            METERED.store(true, Ordering::SeqCst);
            STOP.store(true, Ordering::SeqCst);
        }
        if shown.elapsed() >= every {
            shown = Instant::now();
            DRIVER.lock().unwrap().phase = Phase::Running { done, total };
            emit(app);
        }
    };
    let result = install_set_until(&HTTP, models, set(), &mut report, &STOP);
    DRIVER.lock().unwrap().phase = match &result {
        Ok(()) => Phase::Idle,
        Err(NetError::Stopped) if METERED.load(Ordering::SeqCst) => Phase::Metered,
        Err(NetError::Stopped) => Phase::Idle,
        Err(e) => Phase::Failed(crate::setup::download_failed(e)),
    };
    if result.is_ok() {
        crate::summary::choose_by_default(app);
    }
    emit(app);
}

/// Settings › Summaries and the note's summary area: what the download is doing.
#[tauri::command(async)]
pub fn summary_local(app: AppHandle) -> LocalView {
    let Some(data) = data(&app) else {
        return view(false, false, false, &Phase::Idle, None, total());
    };
    let setup_done = app.try_state::<Setup>().is_some_and(|s| s.is_complete());
    let models = data.join("models");
    let phase = DRIVER.lock().unwrap().phase.clone();
    view(
        set_installed(&models, set()),
        removed(&data),
        setup_done,
        &phase,
        unfit_now(&data),
        total(),
    )
}

/// R30: Remove: the download stops, the program ends, the file and its `.part` are deleted, and the removal is kept,
/// so nothing downloads it again until Download.
#[tauri::command(async)]
pub fn summary_local_remove(app: AppHandle) -> Result<(), String> {
    let data = data(&app).ok_or_else(|| s::error_unexpected("no notes"))?;
    let removed = remove_now(&data);
    emit(&app);
    removed.map_err(|e| s::error_unexpected(&e.to_string()))
}

/// R30: Remove, in its order: its mark, the download's stop and its thread taken under the driver's lock, so no start
/// begins after it; then every run on this PC stops as Cancel does, before the program ends; then the file and its
/// `.part` go while no start of the program can begin.
fn remove_now(data: &Path) -> io::Result<()> {
    let running = {
        let mut driver = DRIVER.lock().unwrap();
        fs::write(data.join(REMOVED), b"")?;
        STOP.store(true, Ordering::SeqCst);
        driver.phase = Phase::Idle;
        driver.thread.take()
    };
    if let Some(thread) = running {
        let _ = thread.join();
    }
    crate::summary_run::cancel_on_this_pc();
    crate::local_engine::ended_while(|| remove_files(&data.join("models")))
}

/// R30: Download forgets the removal.
fn forget_removal(data: &Path) -> io::Result<()> {
    match fs::remove_file(data.join(REMOVED)) {
        Err(e) if e.kind() != io::ErrorKind::NotFound => Err(e),
        _ => Ok(()),
    }
}

/// The set's folder, with the file and its `.part`; one already gone is no failure.
fn remove_files(models: &Path) -> io::Result<()> {
    match fs::remove_dir_all(models.join(set())) {
        Err(e) if e.kind() != io::ErrorKind::NotFound => Err(e),
        _ => Ok(()),
    }
}

/// R30: Download: the removal is forgotten and the download starts as at launch.
#[tauri::command(async)]
pub fn summary_local_download(app: AppHandle) -> Result<(), String> {
    let data = data(&app).ok_or_else(|| s::error_unexpected("no notes"))?;
    forget_removal(&data).map_err(|e| s::error_unexpected(&e.to_string()))?;
    DRIVER.lock().unwrap().phase = Phase::Idle;
    start(&app);
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;

    const GB: u64 = 1_000_000_000;

    // spec: summary R30, speech R12: the speech set's own download does not hold this one back.
    #[test]
    fn an_update_that_changes_the_engines_set_does_not_hold_the_download() {
        use crate::setup::tests::{earlier_sets, saved_complete};
        let setup_done = crate::setup::launch_runner(&saved_complete(), earlier_sets)
            .unwrap()
            .is_complete();
        let shown = view(false, false, setup_done, &Phase::Idle, None, 5 * GB);
        assert_eq!(
            shown.sentence,
            s::summary_local_idle(&crate::setup::gb(5 * GB))
        );
    }

    // spec: summary R30
    #[test]
    fn a_pc_on_arm_with_too_little_memory_or_space_gets_no_download() {
        let enough = CONFIG.min_memory_bytes;
        assert_eq!(unfit(true, enough, 100 * GB, 5 * GB), Some(Unfit::Arm));
        assert_eq!(
            unfit(false, enough - 1, 100 * GB, 5 * GB),
            Some(Unfit::Memory { has: enough - 1 })
        );
        let needs = 5 * GB + CONFIG.reserve_bytes;
        assert_eq!(
            unfit(false, enough, needs - 1, 5 * GB),
            Some(Unfit::Space {
                needs,
                has: needs - 1
            })
        );
        assert_eq!(unfit(false, enough, needs, 5 * GB), None);
        assert_eq!(
            unfit(false, enough, 0, 0),
            None,
            "nothing missing needs no space"
        );
        assert_eq!(CONFIG.min_memory_bytes, 16 * GB);
    }

    // spec: summary R30
    #[test]
    fn settings_shows_one_sentence_with_the_progress_and_remove_or_download() {
        let total = 5 * GB;
        let ready = view(true, false, true, &Phase::Idle, None, total);
        assert_eq!(
            (ready.remove, ready.download, ready.percent),
            (true, false, None)
        );
        let running = view(
            false,
            false,
            true,
            &Phase::Running { done: GB, total },
            None,
            total,
        );
        assert_eq!(
            (running.remove, running.download, running.percent),
            (true, false, Some(20))
        );
        let removed = view(false, true, true, &Phase::Idle, None, total);
        assert_eq!((removed.remove, removed.download), (false, true));
        let arm = view(false, false, true, &Phase::Idle, Some(Unfit::Arm), total);
        assert_eq!((arm.remove, arm.download), (false, false));
        assert_eq!(arm.sentence, s::summary_local_arm());
        let metered = view(false, false, true, &Phase::Metered, None, total);
        assert_eq!(
            metered.sentence,
            s::summary_local_metered(&crate::setup::gb(total))
        );
        let waiting = view(false, false, false, &Phase::Idle, None, total);
        assert_eq!((waiting.remove, waiting.download), (false, false));
        let failed = view(false, false, true, &Phase::Failed("no".into()), None, total);
        assert_eq!((failed.sentence.as_str(), failed.download), ("no", true));
        for shown in [ready, running, removed, arm, metered, waiting, failed] {
            let words = shown.sentence.to_lowercase();
            for plain in ["model", "disk", "device"] {
                assert!(!words.contains(plain), "{words}");
            }
        }
    }

    // spec: summary R30
    #[test]
    fn a_cost_windows_does_not_know_is_no_unmetered_connection() {
        use windows::Networking::Connectivity::NetworkCostType;
        assert_eq!(
            cost_metered(NetworkCostType::Unrestricted, false, false),
            Some(false)
        );
        assert_eq!(
            cost_metered(NetworkCostType::Fixed, false, false),
            Some(true)
        );
        assert_eq!(
            cost_metered(NetworkCostType::Variable, false, false),
            Some(true)
        );
        assert_eq!(
            cost_metered(NetworkCostType::Unrestricted, true, false),
            Some(true),
            "roaming"
        );
        assert_eq!(
            cost_metered(NetworkCostType::Unrestricted, false, true),
            Some(true),
            "over its limit"
        );
        assert_eq!(cost_metered(NetworkCostType::Unknown, false, false), None);
    }

    // spec: summary R30
    #[test]
    fn a_start_downloads_only_when_nothing_holds_it_back() {
        let go = |installed, removed, unfit, running, metered| {
            begin(installed, removed, unfit, running, || metered)
        };
        assert_eq!(go(false, false, false, false, Some(false)), Begin::Download);
        assert_eq!(go(true, false, false, false, Some(false)), Begin::Default);
        assert_eq!(
            go(false, true, false, false, Some(false)),
            Begin::Nothing,
            "removed"
        );
        assert_eq!(
            go(false, false, true, false, Some(false)),
            Begin::Nothing,
            "this PC cannot"
        );
        assert_eq!(
            go(false, false, false, true, Some(false)),
            Begin::Nothing,
            "one runs"
        );
        assert_eq!(go(false, false, false, false, Some(true)), Begin::Metered);
        assert_eq!(
            go(false, false, false, false, None),
            Begin::Metered,
            "an unknown cost waits too"
        );
    }

    // spec: summary R30
    #[test]
    fn remove_stops_first_then_deletes_and_is_remembered_until_download() {
        // Remove ends the program: no test that runs the fake program goes on meanwhile.
        let _one = crate::local_engine::tests::one();
        let data = std::env::temp_dir().join(format!("delia-remove-{}", std::process::id()));
        let _ = fs::remove_dir_all(&data);
        let set_dir = data.join("models").join(set());
        fs::create_dir_all(&set_dir).unwrap();
        fs::write(set_dir.join("part.bin"), b"x").unwrap();
        STOP.store(false, Ordering::SeqCst);
        remove_now(&data).unwrap();
        assert!(STOP.load(Ordering::SeqCst), "the download was told to stop");
        assert!(data.join(REMOVED).exists(), "the removal is remembered");
        assert!(!set_dir.exists(), "the file and its part are gone");
        assert_eq!(
            begin(false, removed(&data), false, false, || Some(false)),
            Begin::Nothing
        );
        forget_removal(&data).unwrap();
        assert!(!removed(&data));
        forget_removal(&data).unwrap();
        let _ = fs::remove_dir_all(&data);
    }

    // spec: summary R30
    #[test]
    fn remove_deletes_the_file_and_its_part_and_what_is_missing_counts_the_part() {
        let models = std::env::temp_dir().join(format!("delia-on-this-pc-{}", std::process::id()));
        let _ = fs::remove_dir_all(&models);
        let file = set_files(set())[0];
        fs::create_dir_all(models.join(set())).unwrap();
        assert_eq!(missing(&models), total());
        let part = models
            .join(set())
            .join(format!("{}.0123456789abcdef.part", file.file()));
        fs::write(&part, vec![0u8; 1000]).unwrap();
        assert_eq!(missing(&models), total() - 1000);
        remove_files(&models).unwrap();
        assert!(!models.join(set()).exists());
        remove_files(&models).unwrap();
        let _ = fs::remove_dir_all(&models);
    }
}
