// Spec: docs/specs/summary.md
//! The program behind the engine on this PC (R28): llama.cpp's server, from the installer's `llama` folder, with the
//! file it writes with from the data folder. The first lease starts it with the closed argument list of
//! `shared/config/llama-server.json`, an environment of `SystemRoot`, `TEMP` and a key of its own start only, from its
//! own folder, at below-normal priority, its output to nothing, in a job object that ends it with Delia, which it joins
//! before it runs; the last lease ends it. Requests go one at a time through one slot, as the program has one, and
//! only while the listener on its port is the child's and, at its start, `/health` answered 200. A failed request
//! ends its own start, a Cancel ends the program only while its run's request holds the slot, and a recording that
//! starts ends it, as does a call only detection sees while no run or request the user clicked holds it (recording
//! R45). A start that fails on the graphics chip starts again on the processor, for the rest of the launch.

use crate::strings::s;
use delia_core::log::log;
use delia_core::summary::{script_grammar, script_range};
use delia_net::summary::RequestStop;
use serde::Deserialize;
use std::cell::RefCell;
use std::collections::BTreeMap;
#[cfg(windows)]
use std::ffi::c_void;
use std::io::{self, Read, Write};
use std::net::{Ipv4Addr, SocketAddr, TcpListener, TcpStream};
#[cfg(windows)]
use std::os::windows::io::{AsRawHandle, FromRawHandle, OwnedHandle};
#[cfg(windows)]
use std::os::windows::process::CommandExt;
use std::path::{Path, PathBuf};
use std::process::{Child, Command, Stdio};
use std::sync::{Arc, Condvar, LazyLock, Mutex, MutexGuard, OnceLock, PoisonError};
use std::time::{Duration, Instant};
#[cfg(windows)]
use windows_sys::Win32::Foundation::INVALID_HANDLE_VALUE;
#[cfg(windows)]
use windows_sys::Win32::NetworkManagement::IpHelper::{
    GetExtendedTcpTable, TCP_TABLE_OWNER_PID_LISTENER,
};
#[cfg(windows)]
use windows_sys::Win32::Networking::WinSock::{AF_INET, AF_INET6};
#[cfg(windows)]
use windows_sys::Win32::System::Diagnostics::ToolHelp::{
    CreateToolhelp32Snapshot, TH32CS_SNAPTHREAD, THREADENTRY32, Thread32First, Thread32Next,
};
#[cfg(windows)]
use windows_sys::Win32::System::JobObjects::{
    AssignProcessToJobObject, CreateJobObjectW, JOB_OBJECT_LIMIT_KILL_ON_JOB_CLOSE,
    JOBOBJECT_EXTENDED_LIMIT_INFORMATION, JobObjectExtendedLimitInformation,
    SetInformationJobObject,
};
#[cfg(windows)]
use windows_sys::Win32::System::Threading::{
    BELOW_NORMAL_PRIORITY_CLASS, CREATE_NO_WINDOW, CREATE_SUSPENDED, OpenThread, ResumeThread,
    THREAD_SUSPEND_RESUME,
};

#[derive(Deserialize)]
struct ConfigFile {
    run: RunConfig,
}

/// `run` of `shared/config/llama-server.json`.
#[derive(Deserialize)]
#[serde(deny_unknown_fields, rename_all = "camelCase")]
struct RunConfig {
    folder: String,
    #[cfg_attr(target_os = "linux", allow(dead_code))] // Windows bundle name; Linux has its own.
    program: String,
    /// The file it writes with, under the data folder's `models`, a row of `shared/config/models.json`.
    model: String,
    arguments: Vec<String>,
    /// `{gpuLayers}` of `arguments`; a start on the processor takes 0 and adds `processorArguments`.
    gpu_layers: u32,
    processor_arguments: Vec<String>,
    start_seconds: u64,
    poll_ms: u64,
    /// The letter ranges of each script it writes only when a request has a letter of it (summary R28).
    scripts: BTreeMap<String, Vec<String>>,
}

static CONFIG: LazyLock<RunConfig> = LazyLock::new(|| {
    serde_json::from_str::<ConfigFile>(include_str!("../../../../shared/config/llama-server.json"))
        .expect("shared/config/llama-server.json is valid; a test parses it")
        .run
});

// `run.scripts`, each range read once.
static SCRIPTS: LazyLock<Vec<Vec<(char, char)>>> = LazyLock::new(|| {
    CONFIG
        .scripts
        .values()
        .map(|ranges| {
            ranges
                .iter()
                .map(|range| {
                    script_range(range).expect("run.scripts holds ranges; a test reads them")
                })
                .collect()
        })
        .collect()
});

/// Summary R28: the grammar a request to the program carries, so its answer has no letter of a script the request has
/// none of.
pub(crate) fn grammar(system: &str, user: &str) -> Option<String> {
    script_grammar(&format!("{system}\n{user}"), &SCRIPTS)
}

/// What starts the program: its file, the file it writes with, its arguments with `{port}`, `{model}`, `{threads}`
/// and `{gpuLayers}`, those a start on the processor adds, and how long a start may take and how often it is looked
/// at meanwhile.
pub(crate) struct Program {
    pub(crate) exe: PathBuf,
    pub(crate) model: PathBuf,
    pub(crate) arguments: Vec<String>,
    pub(crate) processor_arguments: Vec<String>,
    pub(crate) gpu_layers: u32,
    pub(crate) start: Duration,
    pub(crate) poll: Duration,
}

static SHIPPED: OnceLock<Program> = OnceLock::new();

/// The installer's program, in the `llama` folder beside `delia.exe`, and the file it writes with in `data_dir`.
pub(crate) fn init(data_dir: &Path, resource: &Path) {
    let dir = std::env::current_exe()
        .ok()
        .and_then(|exe| exe.parent().map(Path::to_path_buf))
        .unwrap_or_default();
    let _ = SHIPPED.set(Program {
        exe: server_path(&dir, resource),
        model: model_path(data_dir),
        arguments: CONFIG.arguments.clone(),
        processor_arguments: CONFIG.processor_arguments.clone(),
        gpu_layers: CONFIG.gpu_layers,
        start: Duration::from_secs(CONFIG.start_seconds),
        poll: Duration::from_millis(CONFIG.poll_ms),
    });
}

