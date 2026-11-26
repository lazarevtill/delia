// Spec: docs/specs/summary.md
//! The program behind the engine on this PC (R28): llama.cpp's server, from the installer's `llama` folder, with the
//! file it writes with from the data folder. The first lease starts it with the closed argument list of
//! `shared/config/llama-server.json`, an environment of `SystemRoot`, `TEMP` and a key of its own start only, from its
//! own folder, at below-normal priority, its output to nothing, in a job object that ends it with Delia; the last lease
//! ends it. A request goes to it only once the listener on its port is the child and `/health` answers 200, and only
//! while the child lives. A recording that starts, a Cancel and a failed request end it (`kill`).

use crate::strings::s;
use serde::Deserialize;
use std::ffi::c_void;
use std::io::{self, Read, Write};
use std::net::{Ipv4Addr, SocketAddr, TcpListener, TcpStream};
use std::os::windows::io::{AsRawHandle, FromRawHandle, OwnedHandle};
use std::os::windows::process::CommandExt;
use std::path::{Path, PathBuf};
use std::process::{Child, Command, Stdio};
use std::sync::{LazyLock, Mutex, OnceLock};
use std::time::{Duration, Instant};
use windows_sys::Win32::NetworkManagement::IpHelper::{
    GetExtendedTcpTable, TCP_TABLE_OWNER_PID_LISTENER,
};
use windows_sys::Win32::Networking::WinSock::AF_INET;
use windows_sys::Win32::System::JobObjects::{
    AssignProcessToJobObject, CreateJobObjectW, JOB_OBJECT_LIMIT_KILL_ON_JOB_CLOSE,
    JOBOBJECT_EXTENDED_LIMIT_INFORMATION, JobObjectExtendedLimitInformation,
    SetInformationJobObject,
};
use windows_sys::Win32::System::Threading::{BELOW_NORMAL_PRIORITY_CLASS, CREATE_NO_WINDOW};

#[derive(Deserialize)]
struct ConfigFile {
    run: RunConfig,
}

/// `run` of `shared/config/llama-server.json`.
#[derive(Deserialize)]
#[serde(deny_unknown_fields, rename_all = "camelCase")]
struct RunConfig {
    folder: String,
    program: String,
    /// The file it writes with, under the data folder's `models`, a row of `shared/config/models.json`.
    model: String,
    arguments: Vec<String>,
    start_seconds: u64,
    poll_ms: u64,
}

static CONFIG: LazyLock<RunConfig> = LazyLock::new(|| {
    serde_json::from_str::<ConfigFile>(include_str!("../../../../shared/config/llama-server.json"))
        .expect("shared/config/llama-server.json is valid; a test parses it")
        .run
});

/// What starts the program: its file, the file it writes with, its arguments with `{port}`, `{model}` and
/// `{threads}`, and how long its start may take and how often it is looked at meanwhile.
pub(crate) struct Program {
    pub(crate) exe: PathBuf,
    pub(crate) model: PathBuf,
    pub(crate) arguments: Vec<String>,
    pub(crate) start: Duration,
    pub(crate) poll: Duration,
}

static SHIPPED: OnceLock<Program> = OnceLock::new();

