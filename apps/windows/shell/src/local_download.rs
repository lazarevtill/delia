// Spec: docs/specs/summary.md
//! R30: the file the program on this PC writes with, downloaded by itself once setup is complete, with no decision
//! asked: through the model download path (models R1 to R6), only while the connection is not metered unless the user
//! clicks Download anyway, never during a call (recording R45), and not on a PC that cannot run it. When it is in place
//! and no engine was ever chosen, or a Download and use waits for it, the engine on this PC becomes the engine, once,
//! and the notes saved ready meanwhile for it run. Remove ends the program, deletes the file and its `.part`, and is
//! remembered until Download.

use crate::notes::NotesState;
use crate::setup::Setup;
use crate::strings::s;
use crate::summary_run::Host;
use delia_net::{Http, NetError, install_set_until, set_files, set_installed};
use delia_store::settings::Settings;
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
    Running {
        done: u64,
        total: u64,
    },
    Metered,
    /// Recording R45: held, or stopped, by a call, until it ends; whether it is a Download anyway.
    Call(bool),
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
/// Remove, a metered connection or a call stops the download; its bytes so far stay (models R5).
static STOP: AtomicBool = AtomicBool::new(false);
static METERED: AtomicBool = AtomicBool::new(false);
static CALLED: AtomicBool = AtomicBool::new(false);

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

/// Why this PC cannot run it, in one sentence.
fn unfit_words(why: &Unfit) -> String {
    let gb = crate::setup::gb;
    match why {
        Unfit::Arm => s::summary_local_arm(),
        Unfit::Memory { has } => s::summary_local_memory(&gb(CONFIG.min_memory_bytes), &gb(*has)),
        Unfit::Space { needs, has } => s::summary_local_space(&gb(*needs), &gb(*has)),
    }
}

/// The download's size, rounded up to a tenth, so what a metered connection pays never reads as less than it is.
fn size(bytes: u64) -> String {
    crate::setup::gb(bytes.div_ceil(100_000_000) * 100_000_000)
}

/// What the card offers while another engine or none writes: Use On this PC, or Download and use it.
#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize)]
#[serde(rename_all = "camelCase")]
pub enum Offer {
    Use,
    DownloadAndUse,
}

/// What Settings › Summaries and the note's summary area show: one sentence, the share downloaded while it runs,
/// whether Remove and Download are offered, Download anyway with the download's size while the connection's cost holds
/// it back, the offer to use it, whether the sentence is why this PC cannot run it, and whether the file is in place.
#[derive(Debug, PartialEq, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct LocalView {
    sentence: String,
    percent: Option<u8>,
    remove: bool,
    download: bool,
    anyway: Option<String>,
    offer: Option<Offer>,
    unfit: bool,
    ready: bool,
}

fn view(
    installed: bool,
    removed: bool,
    setup_done: bool,
    phase: &Phase,
    why: Option<Unfit>,
    total: u64,
) -> LocalView {
    let shown = |sentence: String, remove: bool, download: bool| LocalView {
        sentence,
        percent: None,
        remove,
        download,
        anyway: None,
        offer: None,
        unfit: false,
        ready: false,
    };
    if installed {
        return LocalView {
            ready: true,
            ..shown(s::summary_local_ready(&size(total)), true, false)
        };
    }
    if removed {
        return shown(s::summary_local_removed(&size(total)), false, true);
    }
    match (phase, why) {
        (Phase::Running { done, total }, _) => LocalView {
            percent: Some(u8::try_from(done.saturating_mul(100) / (*total).max(1)).unwrap_or(100)),
            ..shown(
                s::summary_local_downloading(&crate::setup::gb(*done), &size(*total)),
                true,
                false,
            )
        },
        (Phase::Metered, _) => LocalView {
            anyway: Some(size(total)),
            ..shown(s::summary_local_metered(&size(total)), true, false)
        },
        (Phase::Call(_), None) => shown(s::summary_local_call(&size(total)), true, false),
        (_, Some(why)) => {
            let space = matches!(why, Unfit::Space { .. });
            LocalView {
                unfit: true,
                ..shown(unfit_words(&why), space, space)
            }
        }
        (Phase::Failed(words), None) => shown(words.clone(), true, true),
        (Phase::Idle, None) if !setup_done => {
            shown(s::summary_local_waiting(&size(total)), false, false)
        }
        (Phase::Idle, None) => shown(s::summary_local_idle(&size(total)), false, true),
    }
}