/// The set of `shared/config/models.json` the program's file is in: the folder `run.model` names.
pub(crate) fn model_set() -> &'static str {
    CONFIG.model.split('/').next().unwrap_or_default()
}

/// Where the program's file to write with is kept in `data_dir`.
pub(crate) fn model_path(data_dir: &Path) -> PathBuf {
    data_dir.join("models").join(&CONFIG.model)
}

/// Why the program does not answer: a missing program (`localProgram`), a start Windows refused (`localBlocked`), one
/// that ended, never answered or whose port another program listens on (`localStart`), all of which every later run
/// would meet too (R26); a missing file to write with (`localFile`), or one still downloading (`localDownloading`,
/// R30); or a stop while it started (`localStopped`).
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub(crate) enum Failure {
    Program,
    File,
    Downloading,
    Blocked,
    Start,
    Stopped,
}

impl Failure {
    pub(crate) fn code(self) -> &'static str {
        match self {
            Failure::Program => "localProgram",
            Failure::File => "localFile",
            Failure::Downloading => "localDownloading",
            Failure::Blocked => "localBlocked",
            Failure::Start => "localStart",
            Failure::Stopped => "localStopped",
        }
    }

    pub(crate) fn words(self) -> String {
        match self {
            Failure::Program => s::summary_error_local_program(),
            Failure::File => s::summary_error_local_file(),
            Failure::Downloading => s::summary_error_local_downloading(),
            Failure::Blocked => s::summary_error_local_blocked(),
            Failure::Start => s::summary_error_local_start(),
            Failure::Stopped => s::summary_error_local_stopped(),
        }
    }
}

/// The program running: the child, the job that ends it with Delia, its port and key, which start it is, and whether
/// it answered `/health` on that port from its own listener.
struct Running {
    child: Child,
    #[cfg(windows)]
    _job: OwnedHandle,
    #[cfg(target_os = "linux")]
    _job: crate::child::Guard,
    port: u16,
    key: String,
    start: u64,
    ready: bool,
}

impl Drop for Running {
    fn drop(&mut self) {
        let _ = self.child.kill();
        let _ = self.child.wait();
    }
}

struct Owner {
    leases: usize,
    /// The leases of runs and requests the user clicked: every one but an automatic run's.
    clicked: usize,
    running: Option<Running>,
    starts: u64,
    /// A start on the graphics chip failed in this launch: every later one is on the processor.
    processor_only: bool,
    /// The one request in the program. A check has no ticket, but still occupies the slot.
    holder: Option<Holder>,
}

static OWNER: Mutex<Owner> = Mutex::new(Owner {
    leases: 0,
    clicked: 0,
    running: None,
    starts: 0,
    processor_only: false,
    holder: None,
});

fn owner() -> MutexGuard<'static, Owner> {
    OWNER.lock().unwrap_or_else(PoisonError::into_inner)
}

/// A hold on the program: while one is held it may run; the last one's end ends it. Whether it is of a run or a
/// request the user clicked, any but one an automatic run takes.
pub(crate) struct Lease {
    clicked: bool,
}

pub(crate) fn lease() -> Lease {
    let clicked = !RUN.with(|run| run.borrow().as_ref().is_some_and(|mark| mark.auto));
    let mut owner = owner();
    owner.leases += 1;
    owner.clicked += usize::from(clicked);
    Lease { clicked }
}

impl Drop for Lease {
    fn drop(&mut self) {
        let ended = {
            let mut owner = owner();
            owner.leases -= 1;
            owner.clicked -= usize::from(self.clicked);
            if owner.leases == 0 {
                owner.running.take()
            } else {
                None
            }
        };
        drop(ended);
    }
}

/// A recording that starts (recording R45): the program ends now, whoever's request it serves; the next request starts
/// it again.
pub(crate) fn kill() {
    let ended = owner().running.take();
    drop(ended);
}

/// A call only detection sees (recording R45): the program ends now, unless a run or a request the user clicked holds
/// it, which goes on.
pub(crate) fn kill_unless_clicked() {
    let ended = {
        let mut owner = owner();
        if owner.clicked == 0 {
            owner.running.take()
        } else {
            None
        }
    };
    drop(ended);
}

/// Ends the program when it is still the start `start`, as after a request of that start failed.
pub(crate) fn end(start: u64) {
    let ended = {
        let mut owner = owner();
        match &owner.running {
            Some(r) if r.start == start => owner.running.take(),
            _ => None,
        }
    };
    drop(ended);
}

/// Remove: the program ends and `act` runs while no start can begin, as a start takes the same lock.
pub(crate) fn ended_while<T>(act: impl FnOnce() -> T) -> T {
    let mut owner = owner();
    drop(owner.running.take());
    act()
}

/// The program as the installer and the data folder have it.
pub(crate) fn shipped() -> Result<&'static Program, Failure> {
    SHIPPED.get().ok_or(Failure::Program)
}

/// R30: whether the file the program writes with is in place.
pub(crate) fn file_in_place() -> bool {
    SHIPPED.get().is_some_and(|p| p.model.is_file())
}

/// The summary, title or question a worker serves. All parts share one Cancel, including their HTTP requests.
#[derive(Clone)]
pub(crate) struct RunMark {
    pub(crate) ticket: u64,
    pub(crate) cancel: Arc<RequestStop>,
    pub(crate) auto: bool,
}

impl RunMark {
    /// R28: all workers use one sequence, so a Cancel only ends its own request.
    pub(crate) fn new(auto: bool) -> Self {
        use std::sync::atomic::{AtomicU64, Ordering};
        static NEXT: AtomicU64 = AtomicU64::new(1);
        Self {
            ticket: NEXT.fetch_add(1, Ordering::SeqCst),
            cancel: Arc::default(),
            auto,
        }
    }
}

thread_local! {
    static RUN: RefCell<Option<RunMark>> = const { RefCell::new(None) };
}

/// The requests of this worker's run, when it has one. Engine checks run on their own.
pub(crate) fn requests() -> Option<Arc<RequestStop>> {
    RUN.with(|run| run.borrow().as_ref().map(|m| Arc::clone(&m.cancel)))
}