/// The installer's program, in the `llama` folder beside `delia.exe`, and the file it writes with in `data_dir`.
pub(crate) fn init(data_dir: &Path) {
    let dir = std::env::current_exe()
        .ok()
        .and_then(|exe| exe.parent().map(Path::to_path_buf))
        .unwrap_or_default();
    let _ = SHIPPED.set(Program {
        exe: dir.join(&CONFIG.folder).join(&CONFIG.program),
        model: model_path(data_dir),
        arguments: CONFIG.arguments.clone(),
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

/// Why the program does not answer: a missing program (`localProgram`) or file to write with (`localFile`), a start
/// Windows refused (`localBlocked`), one that ended or never answered (`localStart`), all of which every later run
/// would meet too (R26), or a stop as it started (`localStopped`).
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub(crate) enum Failure {
    Program,
    File,
    Blocked,
    Start,
    Stopped,
}

impl Failure {
    pub(crate) fn code(self) -> &'static str {
        match self {
            Failure::Program => "localProgram",
            Failure::File => "localFile",
            Failure::Blocked => "localBlocked",
            Failure::Start => "localStart",
            Failure::Stopped => "localStopped",
        }
    }

    pub(crate) fn words(self) -> String {
        match self {
            Failure::Program => s::summary_error_local_program(),
            Failure::File => s::summary_error_local_file(),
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
    _job: OwnedHandle,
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
    running: Option<Running>,
    starts: u64,
}

static OWNER: Mutex<Owner> = Mutex::new(Owner {
    leases: 0,
    running: None,
    starts: 0,
});

/// A hold on the program: while one is held it may run; the last one's end ends it.
pub(crate) struct Lease(());

pub(crate) fn lease() -> Lease {
    OWNER.lock().unwrap().leases += 1;
    Lease(())
}

impl Drop for Lease {
    fn drop(&mut self) {
        let ended = {
            let mut owner = OWNER.lock().unwrap();
            owner.leases -= 1;
            if owner.leases == 0 {
                owner.running.take()
            } else {
                None
            }
        };
        drop(ended);
    }
}

/// A recording that starts, a Cancel or a failed request: the program ends now; the next request starts it again.
pub(crate) fn kill() {
    let ended = OWNER.lock().unwrap().running.take();
    drop(ended);
}

/// The program as the installer and the data folder have it.
pub(crate) fn shipped() -> Result<&'static Program, Failure> {
    SHIPPED.get().ok_or(Failure::Program)
}

impl Lease {
    /// The port and key of the program, started if it is not running, once its own listener answers `/health` with
    /// 200; a stop meanwhile, or a start that fails, is the failure.
    pub(crate) fn ready(&self, program: &Program) -> Result<(u16, String), Failure> {
        let (start, port, key) = {
            let mut owner = OWNER.lock().unwrap();
            let alive = owner
                .running
                .as_mut()
                .is_some_and(|r| matches!(r.child.try_wait(), Ok(None)));
            if !alive {
                drop(owner.running.take());
                owner.starts += 1;
                let running = spawn(program, owner.starts)?;
                owner.running = Some(running);
            }
            let running = owner.running.as_ref().expect("started above");
            if running.ready {
                return Ok((running.port, running.key.clone()));
            }
            (running.start, running.port, running.key.clone())
        };
        let deadline = Instant::now() + program.start;
        loop {
            let child = {
                let mut owner = OWNER.lock().unwrap();
                match owner.running.as_mut() {
                    Some(r) if r.start == start => match r.child.try_wait() {
                        Ok(None) => r.child.id(),
                        _ => {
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
                Some(true) if health(port) => {
                    let mut owner = OWNER.lock().unwrap();
                    return match owner.running.as_mut() {
                        Some(r) if r.start == start => {
                            r.ready = true;
                            Ok((port, key))
                        }
                        _ => Err(Failure::Stopped),
                    };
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

/// Ends the program when it is still the start `start`.
fn end(start: u64) {
    let ended = {
        let mut owner = OWNER.lock().unwrap();
        match &owner.running {
            Some(r) if r.start == start => owner.running.take(),
            _ => None,
        }
    };
    drop(ended);
}

/// The program's command: the closed argument list with the port, the file and the thread count filled in, run from
/// its own folder with an environment of `SystemRoot`, `TEMP` and the key only, its output to nothing.
fn command(program: &Program, port: u16, key: &str, threads: usize) -> Command {
    let (port, model, threads) = (
        port.to_string(),
        program.model.display().to_string(),
        threads.to_string(),
    );
    let mut command = Command::new(&program.exe);
    command
        .args(program.arguments.iter().map(|a| match a.as_str() {
            "{port}" => port.as_str(),
            "{model}" => model.as_str(),
            "{threads}" => threads.as_str(),
            other => other,
        }))
        .current_dir(program.exe.parent().unwrap_or(Path::new(".")))
        .env_clear()
        .env("LLAMA_API_KEY", key)
        .stdin(Stdio::null())
        .stdout(Stdio::null())
        .stderr(Stdio::null())
        .creation_flags(BELOW_NORMAL_PRIORITY_CLASS | CREATE_NO_WINDOW);
    for name in ["SystemRoot", "TEMP"] {
        if let Some(value) = std::env::var_os(name) {
            command.env(name, value);
        }
    }
    command
}

/// Starts the program on a free loopback port with a new key, in a job that ends it when Delia ends.
fn spawn(program: &Program, start: u64) -> Result<Running, Failure> {
    if !program.exe.is_file() {
        return Err(Failure::Program);
    }
    if !program.model.is_file() {
        return Err(Failure::File);
    }
    let port = free_port().map_err(|_| Failure::Start)?;
    let key: String = crate::calendar::random::<32>()
        .map_err(|_| Failure::Start)?
        .iter()
        .map(|b| format!("{b:02x}"))
        .collect();
    let threads = std::thread::available_parallelism().map_or(1, |n| n.get());
    let mut child = command(program, port, &key, threads)
        .spawn()
        .map_err(|_| Failure::Blocked)?;
    match job(&child) {
        Ok(job) => Ok(Running {
            child,
            _job: job,
            port,
            key,
            start,
            ready: false,
        }),
        Err(_) => {
            let _ = child.kill();
            let _ = child.wait();
            Err(Failure::Start)
        }
    }
}

/// A port no one listens on now: the system gives one to a socket bound to port 0, which is closed again.
fn free_port() -> io::Result<u16> {
    Ok(TcpListener::bind((Ipv4Addr::LOCALHOST, 0))?
        .local_addr()?
        .port())
}

/// A job object that ends `child` when its last handle closes, as when Delia ends.
fn job(child: &Child) -> io::Result<OwnedHandle> {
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

/// Whether the TCP listeners on `port` of 127.0.0.1 or every address are `child`'s alone (`Some(true)`), include
/// another program's (`Some(false)`), or there is none yet (`None`), from Windows' table of listeners.
fn listener(port: u16, child: u32) -> Option<bool> {
    let owners = listeners(port).ok()?;
    if owners.is_empty() {
        None
    } else {
        Some(owners.iter().all(|&pid| pid == child))
    }
}

/// The processes listening on `port` of 127.0.0.1 or of every IPv4 address (`GetExtendedTcpTable`).
fn listeners(port: u16) -> io::Result<Vec<u32>> {
    let mut size = 0u32;
    let mut table: Vec<u32> = Vec::new();
    for _ in 0..4 {
        // SAFETY: `table` holds `size` bytes, and the call writes at most that many.
        let status = unsafe {
            GetExtendedTcpTable(
                table.as_mut_ptr().cast::<c_void>(),
                &mut size,
                0,
                u32::from(AF_INET),
                TCP_TABLE_OWNER_PID_LISTENER,
                0,
            )
        };
        match status {
            0 => break,
            // ERROR_INSUFFICIENT_BUFFER: the table grew; `size` says how much it needs now.
            122 => table = vec![0; (size as usize).div_ceil(4)],
            other => return Err(io::Error::from_raw_os_error(other as i32)),
        }
    }
    // MIB_TCPTABLE_OWNER_PID: the count, then rows of state, local address and port, remote address and port, and pid.
    let count = *table.first().ok_or(io::ErrorKind::InvalidData)? as usize;
    let rows = table
        .get(1..1 + 6 * count)
        .ok_or(io::ErrorKind::InvalidData)?;
    let ours = [u32::from_ne_bytes([127, 0, 0, 1]), 0];
    Ok(rows
        .as_chunks::<6>()
        .0
        .iter()
        .filter(|row| ours.contains(&row[1]) && u16::from_be(row[2] as u16) == port)
        .map(|row| row[5])
        .collect())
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

#[cfg(test)]
pub(crate) mod tests {
    use super::*;
    use std::io::BufRead;

    /// The tests share the one owner, so they run one at a time, the summary's too.
    pub(crate) static ONE: Mutex<()> = Mutex::new(());

    /// The engine on this PC is the fake for this test run (`fake_server`).
    pub(crate) fn use_the_fake() {
        let _ = SHIPPED.set(fake(&SERVES));
    }

    /// This test binary as the program: run with the filter of `fake_server` and a port, it answers as llama.cpp's
    /// server does.
    fn fake(arguments: &[&str]) -> Program {
        let exe = std::env::current_exe().unwrap();
        Program {
            model: exe.clone(),
            exe,
            arguments: arguments.iter().map(|a| a.to_string()).collect(),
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
                Some(l) if l.starts_with("get /health ") => ("200 OK", r#"{"status":"ok"}"#.to_string()),
                Some(l) if l.starts_with("post /chat/completions ") && keyed => (
                    "200 OK",
                    r#"{"choices":[{"message":{"content":"Notes from this PC."},"finish_reason":"stop"}]}"#
                        .to_string(),
                ),
                _ => ("401 Unauthorized", r#"{"error":{"message":"Invalid API Key"}}"#.to_string()),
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
            start: Duration::ZERO,
            poll: Duration::ZERO,
        };
        let command = command(&program, 51234, "k3y", 16);
        let args: Vec<_> = command.get_args().map(|a| a.to_str().unwrap()).collect();
        assert_eq!(
            args,
            [
                "--host",
                "127.0.0.1",
                "--port",
                "51234",
                "--offline",
                "--no-slots",
                "--no-ui",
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
            ]
        );
        let mut names: Vec<_> = command
            .get_envs()
            .filter(|(_, value)| value.is_some())
            .map(|(name, _)| name.to_str().unwrap().to_string())
            .collect();
        names.sort();
        let mut expected = vec!["LLAMA_API_KEY".to_string()];
        for name in ["SystemRoot", "TEMP"] {
            if std::env::var_os(name).is_some() {
                expected.push(name.to_string());
            }
        }
        expected.sort();
        assert_eq!(names, expected);
        assert_eq!(
            command.get_current_dir(),
            Some(Path::new(r"C:\Delia\llama"))
        );
        assert_eq!(CONFIG.folder, "llama");
        assert_eq!(CONFIG.program, "llama-server.exe");
    }

    // spec: summary R28
    #[test]
    fn a_lease_starts_the_program_once_it_listens_and_answers_and_the_last_lease_ends_it() {
        let _one = ONE.lock().unwrap();
        let program = fake(&SERVES);
        let first = lease();
        let (port, key) = first.ready(&program).unwrap();
        assert_eq!(key.len(), 64);
        let child = OWNER.lock().unwrap().running.as_ref().unwrap().child.id();
        assert_eq!(
            listeners(port).unwrap(),
            [child],
            "the listener is the child"
        );
        let second = lease();
        assert_eq!(
            second.ready(&program).unwrap(),
            (port, key.clone()),
            "the same start"
        );
        drop(first);
        assert!(health(port), "a lease still holds it");
        drop(second);
        assert!(OWNER.lock().unwrap().running.is_none());
        assert!(!health(port), "the last lease ended it");
    }

    // spec: summary R28
    #[test]
    fn kill_ends_it_and_the_next_request_starts_it_again_with_a_new_key() {
        let _one = ONE.lock().unwrap();
        let program = fake(&SERVES);
        let held = lease();
        let (port, key) = held.ready(&program).unwrap();
        kill();
        assert!(!health(port));
        let (again, other) = held.ready(&program).unwrap();
        assert!(health(again));
        assert_ne!(key, other);
        drop(held);
    }

    // spec: summary R28
    #[test]
    fn a_missing_program_or_file_and_a_program_that_ends_are_failures() {
        let _one = ONE.lock().unwrap();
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
        assert!(OWNER.lock().unwrap().running.is_none());
        drop(held);
        for failure in [
            Failure::Program,
            Failure::File,
            Failure::Blocked,
            Failure::Start,
            Failure::Stopped,
        ] {
            assert!(!failure.words().is_empty());
        }
    }

    // spec: summary R28
    #[test]
    fn the_listener_table_names_the_process_that_listens() {
        let listener = TcpListener::bind((Ipv4Addr::LOCALHOST, 0)).unwrap();
        let port = listener.local_addr().unwrap().port();
        assert_eq!(listeners(port).unwrap(), [std::process::id()]);
        assert_eq!(listener_of(port), Some(true));
        assert_eq!(super::listener(port, std::process::id() + 1), Some(false));
        drop(listener);
        assert_eq!(super::listener(port, std::process::id()), None);
    }

    fn listener_of(port: u16) -> Option<bool> {
        super::listener(port, std::process::id())
    }

    // spec: summary R28
    #[test]
    #[ignore = "hardware: starts llama.cpp's server from target\\<profile>\\llama with the file DELIA_LLAMA_MODEL names and asks it one line; DELIA_HW_TESTS=1"]
    fn the_shipped_program_starts_and_answers() {
        assert_eq!(
            std::env::var("DELIA_HW_TESTS").as_deref(),
            Ok("1"),
            "the_shipped_program_starts_and_answers starts the real program: set DELIA_HW_TESTS=1 to run it"
        );
        let model = std::env::var_os("DELIA_LLAMA_MODEL")
            .expect("DELIA_LLAMA_MODEL names the file the program writes with");
        let _one = ONE.lock().unwrap();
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
            start: Duration::from_secs(CONFIG.start_seconds),
            poll: Duration::from_millis(CONFIG.poll_ms),
        };
        let held = lease();
        let began = Instant::now();
        let (port, _key) = held.ready(&program).unwrap();
        println!("ready on port {port} after {:?}", began.elapsed());
        assert!(health(port));
        drop(held);
        assert!(!health(port));
    }
}