/// R30: the card's offer: none while the engine on this PC is the engine or about to be (`coming`), Use On this PC
/// once its file is in place, else Download and use it, unless this PC cannot run it.
fn offer(installed: bool, unfit: bool, coming: bool) -> Option<Offer> {
    if coming || (!installed && unfit) {
        None
    } else if installed {
        Some(Offer::Use)
    } else {
        Some(Offer::DownloadAndUse)
    }
}

/// R30: a choice of On this PC, or Use On this PC, is refused with the reason while this PC cannot run it (`why`) and
/// its file is not in place.
fn refusal(installed: bool, why: Option<&Unfit>) -> Result<(), String> {
    match why {
        Some(why) if !installed => Err(unfit_words(why)),
        _ => Ok(()),
    }
}

/// R30: what Use On this PC does: with its file in place it is chosen at once, else Download and use it, refused as
/// the choice is.
fn on_use(installed: bool, why: Option<&Unfit>) -> Result<Offer, String> {
    refusal(installed, why)?;
    Ok(if installed {
        Offer::Use
    } else {
        Offer::DownloadAndUse
    })
}

/// R30: whether the engine on this PC writes the next note saved ready once its file is in place: it is the engine, or
/// none is and the one default or a Download and use waits for the file.
pub(crate) fn writes_next(settings: &Settings) -> bool {
    match settings.summary_engine.as_deref() {
        Some(id) => id == crate::summary::on_this_pc_id(),
        None => settings.summary_default_pending || settings.summary_use_pending,
    }
}

/// R28: whether the download runs now, or waits for a call to end (recording R45), so a request that finds no file says
/// it writes once it ends.
pub(crate) fn downloading() -> bool {
    matches!(
        DRIVER.lock().unwrap().phase,
        Phase::Running { .. } | Phase::Call(_)
    )
}

/// What a start does: the file is in place, so the default (R30); nothing, as it was removed, this PC cannot run it or
/// a download runs; wait for the end of a `call`, a click's too (recording R45); wait for a connection that is not
/// metered, also when Windows does not say, unless the user clicked Download anyway (`anyway`); or download.
#[derive(Debug, PartialEq, Eq)]
enum Begin {
    Default,
    Nothing,
    Call,
    Metered,
    Download,
}

fn begin(
    installed: bool,
    removed: bool,
    unfit: bool,
    running: bool,
    anyway: bool,
    call: bool,
    metered: impl FnOnce() -> Option<bool>,
) -> Begin {
    if installed {
        Begin::Default
    } else if removed || unfit || running {
        Begin::Nothing
    } else if call {
        Begin::Call
    } else if stops_for_cost(anyway, metered) {
        Begin::Metered
    } else {
        Begin::Download
    }
}

/// Recording R45: whether a start is a Download anyway: its own click's, or one a call held, which a start that comes
/// before the call's end is told keeps.
fn anyway_now(before: &Phase, anyway: bool) -> bool {
    anyway || resumes(before) == Some(true)
}

/// Recording R45: the wait for a call a start leaves: a start during the call waits, keeping a Download anyway clicked
/// before (`anyway` is this start's); a start that downloads nothing, as once the call ended this PC lacks the room,
/// ends the wait, so its reason shows instead.
fn waits(before: &Phase, begun: &Begin, anyway: bool) -> Option<Phase> {
    let waiting = resumes(before);
    match begun {
        Begin::Call => Some(Phase::Call(anyway_now(before, anyway))),
        Begin::Default | Begin::Nothing if waiting.is_some() => Some(Phase::Idle),
        _ => None,
    }
}