/// Mark just this work, also on pooled threads used again after a question or brief.
pub(crate) fn as_run<T>(mark: RunMark, act: impl FnOnce() -> T) -> T {
    struct Restore(Option<RunMark>);
    impl Drop for Restore {
        fn drop(&mut self) {
            RUN.set(self.0.take());
        }
    }
    let _restore = Restore(RUN.replace(Some(mark)));
    act()
}

/// R28: one request at a time, as the program has one slot (`-np 1`); a request waits here, before its time limit
/// starts, so one queued behind another never times out inside the program.
static AVAILABLE: Condvar = Condvar::new();

#[derive(Debug, PartialEq, Eq)]
enum Holder {
    Check,
    Run(u64),
}

/// Held until the request ends. A cancelled waiter must release its transcript and worker even if
/// the request in front takes the whole timeout. Nothing polls the slot.
pub(crate) struct Slot(());

impl Slot {
    pub(crate) fn take() -> Result<Slot, Failure> {
        let mark = RUN.with(|run| run.borrow().clone());
        let stopped = || mark.as_ref().is_some_and(|m| m.cancel.stopped());
        let mut owner = AVAILABLE
            .wait_while(owner(), |owner| owner.holder.is_some() && !stopped())
            .unwrap_or_else(PoisonError::into_inner);
        if stopped() {
            return Err(Failure::Stopped);
        }
        owner.holder = Some(mark.map_or(Holder::Check, |m| Holder::Run(m.ticket)));
        Ok(Slot(()))
    }
}

impl Drop for Slot {
    fn drop(&mut self) {
        owner().holder = None;
        AVAILABLE.notify_all();
    }
}

/// A settings change or a new call can stop a summary without ending the program. Synchronize with
/// the waiter's test under the same lock, so even a stop just before it sleeps is observed.
pub(crate) fn wake_cancelled() {
    let _owner = owner();
    AVAILABLE.notify_all();
}

/// R28: a Cancel of the run `ticket` ends the program only while that run's request holds the slot; a run waiting
/// for it wakes at once and sends nothing.
pub(crate) fn end_for(ticket: u64) {
    // The check and the end under one lock, which the slot's release and taking share, so the program another
    // request holds the slot for is never ended.
    let ended = {
        let mut owner = owner();
        AVAILABLE.notify_all();
        if owner.holder == Some(Holder::Run(ticket)) {
            owner.running.take()
        } else {
            None
        }
    };
    drop(ended);
}

/// The program as one request finds it: which start it is, its port and its key.
#[derive(Debug, PartialEq, Eq)]
pub(crate) struct Ready {
    pub(crate) start: u64,
    pub(crate) port: u16,
    pub(crate) key: String,
}

impl Lease {
    /// The program for one request: started if it is not running, its listener the child's, once it answered
    /// `/health` with 200. A start that fails on the graphics chip is made again on the processor, once.
    pub(crate) fn ready(&self, program: &Program) -> Result<Ready, Failure> {
        match self.ready_once(program) {
            // A stop while checking the listener is not a failure of the graphics chip.
            Err(Failure::Start) if requests().is_some_and(|run| run.stopped()) => {
                Err(Failure::Stopped)
            }
            Err(Failure::Start) if !owner().processor_only => {
                owner().processor_only = true;
                log(
                    "the program on this PC starts on the processor from now on",
                    &[],
                );
                self.ready_once(program)
            }
            other => other,
        }
    }

    fn ready_once(&self, program: &Program) -> Result<Ready, Failure> {
        let (start, port, key) = {
            let mut owner = owner();
            let alive = owner
                .running
                .as_mut()
                .is_some_and(|r| matches!(r.child.try_wait(), Ok(None)));
            if !alive {
                drop(owner.running.take());
                // A Cancel or a call since the slot was taken: no child starts for the stopped run.
                if RUN.with(|run| run.borrow().as_ref().is_some_and(|m| m.cancel.stopped())) {
                    return Err(Failure::Stopped);
                }
                owner.starts += 1;
                let (start, processor) = (owner.starts, owner.processor_only);
                owner.running = Some(spawn(program, start, processor)?);
            }
            let running = owner.running.as_ref().expect("started above");
            (running.start, running.port, running.key.clone())
        };
        let deadline = Instant::now() + program.start;
        loop {
            let (child, ready) = {
                let mut owner = owner();
                match owner.running.as_mut() {
                    Some(r) if r.start == start => match r.child.try_wait() {
                        Ok(None) => (r.child.id(), r.ready),
                        ended => {
                            if let Ok(Some(status)) = ended {
                                let code = status.code().map_or(0, |c| c as u32);
                                log(
                                    "the program on this PC ended as it started",
                                    &[("code", &code)],
                                );
                            }
                            drop(owner.running.take());
                            return Err(Failure::Start);
                        }
                    },
                    _ => return Err(Failure::Stopped),
                }
            };
            match listener(port, child) {
                Some(false) => {
                    end(start);
                    return Err(Failure::Start);
                }
                Some(true) if ready || health(port) => {
                    let mut owner = owner();
                    return match owner.running.as_mut() {
                        Some(r) if r.start == start => {
                            r.ready = true;
                            Ok(Ready { start, port, key })
                        }
                        _ => Err(Failure::Stopped),
                    };
                }
                None if ready => {
                    end(start);
                    return Err(Failure::Start);
                }
                _ => {}
            }
            if Instant::now() >= deadline {
                end(start);
                return Err(Failure::Start);
            }
            std::thread::sleep(program.poll);
        }
    }
}

/// The arguments of a start: the closed list with the port, the file, the thread count and the graphics layers filled
/// in, and on the processor no layers and `processorArguments` after them.
fn arguments(program: &Program, port: u16, threads: usize, processor: bool) -> Vec<String> {
    let layers = if processor { 0 } else { program.gpu_layers };
    let mut arguments: Vec<String> = program
        .arguments
        .iter()
        .map(|a| match a.as_str() {
            "{port}" => port.to_string(),
            "{model}" => program.model.display().to_string(),
            "{threads}" => threads.to_string(),
            "{gpuLayers}" => layers.to_string(),
            other => other.to_string(),
        })
        .collect();
    if processor {
        arguments.extend(program.processor_arguments.iter().cloned());
    }
    arguments
}

/// The program's command: its arguments, run from its own folder with an environment of `SystemRoot`, `TEMP` and the
/// key only, its output to nothing, suspended until it is in its job.
fn command(program: &Program, arguments: &[String], key: &str) -> Command {
    let mut command = Command::new(&program.exe);
    command
        .args(arguments)
        .current_dir(program.exe.parent().unwrap_or(Path::new(".")))
        .env_clear()
        .env("LLAMA_API_KEY", key)
        .stdin(Stdio::null())
        .stdout(Stdio::null())
        .stderr(Stdio::null());
    #[cfg(windows)]
    command.creation_flags(BELOW_NORMAL_PRIORITY_CLASS | CREATE_NO_WINDOW | CREATE_SUSPENDED);
    #[cfg(windows)]
    let allowed_names = ["SystemRoot", "TEMP"].as_slice();
    #[cfg(target_os = "linux")]
    let allowed_names = [
        "HOME",
        "TMPDIR",
        "XDG_RUNTIME_DIR",
        "XDG_CACHE_HOME",
        "VK_ICD_FILENAMES",
        "VK_DRIVER_FILES",
    ]
    .as_slice();
    #[cfg(target_os = "linux")]
    if let Some(libraries) = program
        .exe
        .parent()
        .and_then(Path::parent)
        .and_then(Path::parent)
    {
        // AppImage and Flatpak keep their verified shared libraries above delia/llama.
        // Never inherit arbitrary library search paths from the launching environment.
        if libraries.join("libssl.so.3").is_file() {
            command.env("LD_LIBRARY_PATH", libraries);
        }
    }
    for name in allowed_names {
        if let Some(value) = std::env::var_os(name) {
            command.env(name, value);
        }
    }
    command
}

/// Starts the program on a free loopback port with a new key: suspended, put in a job that ends it when Delia ends,
/// then let run, so it never runs outside the job.
fn spawn(program: &Program, start: u64, processor: bool) -> Result<Running, Failure> {
    if !program.exe.is_file() {
        return Err(Failure::Program);
    }
    if !program.model.is_file() {
        // R30: a click while it downloads hears that it writes once the download ends.
        return Err(if crate::local_download::downloading() {
            Failure::Downloading
        } else {
            Failure::File
        });
    }
    let port = free_port().map_err(|_| Failure::Start)?;
    let key: String = crate::calendar::random::<32>()
        .map_err(|_| Failure::Start)?
        .iter()
        .map(|b| format!("{b:02x}"))
        .collect();
    let threads = std::thread::available_parallelism().map_or(1, |n| n.get());
    let arguments = arguments(program, port, threads, processor);
    #[cfg(windows)]
    let (child, job) = {
        let mut child = command(program, &arguments, &key)
            .spawn()
            .map_err(|_| Failure::Blocked)?;
        match job(&child).and_then(|job| resume(child.id()).map(|()| job)) {
            Ok(job) => (child, job),
            Err(_) => {
                let _ = child.kill();
                let _ = child.wait();
                return Err(Failure::Start);
            }
        }
    };
    #[cfg(target_os = "linux")]
    let (child, job) =
        crate::child::spawn(command(program, &arguments, &key)).map_err(|_| Failure::Blocked)?;
    Ok(Running {
        child,
        _job: job,
        port,
        key,
        start,
        ready: false,
    })
}

/// A port no one listens on now: the system gives one to a socket bound to port 0, which is closed again.
fn free_port() -> io::Result<u16> {
    Ok(TcpListener::bind((Ipv4Addr::LOCALHOST, 0))?
        .local_addr()?
        .port())
}

/// A job object that ends `child`, and every process it started, when its last handle closes, as when Delia ends. Settings
/// › AI apps runs an app's command in one too (mcp R1).
#[cfg(windows)]
pub(crate) fn job(child: &Child) -> io::Result<OwnedHandle> {
    // SAFETY: a new job with no name and default security; its handle is owned from here on.
    let raw = unsafe { CreateJobObjectW(std::ptr::null(), std::ptr::null()) };
    if raw.is_null() {
        return Err(io::Error::last_os_error());
    }
    // SAFETY: `raw` is a valid handle that nothing else owns.
    let job = unsafe { OwnedHandle::from_raw_handle(raw) };
    let mut limits = JOBOBJECT_EXTENDED_LIMIT_INFORMATION::default();
    limits.BasicLimitInformation.LimitFlags = JOB_OBJECT_LIMIT_KILL_ON_JOB_CLOSE;
    let size = u32::try_from(size_of::<JOBOBJECT_EXTENDED_LIMIT_INFORMATION>())
        .map_err(|_| io::ErrorKind::InvalidInput)?;
    // SAFETY: the limits outlive the call, which reads `size` bytes of them.
    let set = unsafe {
        SetInformationJobObject(
            job.as_raw_handle(),
            JobObjectExtendedLimitInformation,
            (&raw const limits).cast::<c_void>(),
            size,
        )
    };
    // SAFETY: both handles are valid for the call.
    if set == 0
        || unsafe { AssignProcessToJobObject(job.as_raw_handle(), child.as_raw_handle()) } == 0
    {
        return Err(io::Error::last_os_error());
    }
    Ok(job)
}

/// Lets the suspended process `pid` run: each of its threads, found in a snapshot of the system's threads, resumes.
#[cfg(windows)]
pub(crate) fn resume(pid: u32) -> io::Result<()> {
    // SAFETY: a snapshot of every thread; its handle is owned from here on.
    let raw = unsafe { CreateToolhelp32Snapshot(TH32CS_SNAPTHREAD, 0) };
    if raw == INVALID_HANDLE_VALUE {
        return Err(io::Error::last_os_error());
    }
    // SAFETY: `raw` is a valid handle that nothing else owns.
    let snapshot = unsafe { OwnedHandle::from_raw_handle(raw) };
    let mut entry = THREADENTRY32 {
        dwSize: u32::try_from(size_of::<THREADENTRY32>())
            .map_err(|_| io::ErrorKind::InvalidInput)?,
        ..Default::default()
    };
    let mut resumed = 0;
    // SAFETY: the snapshot is valid and `entry` says its own size.
    let mut more = unsafe { Thread32First(snapshot.as_raw_handle(), &mut entry) } != 0;
    while more {
        if entry.th32OwnerProcessID == pid {
            // SAFETY: a thread of the child, opened to resume it; its handle is owned from here on.
            let thread = unsafe { OpenThread(THREAD_SUSPEND_RESUME, 0, entry.th32ThreadID) };
            if !thread.is_null() {
                // SAFETY: `thread` is a valid handle that nothing else owns.
                let thread = unsafe { OwnedHandle::from_raw_handle(thread) };
                // SAFETY: the handle has THREAD_SUSPEND_RESUME.
                if unsafe { ResumeThread(thread.as_raw_handle()) } != u32::MAX {
                    resumed += 1;
                }
            }
        }
        // SAFETY: as for `Thread32First`.
        more = unsafe { Thread32Next(snapshot.as_raw_handle(), &mut entry) } != 0;
    }
    if resumed == 0 {
        Err(io::Error::other("the program had no thread to resume"))
    } else {
        Ok(())
    }
}