/// R30: whether the connection's cost holds the download back: metered, or not told, unless the user clicked Download
/// anyway, whose download no cost stops.
fn stops_for_cost(anyway: bool, metered: impl FnOnce() -> Option<bool>) -> bool {
    !anyway && metered().unwrap_or(true)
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
#[cfg(windows)]
fn on_arm() -> bool {
    use windows_sys::Win32::System::SystemInformation::IMAGE_FILE_MACHINE_ARM64;
    use windows_sys::Win32::System::Threading::{GetCurrentProcess, IsWow64Process2};
    let (mut process, mut native) = (0u16, 0u16);
    // SAFETY: the pseudo handle of this process and two valid out pointers.
    let known = unsafe { IsWow64Process2(GetCurrentProcess(), &mut process, &mut native) } != 0;
    known && native == IMAGE_FILE_MACHINE_ARM64
}

/// The memory installed, in bytes; when Windows does not say, as much as can be, so nothing is refused for it.
#[cfg(windows)]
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
#[cfg(windows)]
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
#[cfg(windows)]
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

/// The window hears that what the card shows changed: the download, or the engine its offer follows.
pub(crate) fn emit(app: &AppHandle) {
    let _ = app.emit("summary-local-changed", ());
}

/// At launch once the notes are open, and when setup completes: the download starts unless the file is in place,
/// the user removed it, this PC cannot run it, the connection is metered, or it runs already.
pub(crate) fn start(app: &AppHandle) {
    begin_download(app, false);
}

/// `start`, also on a metered or unknown-cost connection when `anyway`, the user's click.
fn begin_download(app: &AppHandle, anyway: bool) {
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
        let call = crate::call::on();
        let anyway = anyway_now(&driver.phase, anyway);
        let begun = begin(
            installed,
            removed(&data),
            unfit,
            running(&driver),
            anyway,
            call,
            metered,
        );
        if let Some(phase) = waits(&driver.phase, &begun, anyway) {
            driver.phase = phase;
        }
        match begun {
            Begin::Default => {
                drop(driver);
                arrived(app);
            }
            Begin::Nothing | Begin::Call => {}
            Begin::Metered => driver.phase = Phase::Metered,
            Begin::Download => {
                STOP.store(false, Ordering::SeqCst);
                METERED.store(false, Ordering::SeqCst);
                CALLED.store(false, Ordering::SeqCst);
                driver.phase = Phase::Running {
                    done: 0,
                    total: total(),
                };
                let worker = app.clone();
                driver.thread = std::thread::Builder::new()
                    .name("delia-on-this-pc".into())
                    .spawn(move || run(&worker, &models, anyway))
                    .ok();
                if driver.thread.is_none() {
                    driver.phase = Phase::Idle;
                }
            }
        }
    }
    emit(app);
}