/// Whether the TCP listeners on `port` that 127.0.0.1 reaches are `child`'s alone (`Some(true)`), include another
/// program's (`Some(false)`), or there is none (`None`), from Windows' tables of IPv4 and IPv6 listeners.
#[cfg(windows)]
fn listener(port: u16, child: u32) -> Option<bool> {
    let owners = listeners(port).ok()?;
    if owners.is_empty() {
        None
    } else {
        Some(owners.iter().all(|&pid| pid == child))
    }
}

/// The processes listening on `port` of 127.0.0.1 or of every IPv4 address, and of every IPv6 address or
/// `::ffff:127.0.0.1`, which take 127.0.0.1's connections too (`GetExtendedTcpTable`).
#[cfg(windows)]
fn listeners(port: u16) -> io::Result<Vec<u32>> {
    let loopback = u32::from_ne_bytes([127, 0, 0, 1]);
    let mapped = u32::from_ne_bytes([0, 0, 0xff, 0xff]);
    // MIB_TCPROW_OWNER_PID: state, local address and port, remote address and port, and pid.
    let v4 = table(AF_INET, 6, |row| {
        ([loopback, 0].contains(&row[1])).then(|| (row[2], row[5]))
    })?;
    // MIB_TCP6ROW_OWNER_PID: local address (4 words), scope, port, remote address (4), scope, port, state, pid.
    let v6 = table(AF_INET6, 14, |row| {
        let any = row[..4] == [0, 0, 0, 0];
        let mapped_loopback = row[..4] == [0, 0, mapped, loopback];
        (any || mapped_loopback).then(|| (row[5], row[13]))
    })?;
    Ok(v4
        .into_iter()
        .chain(v6)
        .filter(|&(p, _)| u16::from_be(p as u16) == port)
        .map(|(_, pid)| pid)
        .collect())
}

/// The listeners of one address family, as `(port word, pid)` of the rows `pick` takes; each row is `words` long.
#[cfg(windows)]
fn table(
    family: u16,
    words: usize,
    pick: impl Fn(&[u32]) -> Option<(u32, u32)>,
) -> io::Result<Vec<(u32, u32)>> {
    let mut size = 0u32;
    let mut buffer: Vec<u32> = Vec::new();
    for _ in 0..4 {
        // SAFETY: `buffer` holds `size` bytes, and the call writes at most that many.
        let status = unsafe {
            GetExtendedTcpTable(
                buffer.as_mut_ptr().cast::<c_void>(),
                &mut size,
                0,
                u32::from(family),
                TCP_TABLE_OWNER_PID_LISTENER,
                0,
            )
        };
        match status {
            0 => break,
            // ERROR_INSUFFICIENT_BUFFER: the table grew; `size` says how much it needs now.
            122 => buffer = vec![0; (size as usize).div_ceil(4)],
            other => return Err(io::Error::from_raw_os_error(other as i32)),
        }
    }
    let count = *buffer.first().ok_or(io::ErrorKind::InvalidData)? as usize;
    let rows = buffer
        .get(1..1 + words * count)
        .ok_or(io::ErrorKind::InvalidData)?;
    Ok(rows.chunks(words).filter_map(&pick).collect())
}

/// Whether `GET /health` on the port answers 200; it carries no key and no content.
fn health(port: u16) -> bool {
    let address = SocketAddr::from((Ipv4Addr::LOCALHOST, port));
    let Ok(mut stream) = TcpStream::connect_timeout(&address, Duration::from_secs(1)) else {
        return false;
    };
    let _ = stream.set_read_timeout(Some(Duration::from_secs(2)));
    let _ = stream.set_write_timeout(Some(Duration::from_secs(2)));
    let asked = write!(
        stream,
        "GET /health HTTP/1.1\r\nHost: 127.0.0.1:{port}\r\nConnection: close\r\n\r\n"
    );
    let mut head = [0u8; 12];
    asked.is_ok()
        && stream.read_exact(&mut head).is_ok()
        && head.starts_with(b"HTTP/1.")
        && &head[9..12] == b"200"
}

#[cfg(target_os = "linux")]
fn listener(port: u16, child: u32) -> Option<bool> {
    crate::child::listener(port, child)
}

fn server_path(executable_dir: &Path, resource: &Path) -> PathBuf {
    #[cfg(windows)]
    {
        let _ = resource;
        executable_dir.join(&CONFIG.folder).join(&CONFIG.program)
    }
    #[cfg(target_os = "linux")]
    {
        let _ = executable_dir;
        let config: serde_json::Value =
            serde_json::from_str(include_str!("../../../../shared/config/linux.json")).unwrap();
        resource
            .join(&CONFIG.folder)
            .join(config["llamaExecutable"].as_str().unwrap())
    }
}

#[cfg(target_os = "linux")]
pub(crate) fn poll_ms() -> u64 {
    CONFIG.poll_ms
}

#[cfg(test)]
pub(crate) mod tests {
    use super::*;
    use std::io::BufRead;

    /// The tests share the one owner, so they run one at a time, the summary's too.
    pub(crate) static ONE: Mutex<()> = Mutex::new(());

    /// The fake program and the automatic runs, whose recording ends it, one test at a time: the automatic runs'
    /// lock first, then the program's.
    pub(crate) fn one() -> (MutexGuard<'static, ()>, MutexGuard<'static, ()>) {
        let serial = crate::summary_auto::testing::serial();
        (serial, ONE.lock().unwrap_or_else(PoisonError::into_inner))
    }

    /// The engine on this PC is the fake for this test run (`fake_server`).
    pub(crate) fn use_the_fake() {
        let _ = SHIPPED.set(fake(&SERVES));
    }

    /// How long the fake takes to answer a chat request, so a test can act while one is on its way.
    const ANSWERS_AFTER: Duration = Duration::from_millis(2000);

    /// Waits until the program answered `/health`, and a little longer, so the request after it is on its way.
    pub(crate) fn wait_until_sending() {
        let deadline = Instant::now() + Duration::from_secs(30);
        while !OWNER
            .lock()
            .unwrap()
            .running
            .as_ref()
            .is_some_and(|r| r.ready)
        {
            assert!(Instant::now() < deadline, "the program never answered");
            std::thread::sleep(Duration::from_millis(20));
        }
        std::thread::sleep(Duration::from_millis(400));
    }

    /// Whether the program runs now.
    pub(crate) fn running() -> bool {
        OWNER.lock().unwrap().running.is_some()
    }

    /// This test binary as the program: run with the filter of `fake_server` and a port, it answers as llama.cpp's
    /// server does.
    fn fake(arguments: &[&str]) -> Program {
        let exe = std::env::current_exe().unwrap();
        Program {
            model: exe.clone(),
            exe,
            arguments: arguments.iter().map(|a| a.to_string()).collect(),
            processor_arguments: Vec::new(),
            gpu_layers: 99,
            start: Duration::from_secs(60),
            poll: Duration::from_millis(50),
        }
    }

    const SERVES: [&str; 3] = ["local_engine::tests::fake_server", "--exact", "{port}"];