/// R30: the file is in place: a Download and use waiting for it, else the one default, makes the engine on this PC
/// the engine, and the notes saved ready meanwhile for it run.
fn arrived(app: &AppHandle) {
    crate::summary::choose_by_default(app);
    crate::summary_auto::release(app);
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
/// `costCheckSeconds`, which stops it when it turned metered, unless it is a Download anyway (`anyway`); a call that
/// starts stops it too, and it starts again, as it was, once the call ends (recording R45).
fn run(app: &AppHandle, models: &Path, anyway: bool) {
    let every = crate::setup::progress_interval();
    let (mut shown, mut watch) = (Instant::now(), CostWatch::new());
    let mut report = |done: u64, total: u64| {
        if !anyway && watch.turned_metered() {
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
    let called = CALLED.load(Ordering::SeqCst);
    let phase = after(&result, called, METERED.load(Ordering::SeqCst), anyway);
    finished(&mut DRIVER.lock().unwrap(), phase);
    if result.is_ok() {
        arrived(app);
    }
    emit(app);
    // Recording R45: a call that ended while this download stopped found it still running.
    if called && !crate::call::on() {
        call_ended(app);
    }
}

/// Whether a download's thread runs, one that `finished` its download aside.
fn running(driver: &Driver) -> bool {
    driver.thread.as_ref().is_some_and(|t| !t.is_finished())
}

/// A download ended in `phase`: its thread lets go of its slot under the same lock a start looks at it, so the end of a
/// call that comes as the thread exits starts it again (recording R45). A newer thread's slot, as after Remove, stays.
fn finished(driver: &mut Driver, phase: Phase) {
    driver.phase = phase;
    if driver
        .thread
        .as_ref()
        .is_some_and(|t| t.thread().id() == std::thread::current().id())
    {
        driver.thread = None;
    }
}

/// What a download that ended leaves: one a call stopped waits for its end, as a Download anyway when it was one
/// (recording R45); one a metered connection stopped waits for a connection that is not; Remove's stop and the file in
/// place leave nothing to do.
fn after(result: &Result<(), NetError>, called: bool, metered: bool, anyway: bool) -> Phase {
    match result {
        Ok(()) => Phase::Idle,
        Err(NetError::Stopped) if called => Phase::Call(anyway),
        Err(NetError::Stopped) if metered => Phase::Metered,
        Err(NetError::Stopped) => Phase::Idle,
        Err(e) => Phase::Failed(crate::setup::download_failed(e)),
    }
}

/// Recording R45: whether a download waits for a call to end, and whether it is a Download anyway.
fn resumes(phase: &Phase) -> Option<bool> {
    match phase {
        Phase::Call(anyway) => Some(*anyway),
        _ => None,
    }
}

/// Recording R45: a call started: the download stops, keeping its bytes, also while it checks a `.part` (models R5),
/// and starts again once the call ends.
pub(crate) fn call_started() {
    let driver = DRIVER.lock().unwrap();
    if running(&driver) {
        CALLED.store(true, Ordering::SeqCst);
        STOP.store(true, Ordering::SeqCst);
    }
}

/// Recording R45: the call ended: a download it held or stopped starts again as it was.
pub(crate) fn call_ended(app: &AppHandle) {
    let resumed = resumes(&DRIVER.lock().unwrap().phase);
    if let Some(anyway) = resumed {
        begin_download(app, anyway);
    }
}

/// Settings › Summaries and the note's summary area: what the download is doing.
#[tauri::command(async)]
pub fn summary_local(app: AppHandle) -> LocalView {
    let Some(data) = data(&app) else {
        return view(false, false, false, &Phase::Idle, None, total());
    };
    let setup_done = app.try_state::<Setup>().is_some_and(|s| s.is_complete());
    let installed = set_installed(&data.join("models"), set());
    let why = unfit_now(&data);
    let unfit = why.is_some();
    let phase = DRIVER.lock().unwrap().phase.clone();
    let mut shown = view(installed, removed(&data), setup_done, &phase, why, total());
    let settings = app.notes_state().settings.lock().unwrap().clone();
    let coming = writes_next(&settings) || settings.summary_use_pending;
    shown.offer = offer(installed, unfit, coming);
    shown
}

/// R30: Remove: the download stops, the program ends, the file and its `.part` are deleted, and the removal is kept,
/// so nothing downloads it again until Download.
#[tauri::command(async)]
pub fn summary_local_remove(app: AppHandle) -> Result<(), String> {
    let data = data(&app).ok_or_else(|| s::error_unexpected("no notes"))?;
    // A Download and use waiting for the file waits no more.
    crate::summary::forget_use(&app)?;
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

/// R30: Download, or Download anyway (`anyway`) on a metered or unknown-cost connection: the removal is forgotten and
/// the download starts as at launch; Download anyway's whatever the connection costs.
#[tauri::command(async)]
pub fn summary_local_download(app: AppHandle, anyway: bool) -> Result<(), String> {
    let data = data(&app).ok_or_else(|| s::error_unexpected("no notes"))?;
    forget_removal(&data).map_err(|e| s::error_unexpected(&e.to_string()))?;
    DRIVER.lock().unwrap().phase = Phase::Idle;
    begin_download(&app, anyway);
    Ok(())
}

/// R30: On this PC chosen in the list, or Download and use: refused with the reason on a PC that cannot run it while its
/// file is not in place; else the removal is forgotten and a start goes as Download's does, which, once the file is in
/// place, also when it landed just now, applies a Download and use waiting for it.
pub(crate) fn fetch(app: &AppHandle) -> Result<(), String> {
    fit(app)?;
    let data = data(app).ok_or_else(|| s::error_unexpected("no notes"))?;
    forget_removal(&data).map_err(|e| s::error_unexpected(&e.to_string()))?;
    start(app);
    Ok(())
}

/// R30: refused with the reason on a PC that cannot run it, while the file is not in place.
pub(crate) fn fit(app: &AppHandle) -> Result<(), String> {
    let data = data(app).ok_or_else(|| s::error_unexpected("no notes"))?;
    let installed = set_installed(&data.join("models"), set());
    refusal(installed, unfit_unless(installed, &data).as_ref())
}

/// Why this PC cannot run it, looked at only while the file is not in place.
fn unfit_unless(installed: bool, data: &Path) -> Option<Unfit> {
    if installed { None } else { unfit_now(data) }
}

/// R30: Use On this PC: with its file in place, it becomes the engine as choosing it in the list does; without, Download
/// and use it: the download starts, and it becomes the engine once the file is in place, unless the user chooses an
/// engine first. Refused with the reason on a PC that cannot run it.
#[tauri::command(async)]
pub fn summary_local_use(app: AppHandle) -> Result<(), String> {
    // The choices so far as the click comes: one saved after it wins over its Download and use.
    let since = crate::summary::choices();
    let data = data(&app).ok_or_else(|| s::error_unexpected("no notes"))?;
    let installed = set_installed(&data.join("models"), set());
    match on_use(installed, unfit_unless(installed, &data).as_ref())? {
        Offer::Use => {
            crate::summary::choose_engine(&app, Some(crate::summary::on_this_pc_id().into()))?;
            // No list made this choice: an open Settings hears it to show the engine.
            app.auto_changed();
        }
        Offer::DownloadAndUse => {
            crate::summary::wait_to_use(&app, since)?;
            fetch(&app)?;
        }
    }
    emit(&app);
    Ok(())
}

/// Linux ships a native server for both supported architectures.
#[cfg(target_os = "linux")]
fn on_arm() -> bool {
    false
}

#[cfg(target_os = "linux")]
fn memory() -> u64 {
    // SAFETY: sysinfo fills this plain out structure.
    let mut info: libc::sysinfo = unsafe { std::mem::zeroed() };
    if unsafe { libc::sysinfo(&mut info) } == 0 {
        info.totalram.saturating_mul(u64::from(info.mem_unit))
    } else {
        u64::MAX
    }
}

#[cfg(target_os = "linux")]
pub(crate) fn metered() -> Option<bool> {
    zbus::block_on(async {
        if crate::system::flatpak() {
            return ashpd::desktop::network_monitor::NetworkMonitor::new()
                .await
                .ok()?
                .is_metered()
                .await
                .ok();
        }
        let connection = zbus::Connection::system().await.ok()?;
        let network = zbus::Proxy::new(
            &connection,
            "org.freedesktop.NetworkManager",
            "/org/freedesktop/NetworkManager",
            "org.freedesktop.NetworkManager",
        )
        .await
        .ok()?;
        match network.get_property::<u32>("Metered").await.ok()? {
            1 | 3 => Some(true),
            2 | 4 => Some(false),
            _ => None,
        }
    })
}

#[cfg(test)]
pub(crate) mod tests {
    use super::*;

    const GB: u64 = 1_000_000_000;

    /// The download waits for a call to end (recording R45).
    pub(crate) fn set_waiting_for_call() {
        DRIVER.lock().unwrap().phase = Phase::Call(false);
    }

    /// The download runs, or not, as far as a request to the program on this PC can tell.
    pub(crate) fn set_downloading(running: bool) {
        DRIVER.lock().unwrap().phase = if running {
            Phase::Running { done: 1, total: 2 }
        } else {
            Phase::Idle
        };
    }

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
        let call = view(false, false, true, &Phase::Call(false), None, total);
        for shown in [ready, running, removed, arm, metered, waiting, failed, call] {
            let words = shown.sentence.to_lowercase();
            for plain in ["model", "disk", "device"] {
                assert!(!words.contains(plain), "{words}");
            }
        }
    }

    // spec: summary R30
    #[test]
    #[cfg(windows)]
    fn a_cost_windows_does_not_know_is_no_unmetered_connection() {
        use super::cost_metered;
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
            begin(installed, removed, unfit, running, false, false, || metered)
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

    // spec: summary R30 recording R45
    #[test]
    fn a_call_holds_the_download_a_click_too_and_settings_says_it_goes_on_once_the_call_ends() {
        let call = |installed, removed, anyway| {
            begin(installed, removed, false, false, anyway, true, || {
                Some(false)
            })
        };
        assert_eq!(call(false, false, false), Begin::Call);
        assert_eq!(
            call(false, false, true),
            Begin::Call,
            "Download anyway waits too"
        );
        assert_eq!(
            begin(false, false, false, false, false, true, || Some(true)),
            Begin::Call,
            "the cost is looked at once the call ends"
        );
        assert_eq!(
            call(true, false, false),
            Begin::Default,
            "the file in place"
        );
        assert_eq!(call(false, true, false), Begin::Nothing, "removed");
        let total = 5 * GB;
        let shown = view(false, false, true, &Phase::Call(true), None, total);
        assert_eq!(shown.sentence, s::summary_local_call(&size(total)));
        assert_eq!(
            (shown.remove, shown.download, shown.anyway, shown.percent),
            (true, false, None, None)
        );
        assert!(!shown.ready && !shown.unfit);
    }

    // spec: summary R30 recording R45
    #[test]
    fn a_start_that_comes_before_the_calls_end_is_told_keeps_download_anyway() {
        let anyway = anyway_now(&Phase::Call(true), false);
        assert!(anyway);
        assert_eq!(
            begin(false, false, false, false, anyway, false, || Some(true)),
            Begin::Download,
            "no connection cost stops it"
        );
        assert!(!anyway_now(&Phase::Call(false), false));
        assert!(!anyway_now(&Phase::Metered, false));
        assert!(anyway_now(&Phase::Idle, true));
    }

    // spec: summary R30 recording R45
    #[test]
    fn a_wait_for_the_call_keeps_download_anyway_and_ends_when_a_start_downloads_nothing() {
        assert_eq!(
            waits(&Phase::Call(true), &Begin::Call, false),
            Some(Phase::Call(true)),
            "a later start during the call keeps Download anyway"
        );
        assert_eq!(
            waits(&Phase::Call(false), &Begin::Call, true),
            Some(Phase::Call(true))
        );
        assert_eq!(
            waits(&Phase::Idle, &Begin::Call, false),
            Some(Phase::Call(false))
        );
        assert_eq!(
            waits(&Phase::Call(true), &Begin::Nothing, true),
            Some(Phase::Idle),
            "no room once the call ended: its reason shows"
        );
        assert_eq!(
            waits(&Phase::Call(false), &Begin::Default, false),
            Some(Phase::Idle)
        );
        assert_eq!(waits(&Phase::Metered, &Begin::Nothing, false), None);
        assert_eq!(
            waits(&Phase::Call(true), &Begin::Download, true),
            None,
            "the download sets its own"
        );
        // Settings says why this PC cannot, also while the download waits for a call.
        let space = Unfit::Space {
            needs: 6 * GB,
            has: GB,
        };
        let shown = view(false, false, true, &Phase::Call(false), Some(space), 5 * GB);
        assert!(shown.unfit && shown.download, "{}", shown.sentence);
    }

    // spec: summary R30 recording R45
    #[test]
    fn a_download_a_call_stopped_waits_for_its_end_and_starts_again_as_it_was() {
        let stopped = Err(NetError::Stopped);
        assert_eq!(
            after(&stopped, true, false, true),
            Phase::Call(true),
            "a Download anyway stays one"
        );
        assert_eq!(
            after(&stopped, true, true, false),
            Phase::Call(false),
            "the cost is looked at again once the call ends"
        );
        assert_eq!(after(&stopped, false, true, false), Phase::Metered);
        assert_eq!(after(&stopped, false, false, false), Phase::Idle, "Remove");
        assert_eq!(after(&Ok(()), true, false, false), Phase::Idle);
        assert_eq!(resumes(&Phase::Call(true)), Some(true));
        assert_eq!(resumes(&Phase::Call(false)), Some(false));
        for phase in [
            Phase::Idle,
            Phase::Metered,
            Phase::Running { done: 1, total: 2 },
            Phase::Failed("no".into()),
        ] {
            assert_eq!(resumes(&phase), None, "{phase:?}");
        }
    }

    // spec: summary R30 recording R45
    #[test]
    fn a_download_that_ended_is_not_running_for_the_calls_end_though_its_thread_still_is() {
        use std::sync::{Arc, mpsc};
        let driver = Arc::new(Mutex::new(Driver {
            phase: Phase::Running { done: 1, total: 2 },
            thread: None,
        }));
        let (go, wait_go) = mpsc::channel::<()>();
        let (ended, wait_ended) = mpsc::channel::<()>();
        let (exit, wait_exit) = mpsc::channel::<()>();
        let worker = Arc::clone(&driver);
        let thread = std::thread::spawn(move || {
            wait_go.recv().unwrap();
            finished(&mut worker.lock().unwrap(), Phase::Call(true));
            ended.send(()).unwrap();
            wait_exit.recv().unwrap();
        });
        driver.lock().unwrap().thread = Some(thread);
        assert!(running(&driver.lock().unwrap()));
        go.send(()).unwrap();
        wait_ended.recv().unwrap();
        {
            let state = driver.lock().unwrap();
            assert!(
                !running(&state),
                "the call's end starts it again at once, as its thread exits"
            );
            assert_eq!(resumes(&state.phase), Some(true));
        }
        exit.send(()).unwrap();
        // A download that ended leaves a newer one's thread, as after Remove took its own.
        let (hold, held) = mpsc::channel::<()>();
        let newer = std::thread::spawn(move || {
            let _ = held.recv();
        });
        let mut state = Driver {
            phase: Phase::Running { done: 1, total: 2 },
            thread: Some(newer),
        };
        finished(&mut state, Phase::Idle);
        assert!(running(&state));
        drop(hold);
    }

    // spec: summary R30 recording R45
    #[test]
    fn a_call_that_starts_stops_the_download_also_while_it_checks_a_part() {
        let _one = crate::local_engine::tests::one();
        let (hold, held) = std::sync::mpsc::channel::<()>();
        STOP.store(false, Ordering::SeqCst);
        CALLED.store(false, Ordering::SeqCst);
        call_started();
        assert!(!STOP.load(Ordering::SeqCst), "no download runs");
        DRIVER.lock().unwrap().thread = Some(std::thread::spawn(move || {
            let _ = held.recv();
        }));
        call_started();
        assert!(STOP.load(Ordering::SeqCst) && CALLED.load(Ordering::SeqCst));
        DRIVER.lock().unwrap().thread = None;
        drop(hold);
        STOP.store(false, Ordering::SeqCst);
        CALLED.store(false, Ordering::SeqCst);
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
            begin(false, removed(&data), false, false, false, false, || Some(
                false
            )),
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

    // spec: summary R30
    #[test]
    fn download_anyway_starts_on_a_metered_or_unknown_cost_connection_and_no_cost_stops_it() {
        let anyway = |metered| begin(false, false, false, false, true, false, || metered);
        assert_eq!(anyway(Some(true)), Begin::Download);
        assert_eq!(anyway(None), Begin::Download, "an unknown cost, or offline");
        // Never past the file in place, a removal, a PC that cannot run it or a download that runs.
        assert_eq!(
            begin(true, false, false, false, true, false, || Some(true)),
            Begin::Default
        );
        assert_eq!(
            begin(false, true, false, false, true, false, || Some(true)),
            Begin::Nothing
        );
        assert_eq!(
            begin(false, false, true, false, true, false, || Some(true)),
            Begin::Nothing
        );
        assert_eq!(
            begin(false, false, false, true, true, false, || Some(true)),
            Begin::Nothing
        );
        // The look at the cost while it runs: the automatic one stops on a metered or unknown cost, Download anyway never.
        assert!(stops_for_cost(false, || Some(true)));
        assert!(stops_for_cost(false, || None));
        assert!(!stops_for_cost(false, || Some(false)));
        assert!(!stops_for_cost(true, || Some(true)));
        assert!(!stops_for_cost(true, || None));
        // Settings offers it, with the download's size rounded up, only while the cost holds the download back.
        let total = 5_154_941_280;
        let metered = view(false, false, true, &Phase::Metered, None, total);
        assert_eq!(metered.anyway, Some(s::unit_gigabytes("5", "2")));
        assert_eq!(
            metered.sentence,
            s::summary_local_metered(&s::unit_gigabytes("5", "2"))
        );
        for other in [
            view(false, false, true, &Phase::Idle, None, total),
            view(false, true, true, &Phase::Idle, None, total),
            view(true, false, true, &Phase::Idle, None, total),
            view(false, false, true, &Phase::Failed("no".into()), None, total),
        ] {
            assert_eq!(other.anyway, None, "{}", other.sentence);
        }
    }

    // spec: summary R30
    #[test]
    fn the_card_offers_use_on_this_pc_or_download_and_use_while_another_engine_or_none_writes() {
        assert_eq!(offer(true, false, false), Some(Offer::Use));
        assert_eq!(offer(false, false, false), Some(Offer::DownloadAndUse));
        assert_eq!(offer(false, true, false), None, "this PC cannot run it");
        assert_eq!(
            offer(true, true, false),
            Some(Offer::Use),
            "in place all the same"
        );
        assert_eq!(offer(true, false, true), None, "chosen, or about to be");
        assert_eq!(offer(false, false, true), None);
        let words = [
            s::summary_local_use(),
            s::summary_local_download_and_use(),
            s::summary_local_anyway("5.2"),
            s::summary_error_local_downloading(),
        ];
        for words in words {
            for plain in ["model", "disk", "device"] {
                assert!(!words.to_lowercase().contains(plain), "{words}");
            }
        }
    }

    // spec: summary R30
    #[test]
    fn on_this_pc_writes_next_when_chosen_or_when_none_is_and_a_default_or_a_use_waits() {
        let mut settings = delia_store::settings::Settings::default();
        assert!(!writes_next(&settings), "no engine, nothing pending");
        settings.summary_default_pending = true;
        assert!(writes_next(&settings), "the one default");
        settings.summary_default_pending = false;
        settings.summary_use_pending = true;
        assert!(writes_next(&settings), "a Download and use");
        settings.summary_engine = Some("anthropic".into());
        assert!(
            !writes_next(&settings),
            "another engine writes until the file is in place"
        );
        settings.summary_engine = Some(crate::summary::on_this_pc_id().into());
        assert!(writes_next(&settings));
    }

    // spec: summary R30
    #[test]
    fn a_pc_that_cannot_run_it_says_why_in_the_card_and_the_note_and_offers_no_download_and_use() {
        let total = 5 * GB;
        let has = CONFIG.min_memory_bytes - 1;
        for why in [
            Unfit::Arm,
            Unfit::Memory { has },
            Unfit::Space {
                needs: 6 * GB,
                has: GB,
            },
        ] {
            let words = unfit_words(&why);
            let shown = view(false, false, true, &Phase::Idle, Some(why), total);
            assert!(shown.unfit);
            assert_eq!(shown.sentence, words);
        }
        for shown in [
            view(false, false, true, &Phase::Idle, None, total),
            view(true, false, true, &Phase::Idle, Some(Unfit::Arm), total),
            view(false, true, true, &Phase::Idle, Some(Unfit::Arm), total),
            view(
                false,
                false,
                true,
                &Phase::Running { done: GB, total },
                Some(Unfit::Arm),
                total,
            ),
        ] {
            assert!(!shown.unfit, "{}", shown.sentence);
        }
    }

    // spec: summary R28 R30 recording R45
    #[test]
    fn a_click_while_the_file_downloads_says_it_writes_once_the_download_ends_and_pauses_nothing() {
        assert_eq!(
            crate::local_engine::Failure::Downloading.words(),
            s::summary_error_local_downloading()
        );
        assert_eq!(
            crate::local_engine::Failure::Downloading.code(),
            "localDownloading"
        );
        let _one = crate::local_engine::tests::one();
        DRIVER.lock().unwrap().phase = Phase::Running { done: 1, total: 2 };
        assert!(downloading());
        DRIVER.lock().unwrap().phase = Phase::Metered;
        assert!(!downloading());
        // Recording R45: one a call holds back writes once it ends too.
        DRIVER.lock().unwrap().phase = Phase::Call(false);
        assert!(downloading());
        DRIVER.lock().unwrap().phase = Phase::Idle;
    }

    // spec: summary R30
    #[test]
    fn choosing_or_using_on_this_pc_is_refused_with_why_while_it_cannot_run_and_has_no_file() {
        let space = Unfit::Space {
            needs: 6 * GB,
            has: GB,
        };
        // The engine list's choice.
        assert_eq!(
            refusal(false, Some(&Unfit::Arm)),
            Err(unfit_words(&Unfit::Arm))
        );
        assert_eq!(refusal(false, Some(&space)), Err(unfit_words(&space)));
        assert_eq!(refusal(false, None), Ok(()));
        assert_eq!(
            refusal(true, Some(&Unfit::Arm)),
            Ok(()),
            "in place all the same"
        );
        // Use On this PC: chosen at once with its file in place, else Download and use it, refused as the choice is.
        assert_eq!(on_use(true, Some(&Unfit::Arm)), Ok(Offer::Use));
        assert_eq!(on_use(true, None), Ok(Offer::Use));
        assert_eq!(on_use(false, None), Ok(Offer::DownloadAndUse));
        assert_eq!(on_use(false, Some(&space)), Err(unfit_words(&space)));
    }

    // spec: summary R30
    #[test]
    fn the_view_says_whether_the_file_is_in_place() {
        let total = 5 * GB;
        assert!(view(true, false, true, &Phase::Idle, None, total).ready);
        for shown in [
            view(false, false, true, &Phase::Idle, None, total),
            view(false, true, true, &Phase::Idle, None, total),
            view(false, false, true, &Phase::Metered, None, total),
            view(
                false,
                false,
                true,
                &Phase::Running { done: GB, total },
                None,
                total,
            ),
            view(false, false, true, &Phase::Failed("no".into()), None, total),
            view(false, false, true, &Phase::Idle, Some(Unfit::Arm), total),
        ] {
            assert!(!shown.ready, "{}", shown.sentence);
        }
    }
}