    /// Run by the owner as the child (its key in the environment, its port the last argument): `/health` answers 200,
    /// and a chat request with the key gets an answer, without it 401. In a test run of its own it does nothing.
    #[test]
    fn fake_server() {
        let (Ok(key), Some(Ok(port))) = (
            std::env::var("LLAMA_API_KEY"),
            std::env::args().next_back().map(|p| p.parse::<u16>()),
        ) else {
            return;
        };
        let listener = TcpListener::bind((Ipv4Addr::LOCALHOST, port)).unwrap();
        for stream in listener.incoming().flatten() {
            let mut reader = io::BufReader::new(&stream);
            let mut head = Vec::new();
            loop {
                let mut line = String::new();
                if reader.read_line(&mut line).unwrap_or(0) == 0 || line == "\r\n" {
                    break;
                }
                head.push(line.to_lowercase());
            }
            let length: usize = head
                .iter()
                .find_map(|l| l.strip_prefix("content-length:"))
                .map_or(0, |n| n.trim().parse().unwrap_or(0));
            let mut body = vec![0; length];
            let _ = reader.read_exact(&mut body);
            let keyed = head
                .iter()
                .any(|l| l.trim() == format!("authorization: bearer {key}"));
            let (status, answer) = match head.first().map(String::as_str) {
                Some(l) if l.starts_with("get /health ") => {
                    ("200 OK", r#"{"status":"ok"}"#.to_string())
                }
                Some(l) if l.starts_with("post /v1/responses ") && keyed => {
                    std::thread::sleep(ANSWERS_AFTER);
                    (
                        "200 OK",
                        serde_json::json!({
                            "status": "completed",
                            "output": [{"type": "message", "role": "assistant", "status": "completed",
                                "content": [{"type": "output_text", "text": "Notes from this PC."}]}]
                        }).to_string(),
                    )
                }
                _ => (
                    "401 Unauthorized",
                    r#"{"error":{"message":"Invalid API Key"}}"#.to_string(),
                ),
            };
            let _ = write!(
                &stream,
                "HTTP/1.1 {status}\r\nContent-Type: application/json\r\nContent-Length: {}\r\nConnection: close\r\n\r\n{answer}",
                answer.len()
            );
        }
    }

    // spec: summary R28
    #[test]
    fn the_shipped_argument_list_and_environment_are_closed() {
        let program = Program {
            exe: PathBuf::from(r"C:\Delia\llama\llama-server.exe"),
            model: PathBuf::from(r"C:\data\models\gemma-4-e4b-it\gemma-4-E4B_q4_0-it.gguf"),
            arguments: CONFIG.arguments.clone(),
            processor_arguments: CONFIG.processor_arguments.clone(),
            gpu_layers: CONFIG.gpu_layers,
            start: Duration::ZERO,
            poll: Duration::ZERO,
        };
        let shipped = [
            "--host",
            "127.0.0.1",
            "--port",
            "51234",
            "--offline",
            "--no-slots",
            "--no-ui",
            "--no-ui-mcp-proxy",
            "--no-mmproj",
            "--cache-ram",
            "0",
            "-m",
            r"C:\data\models\gemma-4-e4b-it\gemma-4-E4B_q4_0-it.gguf",
            "-c",
            "32768",
            "-np",
            "1",
            "-n",
            "4096",
            "--reasoning",
            "off",
            "-ngl",
            "99",
            "-t",
            "16",
        ];
        assert_eq!(arguments(&program, 51234, 16, false), shipped);
        // On the processor: no layers on the graphics chip, and no device for them.
        let mut processor: Vec<String> = shipped.map(String::from).to_vec();
        let layers = shipped.iter().position(|arg| *arg == "-ngl").unwrap() + 1;
        processor[layers] = "0".into();
        processor.extend(["--device".to_string(), "none".to_string()]);
        assert_eq!(arguments(&program, 51234, 16, true), processor);
        let command = command(&program, &arguments(&program, 51234, 16, false), "k3y");
        let mut names: Vec<_> = command
            .get_envs()
            .filter(|(_, value)| value.is_some())
            .map(|(name, _)| name.to_str().unwrap().to_string())
            .collect();
        names.sort();
        let mut expected = vec!["LLAMA_API_KEY".to_string()];
        #[cfg(windows)]
        let allowed_names = ["SystemRoot", "TEMP"].as_slice();
        #[cfg(target_os = "linux")]
        let allowed_names = [
            "HOME",
            "TMPDIR",
            "XDG_RUNTIME_DIR",
            "XDG_CACHE_HOME",
            "VK_ICD_FILENAMES",
            "VK_DRIVER_FILES",
        ]
        .as_slice();
        for name in allowed_names {
            if std::env::var_os(name).is_some() {
                expected.push(name.to_string());
            }
        }
        expected.sort();
        assert_eq!(names, expected);
        assert_eq!(command.get_current_dir(), program.exe.parent());
        assert_eq!(CONFIG.folder, "llama");
        assert_eq!(CONFIG.program, "llama-server.exe");
    }

    // spec: summary R28
    #[test]
    fn a_request_leaves_out_every_script_it_never_used_but_those_of_the_languages_delia_names() {
        assert!(SCRIPTS.len() > 10 && SCRIPTS.iter().all(|ranges| !ranges.is_empty()));
        // Latin and Cyrillic are never left out: a language picked for the summary is written in one of them
        // whatever the call was in.
        let banned = |c: char| {
            SCRIPTS
                .iter()
                .flatten()
                .any(|&(from, to)| (from..=to).contains(&c))
        };
        for c in "AzÁéñüÑ¿¡ЁёЯяІїЄґ0123456789.,:;!?()[]-–—«»\"'…☐☑\n".chars()
        {
            assert!(!banned(c), "{c:?}");
        }
        for c in "चর会한ひアاשไ".chars() {
            assert!(banned(c), "{c:?}");
        }
        let grammar = super::grammar("You write meeting notes.", "Обсудили релиз.").unwrap();
        assert!(
            grammar.starts_with("root ::= [^") && grammar.contains("\\u0900-\\u097F"),
            "{grammar}"
        );
        assert!(
            !super::grammar("", "चर्चा")
                .unwrap()
                .contains("\\u0900-\\u097F")
        );
    }

    // spec: summary R28
    #[test]
    fn a_lease_starts_the_program_once_it_listens_and_answers_and_the_last_lease_ends_it() {
        let _one = one();
        let program = fake(&SERVES);
        let first = lease();
        let ready = first.ready(&program).unwrap();
        let port = ready.port;
        assert_eq!(ready.key.len(), 64);
        let child = owner().running.as_ref().unwrap().child.id();
        assert_eq!(
            listener(port, child),
            Some(true),
            "the listener is the child"
        );
        let second = lease();
        assert_eq!(second.ready(&program).unwrap(), ready, "the same start");
        drop(first);
        assert!(health(port), "a lease still holds it");
        drop(second);
        assert!(owner().running.is_none());
        assert!(!health(port), "the last lease ended it");
    }

    // spec: summary R28
    #[test]
    fn kill_ends_it_and_the_next_request_starts_it_again_with_a_new_key() {
        let _one = one();
        let program = fake(&SERVES);
        let held = lease();
        let first = held.ready(&program).unwrap();
        end(first.start + 1);
        assert!(health(first.port), "the end of another start ends nothing");
        end(first.start);
        assert!(!health(first.port), "a failed request ends its own start");
        let again = held.ready(&program).unwrap();
        assert_ne!(again.key, first.key);
        kill();
        assert!(!health(again.port));
        assert!(
            held.ready(&program).is_ok(),
            "the next request starts it again"
        );
        drop(held);
    }

    // spec: summary R28
    #[test]
    fn a_missing_program_or_file_and_a_program_that_ends_are_failures() {
        let _one = one();
        let held = lease();
        let mut missing = fake(&SERVES);
        missing.exe = missing.exe.with_file_name("no-such-program.exe");
        assert_eq!(held.ready(&missing), Err(Failure::Program));
        let mut no_file = fake(&SERVES);
        no_file.model = no_file.model.with_file_name("no-such-file.gguf");
        assert_eq!(held.ready(&no_file), Err(Failure::File));
        // A filter no test has: the test binary ends at once, as a program that cannot load does.
        assert_eq!(
            held.ready(&fake(&["no-such-test", "--exact"])),
            Err(Failure::Start)
        );
        assert!(owner().running.is_none());
        drop(held);
        for failure in [
            Failure::Program,
            Failure::File,
            Failure::Downloading,
            Failure::Blocked,
            Failure::Start,
            Failure::Stopped,
        ] {
            assert!(!failure.words().is_empty());
        }
    }

    // spec: summary R28 R30 recording R45
    #[test]
    fn a_missing_file_while_its_download_runs_says_so_and_is_no_failure_that_pauses() {
        let _one = one();
        let held = lease();
        let mut no_file = fake(&SERVES);
        no_file.model = no_file.model.with_file_name("no-such-file.gguf");
        crate::local_download::tests::set_downloading(true);
        assert_eq!(held.ready(&no_file), Err(Failure::Downloading));
        // Recording R45: a download a call holds back says the same.
        crate::local_download::tests::set_waiting_for_call();
        assert_eq!(held.ready(&no_file), Err(Failure::Downloading));
        crate::local_download::tests::set_downloading(false);
        assert_eq!(held.ready(&no_file), Err(Failure::File));
        drop(held);
    }

    // spec: summary R28
    #[test]
    fn the_listener_table_names_the_process_that_listens() {
        let listener = TcpListener::bind((Ipv4Addr::LOCALHOST, 0)).unwrap();
        let port = listener.local_addr().unwrap().port();
        assert_eq!(super::listener(port, std::process::id()), Some(true));
        assert_eq!(listener_of(port), Some(true));
        assert_ne!(super::listener(port, std::process::id() + 1), Some(true));
        drop(listener);
        assert_listener_closed(port);
    }

    // A parallel test can be starting a child at the instant we close the socket.
    // Its descriptor can briefly survive in the system table. Never accept our own
    // process as the owner after close, and still require the entry to disappear.
    pub(crate) fn assert_listener_closed(port: u16) {
        let deadline = Instant::now() + Duration::from_secs(2);
        let mut observed = listener_of(port);
        while observed == Some(false) && Instant::now() < deadline {
            std::thread::sleep(Duration::from_millis(CONFIG.poll_ms));
            observed = listener_of(port);
        }
        assert_eq!(observed, None);
    }

    // spec: summary R14 R28, ask R3
    #[test]
    fn a_cancelled_waiter_returns_before_the_current_request_releases_its_slot() {
        use std::sync::mpsc;
        let _one = one();
        let active = RunMark::new(false);
        let waiting = RunMark::new(false);
        let held = as_run(active.clone(), || Slot::take().unwrap());
        let (entered, ready) = mpsc::channel();
        let (finished, result) = mpsc::channel();
        let worker = std::thread::spawn({
            let mark = waiting.clone();
            move || {
                as_run(mark, || {
                    entered.send(()).unwrap();
                    finished.send(Slot::take().err()).unwrap();
                })
            }
        });
        ready.recv_timeout(Duration::from_secs(5)).unwrap();
        waiting.cancel.stop();
        end_for(waiting.ticket);
        let stopped = result.recv_timeout(Duration::from_secs(3));
        assert_eq!(owner().holder, Some(Holder::Run(active.ticket)));
        drop(held);
        worker.join().unwrap();
        assert_eq!(stopped, Ok(Some(Failure::Stopped)));
        assert!(Slot::take().is_ok());
    }

    // spec: summary R28
    #[test]
    fn a_cancel_ends_the_program_only_while_its_run_holds_the_slot_and_a_waiting_run_sends_nothing()
    {
        let _one = one();
        let held = lease();
        held.ready(&fake(&SERVES)).unwrap();
        let mark = RunMark {
            ticket: 7,
            cancel: Arc::new(RequestStop::default()),
            auto: false,
        };
        end_for(7);
        assert!(running(), "a run that holds no slot ends nothing");
        as_run(mark.clone(), || {
            let _slot = Slot::take().unwrap();
            end_for(8);
            assert!(running(), "another run's Cancel ends nothing");
            end_for(7);
            assert!(!running(), "its own Cancel ends the request it waits for");
        });
        // A request of another run takes the slot after this one released it: this run's Cancel ends nothing.
        let other = RunMark {
            ticket: 10,
            cancel: Arc::new(RequestStop::default()),
            auto: false,
        };
        held.ready(&fake(&SERVES)).unwrap();
        as_run(other, || {
            let _slot = Slot::take().unwrap();
            end_for(7);
            assert!(running(), "the slot is another run's now");
        });
        mark.cancel.stop();
        let waited = as_run(mark, || Slot::take().err());
        assert_eq!(
            waited,
            Some(Failure::Stopped),
            "a run cancelled while it waited sends nothing"
        );
        drop(held);
    }

    // spec: summary R28 recording R45
    #[test]
    fn a_call_only_detection_sees_ends_the_program_only_while_no_click_holds_it() {
        let _one = one();
        let program = fake(&SERVES);
        let mark = RunMark {
            ticket: 11,
            cancel: Arc::new(RequestStop::default()),
            auto: true,
        };
        let automatic = as_run(mark.clone(), lease);
        let first = automatic.ready(&program).unwrap();
        kill_unless_clicked();
        assert!(!health(first.port), "an automatic run's alone: it ends");
        let clicked = lease();
        let again = clicked.ready(&program).unwrap();
        kill_unless_clicked();
        assert!(health(again.port), "a request the user clicked keeps it");
        kill();
        assert!(
            !health(again.port),
            "a recording that starts ends it all the same"
        );
        drop(clicked);
        let alone = as_run(mark, lease);
        let last = alone.ready(&program).unwrap();
        kill_unless_clicked();
        assert!(!health(last.port), "the click's end counts it no more");
        drop((automatic, alone));
    }

    // spec: summary R28
    #[test]
    fn a_cancel_after_the_slot_was_taken_starts_no_child() {
        let _one = one();
        kill();
        let held = lease();
        let mark = RunMark {
            ticket: 9,
            cancel: Arc::new(RequestStop::default()),
            auto: false,
        };
        let started = as_run(mark.clone(), || {
            let _slot = Slot::take().unwrap();
            // The Cancel, or a recording, comes now, with no child for it to end yet.
            mark.cancel.stop();
            held.ready(&fake(&SERVES))
        });
        assert_eq!(started, Err(Failure::Stopped));
        assert!(!running(), "no child started for a stopped run");
        drop(held);
    }

    fn listener_of(port: u16) -> Option<bool> {
        super::listener(port, std::process::id())
    }

    // spec: summary R28
    #[test]
    #[ignore = "hardware: starts llama.cpp's server from target\\<profile>\\llama with the file DELIA_LLAMA_MODEL names and asks it one line through /v1/responses; DELIA_HW_TESTS=1"]
    fn the_shipped_program_starts_and_answers() {
        assert_eq!(
            std::env::var("DELIA_HW_TESTS").as_deref(),
            Ok("1"),
            "the_shipped_program_starts_and_answers starts the real program: set DELIA_HW_TESTS=1 to run it"
        );
        let model = std::env::var_os("DELIA_LLAMA_MODEL")
            .expect("DELIA_LLAMA_MODEL names the file the program writes with");
        let _one = one();
        // target\<profile>\deps\<test>.exe: the build copies the llama folder to target\<profile>\llama.
        let profile = std::env::current_exe()
            .unwrap()
            .parent()
            .unwrap()
            .parent()
            .unwrap()
            .to_path_buf();
        let program = Program {
            exe: profile.join(&CONFIG.folder).join(&CONFIG.program),
            model: PathBuf::from(model),
            arguments: CONFIG.arguments.clone(),
            processor_arguments: CONFIG.processor_arguments.clone(),
            gpu_layers: CONFIG.gpu_layers,
            start: Duration::from_secs(CONFIG.start_seconds),
            poll: Duration::from_millis(CONFIG.poll_ms),
        };
        let held = lease();
        let began = Instant::now();
        let ready = held.ready(&program).unwrap();
        println!("ready on port {} after {:?}", ready.port, began.elapsed());
        // One line through /v1/responses with the start's key, as the engine on this PC asks.
        use delia_net::summary::{Protocol, SendLimits, answer, responses_request, send};
        let base = format!("http://127.0.0.1:{}/v1", ready.port);
        let request = responses_request(
            &base,
            "/responses",
            "",
            Some(&ready.key),
            "Answer with exactly one word.",
            "Reply with the word OK.",
        );
        let limits = SendLimits {
            request_seconds: 600,
            max_answer_bytes: 1 << 20,
        };
        let (status, body) = send(&request, &limits).unwrap();
        let text = answer(Protocol::Responses, status, &body, Some(&ready.key), 500).unwrap();
        println!("answered {text:?} after {:?}", began.elapsed());
        assert!(!text.trim().is_empty());
        drop(held);
        assert!(!health(ready.port));
    }
}
