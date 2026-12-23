// Spec: docs/specs/detection.md
//! R1, R7: which other processes hold the microphone now, the processes with an active capture session on an active
//! capture device, and Windows' notifications when that may have changed: a capture device added, removed or changing
//! state, a capture session made, and a capture session's state. A notification only calls the waker; the owner of
//! the watch reads the sessions again, which registers for every session's notifications anew. A session Windows
//! reports made is kept by the watch until it expires, as an enumeration may miss it once the notification's
//! reference is released (`IAudioSessionEnumerator`'s remarks).

use delia_core::detection::same_name;
use delia_core::log::log;
use std::cell::OnceCell;
use std::collections::{HashMap, HashSet};
use std::path::Path;
use std::sync::{Arc, Mutex};
use std::time::{Duration, Instant};
use windows::Win32::Foundation::{CloseHandle, FILETIME, PROPERTYKEY};
use windows::Win32::Media::Audio::{
    AudioSessionDisconnectReason, AudioSessionState, AudioSessionStateActive,
    AudioSessionStateExpired, DEVICE_STATE, DEVICE_STATE_ACTIVE, EDataFlow, ERole,
    IAudioSessionControl, IAudioSessionControl2, IAudioSessionEvents, IAudioSessionEvents_Impl,
    IAudioSessionManager2, IAudioSessionNotification, IAudioSessionNotification_Impl,
    IMMDeviceEnumerator, IMMNotificationClient, IMMNotificationClient_Impl, MMDeviceEnumerator,
    eCapture,
};
use windows::Win32::System::Com::{
    CLSCTX_ALL, CO_MTA_USAGE_COOKIE, CoCreateInstance, CoDecrementMTAUsage, CoIncrementMTAUsage,
    CoTaskMemFree,
};
use windows::Win32::System::Diagnostics::ToolHelp::{
    CreateToolhelp32Snapshot, PROCESSENTRY32W, Process32FirstW, Process32NextW, TH32CS_SNAPPROCESS,
};
use windows::Win32::System::Threading::{
    GetProcessTimes, OpenProcess, PROCESS_NAME_WIN32, PROCESS_QUERY_LIMITED_INFORMATION,
    QueryFullProcessImageNameW,
};
use windows::core::{BOOL, GUID, IUnknown, Interface, PCWSTR, PWSTR, Ref, Result, implement};

/// Called on a thread of Windows' own when the capture sessions may have changed.
pub type Waker = Arc<dyn Fn() + Send + Sync>;

/// What `SessionWatch::holding` read: the names, each once, and whether Windows did not answer whole for a device that has
/// some, so the owner reads again though nothing may wake it.
#[derive(Debug, Default, PartialEq, Eq)]
pub struct Holding {
    pub names: Vec<String>,
    pub stale: bool,
}

/// One read of an active capture device.
struct DeviceRead {
    id: String,
    names: Vec<String>,
    whole: bool,
}

/// Each active capture device's names at its last whole read, by endpoint id, and since when its reads failed.
#[derive(Default)]
struct LastRead(HashMap<String, (Vec<String>, Option<Instant>)>);

impl LastRead {
    /// R1: the names of `reads`, taken at `now`: a device not read whole also has those of its last whole read, for at
    /// most `keep` from the first read that failed. A device not in `reads`, as one unplugged, is forgotten.
    fn take(&mut self, reads: Vec<DeviceRead>, now: Instant, keep: Duration) -> Holding {
        let mut before = std::mem::take(&mut self.0);
        let mut holding = Holding::default();
        for read in reads {
            holding.names.extend(read.names.iter().cloned());
            let last = if read.whole {
                (read.names, None)
            } else {
                let (names, failing) = before.remove(&read.id).unwrap_or_default();
                let since = failing.unwrap_or(now);
                holding.stale |= !read.names.is_empty();
                if now.duration_since(since) < keep {
                    holding.stale |= !names.is_empty();
                    holding.names.extend(names.iter().cloned());
                }
                (names, Some(since))
            };
            self.0.insert(read.id, last);
        }
        holding
    }
}

/// Registered for the capture devices' and sessions' notifications from `start` until it drops.
pub struct SessionWatch {
    enumerator: IMMDeviceEnumerator,
    devices: IMMNotificationClient,
    waker: Waker,
    /// Each active capture device's session manager, with the client it calls when a session is made.
    managers: Vec<(IAudioSessionManager2, IAudioSessionNotification)>,
    /// Each capture session read last, with the client it calls when its state changes.
    sessions: Vec<(IAudioSessionControl, IAudioSessionEvents)>,
    /// The capture sessions Windows reported made, kept until they expire.
    made: Arc<Mutex<Vec<IAudioSessionControl>>>,
    last: LastRead,
    /// Last, so it drops after everything that lives in the apartment.
    _mta: Mta,
}

// SAFETY: MMDevAPI's and the session manager's objects are free-threaded and the clients are agile; the watch is made
// on one thread and handed to the thread that reads and drops it.
unsafe impl Send for SessionWatch {}

impl SessionWatch {
    /// Registers for the capture devices' notifications; `waker` is called each time the sessions may have changed.
    /// The sessions' own notifications start at the first `holding`.
    pub fn start(waker: Waker) -> Result<SessionWatch> {
        // SAFETY: the apartment is kept until the watch drops, so a thread with none of its own makes and calls the
        // enumerator in it; the watch holds every client for as long as it is registered.
        unsafe {
            let mta = Mta(CoIncrementMTAUsage()?);
            let enumerator: IMMDeviceEnumerator =
                CoCreateInstance(&MMDeviceEnumerator, None, CLSCTX_ALL)?;
            let devices: IMMNotificationClient = Devices {
                waker: Arc::clone(&waker),
            }
            .into();
            enumerator.RegisterEndpointNotificationCallback(&devices)?;
            Ok(SessionWatch {
                enumerator,
                devices,
                waker,
                managers: Vec::new(),
                sessions: Vec::new(),
                made: Arc::default(),
                last: LastRead::default(),
                _mta: mta,
            })
        }
    }

    /// The executable names, without `.exe`, of the other processes with an active capture session on an active
    /// capture device, each once. Every device's and session's notification is registered anew first, so a change
    /// after the read always calls the waker. A device Windows could not be asked about whole keeps the names of its
    /// last whole read (`LastRead`), so a read that failed is never a let-go; one no longer active is left out.
    pub fn holding(&mut self) -> Result<Holding> {
        self.release();
        // Each active device: its endpoint id, the names read and whether every question about it was answered.
        let mut reads: Vec<DeviceRead> = Vec::new();
        // Each session found, with its device's place in `reads`; none for one reported made.
        let mut found: Vec<(IAudioSessionControl, Option<usize>)> = Vec::new();
        // SAFETY: COM calls on objects of this apartment; each client registered is kept until it is unregistered.
        unsafe {
            let devices = self
                .enumerator
                .EnumAudioEndpoints(eCapture, DEVICE_STATE_ACTIVE)?;
            for index in 0..devices.GetCount()? {
                let Ok((device, id)) = devices.Item(index).and_then(|device| {
                    let id = device.GetId()?;
                    // Windows' string, copied and given back.
                    let text = String::from_utf16_lossy(id.as_wide());
                    CoTaskMemFree(Some(id.0 as *const _));
                    Ok((device, text))
                }) else {
                    continue;
                };
                let at = reads.len();
                reads.push(DeviceRead {
                    id,
                    names: Vec::new(),
                    whole: false,
                });
                // Windows sends a manager's session notifications only once its sessions were listed.
                let Ok(manager) = device
                    .Activate::<IAudioSessionManager2>(CLSCTX_ALL, None)
                    .and_then(|manager| manager.GetSessionEnumerator().map(|_| manager))
                else {
                    continue;
                };
                let made: IAudioSessionNotification = Made {
                    waker: Arc::clone(&self.waker),
                    made: Arc::clone(&self.made),
                }
                .into();
                if manager.RegisterSessionNotification(&made).is_err() {
                    continue;
                }
                self.managers.push((manager.clone(), made));
                let Ok((list, count)) = manager
                    .GetSessionEnumerator()
                    .and_then(|list| list.GetCount().map(|count| (list, count)))
                else {
                    continue;
                };
                reads[at].whole = true;
                for index in 0..count {
                    match list.GetSession(index) {
                        Ok(session) => found.push((session, Some(at))),
                        Err(_) => reads[at].whole = false,
                    }
                }
            }
        }
        // The sessions reported made, which the enumeration may have missed; an expired one goes.
        {
            let mut made = self.made.lock().unwrap();
            // SAFETY: a plain query of a session this watch holds.
            made.retain(|session| {
                unsafe { session.GetState() }.is_ok_and(|state| state != AudioSessionStateExpired)
            });
            found.extend(made.iter().map(|session| (session.clone(), None)));
        }
        let own = std::process::id();
        let mut seen: Vec<IUnknown> = Vec::new();
        let mut made_names = Vec::new();
        // A session only reported made is active, but its end would never be told.
        let mut made_untold = false;
        // Read once, and only when a WebView2 process holds the microphone.
        let parents = OnceCell::new();
        for (session, device) in found {
            let mut unread = || {
                if let Some(at) = device {
                    reads[at].whole = false;
                }
            };
            // A session listed and reported made is one object: COM gives it one IUnknown.
            let Ok(identity) = session.cast::<IUnknown>() else {
                unread();
                continue;
            };
            if seen.contains(&identity) {
                continue;
            }
            seen.push(identity);
            let events: IAudioSessionEvents = States {
                waker: Arc::clone(&self.waker),
            }
            .into();
            // SAFETY: COM calls on a session of this apartment; the client is kept until it is unregistered.
            unsafe {
                let told = session.RegisterAudioSessionNotification(&events).is_ok();
                if told {
                    self.sessions.push((session.clone(), events));
                }
                // Read after the registration, so a change between them still calls the waker.
                match session.GetState() {
                    Ok(state) if state != AudioSessionStateActive => continue,
                    Ok(_) if told => {}
                    // Active but its end would never be told, or not answered: the device is read again.
                    Ok(_) => unread(),
                    Err(_) => {
                        unread();
                        continue;
                    }
                }
                let Ok(pid) = session
                    .cast::<IAudioSessionControl2>()
                    .and_then(|session| session.GetProcessId())
                else {
                    unread();
                    continue;
                };
                if pid == 0 || pid == own {
                    continue;
                }
                let parent = |pid| parents.get_or_init(parents_now).get(&pid).copied();
                if let Some((pid, name)) = host(pid, process_name, parent, started)
                    && pid != own
                {
                    match device {
                        Some(at) => reads[at].names.push(name),
                        None => {
                            made_untold |= !told;
                            made_names.push(name);
                        }
                    }
                }
            }
        }
        let keep = Duration::from_secs(crate::config().sessions_unread_seconds);
        let mut holding = self.last.take(reads, Instant::now(), keep);
        holding.names.extend(made_names);
        holding.stale |= made_untold;
        let mut seen = HashSet::new();
        holding.names.retain(|name| seen.insert(name.clone()));
        Ok(holding)
    }

    /// Unregisters every session's and manager's client.
    fn release(&mut self) {
        // SAFETY: each client was registered with the object it is unregistered from; Windows waits for a notification
        // in progress before it answers.
        unsafe {
            for (session, events) in self.sessions.drain(..) {
                if session.UnregisterAudioSessionNotification(&events).is_err() {
                    // Windows may still call a client it did not let go of, so it is never freed.
                    std::mem::forget(events);
                }
            }
            for (manager, made) in self.managers.drain(..) {
                if manager.UnregisterSessionNotification(&made).is_err() {
                    std::mem::forget(made);
                }
            }
        }
    }
}

impl Drop for SessionWatch {
    fn drop(&mut self) {
        self.release();
        // SAFETY: as in `release`.
        if let Err(e) = unsafe {
            self.enumerator
                .UnregisterEndpointNotificationCallback(&self.devices)
        } {
            log(
                "meeting detection could not stop watching the audio devices",
                &[("hresult", &(e.code().0 as u32))],
            );
            std::mem::forget(self.devices.clone());
        }
    }
}

/// R1: the process a capture session is named after, with its name: the session's own, but for the WebView2 runtime's
/// `msedgewebview2`, which apps share, the program that started that WebView2, its first ancestor of another name,
/// each started before the process below it, as Windows gives an ended process's id to a later one. `None` when a name,
/// a parent or a start is unknown, or the ids loop.
fn host(
    pid: u32,
    name_of: impl Fn(u32) -> Option<String>,
    parent_of: impl Fn(u32) -> Option<u32>,
    started: impl Fn(u32) -> Option<u64>,
) -> Option<(u32, String)> {
    let mut at = pid;
    let mut name = name_of(at)?;
    let mut walked = vec![at];
    while same_name("msedgewebview2", &name) {
        let parent = parent_of(at)?;
        if walked.contains(&parent) || started(parent)? > started(at)? {
            return None;
        }
        walked.push(parent);
        at = parent;
        name = name_of(at)?;
    }
    Some((at, name))
}

/// Each running process's parent, from one snapshot; empty when Windows gives none.
fn parents_now() -> HashMap<u32, u32> {
    let mut parents = HashMap::new();
    // SAFETY: the snapshot is closed before returning; each entry is written by Windows into a struct of its own size.
    unsafe {
        let Ok(snapshot) = CreateToolhelp32Snapshot(TH32CS_SNAPPROCESS, 0) else {
            return parents;
        };
        let mut entry = PROCESSENTRY32W {
            dwSize: std::mem::size_of::<PROCESSENTRY32W>() as u32,
            ..Default::default()
        };
        let mut more = Process32FirstW(snapshot, &mut entry).is_ok();
        while more {
            parents.insert(entry.th32ProcessID, entry.th32ParentProcessID);
            more = Process32NextW(snapshot, &mut entry).is_ok();
        }
        let _ = CloseHandle(snapshot);
    }
    parents
}

/// When a process started, in 100 ns steps since 1601; `None` when Windows does not give it.
fn started(pid: u32) -> Option<u64> {
    // SAFETY: the handle is closed before returning; the times are written into this function's own values.
    unsafe {
        let process = OpenProcess(PROCESS_QUERY_LIMITED_INFORMATION, false, pid).ok()?;
        let (mut created, mut exited, mut kernel, mut user) = Default::default();
        let read = GetProcessTimes(process, &mut created, &mut exited, &mut kernel, &mut user);
        let _ = CloseHandle(process);
        read.ok()?;
        let FILETIME {
            dwLowDateTime: low,
            dwHighDateTime: high,
        } = created;
        Some(u64::from(high) << 32 | u64::from(low))
    }
}

/// A process's executable name without `.exe`; `None` when Windows does not give it, as for a protected process.
pub fn process_name(pid: u32) -> Option<String> {
    // SAFETY: the handle is closed before returning; the buffer outlives the call, which writes at most its length.
    unsafe {
        let process = OpenProcess(PROCESS_QUERY_LIMITED_INFORMATION, false, pid).ok()?;
        let mut buffer = vec![0u16; 1024];
        let mut length = buffer.len() as u32;
        let read = QueryFullProcessImageNameW(
            process,
            PROCESS_NAME_WIN32,
            PWSTR(buffer.as_mut_ptr()),
            &mut length,
        );
        let _ = CloseHandle(process);
        read.ok()?;
        let path = String::from_utf16_lossy(&buffer[..length as usize]);
        Path::new(&path)
            .file_stem()
            .map(|stem| stem.to_string_lossy().into_owned())
    }
}

/// Keeps the process's multithreaded apartment for as long as the watch.
struct Mta(CO_MTA_USAGE_COOKIE);

impl Drop for Mta {
    fn drop(&mut self) {
        // SAFETY: the cookie came from `CoIncrementMTAUsage` and is given back once.
        let _ = unsafe { CoDecrementMTAUsage(self.0) };
    }
}

#[implement(IMMNotificationClient)]
struct Devices {
    waker: Waker,
}

// Windows calls these on a thread of its own; each only calls the waker.
impl IMMNotificationClient_Impl for Devices_Impl {
    /// Every active capture device is watched, whichever is the default.
    fn OnDefaultDeviceChanged(&self, _: EDataFlow, _: ERole, _: &PCWSTR) -> Result<()> {
        Ok(())
    }

    fn OnDeviceStateChanged(&self, _: &PCWSTR, _: DEVICE_STATE) -> Result<()> {
        (self.waker)();
        Ok(())
    }

    fn OnDeviceAdded(&self, _: &PCWSTR) -> Result<()> {
        (self.waker)();
        Ok(())
    }

    fn OnDeviceRemoved(&self, _: &PCWSTR) -> Result<()> {
        (self.waker)();
        Ok(())
    }

    fn OnPropertyValueChanged(&self, _: &PCWSTR, _: &PROPERTYKEY) -> Result<()> {
        Ok(())
    }
}

#[implement(IAudioSessionNotification)]
struct Made {
    waker: Waker,
    made: Arc<Mutex<Vec<IAudioSessionControl>>>,
}

impl IAudioSessionNotification_Impl for Made_Impl {
    /// Keeps the new session before the reference Windows lent goes, then wakes the owner.
    fn OnSessionCreated(&self, session: Ref<IAudioSessionControl>) -> Result<()> {
        if let Some(session) = session.as_ref() {
            self.made.lock().unwrap().push(session.clone());
        }
        (self.waker)();
        Ok(())
    }
}

#[implement(IAudioSessionEvents)]
struct States {
    waker: Waker,
}

/// Only a session's state and its end say whether it holds the microphone.
impl IAudioSessionEvents_Impl for States_Impl {
    fn OnDisplayNameChanged(&self, _: &PCWSTR, _: *const GUID) -> Result<()> {
        Ok(())
    }

    fn OnIconPathChanged(&self, _: &PCWSTR, _: *const GUID) -> Result<()> {
        Ok(())
    }

    fn OnSimpleVolumeChanged(&self, _: f32, _: BOOL, _: *const GUID) -> Result<()> {
        Ok(())
    }

    fn OnChannelVolumeChanged(&self, _: u32, _: *const f32, _: u32, _: *const GUID) -> Result<()> {
        Ok(())
    }

    fn OnGroupingParamChanged(&self, _: *const GUID, _: *const GUID) -> Result<()> {
        Ok(())
    }

    fn OnStateChanged(&self, _: AudioSessionState) -> Result<()> {
        (self.waker)();
        Ok(())
    }

    fn OnSessionDisconnected(&self, _: AudioSessionDisconnectReason) -> Result<()> {
        (self.waker)();
        Ok(())
    }
}

#[cfg(test)]
mod tests {
    use super::{
        DeviceRead, Devices, Holding, LastRead, Made, SessionWatch, States, Waker, host,
        parents_now, process_name, started,
    };
    use std::sync::Arc;
    use std::sync::atomic::{AtomicUsize, Ordering};
    use std::time::{Duration, Instant};
    use windows::Win32::Foundation::PROPERTYKEY;
    use windows::Win32::Media::Audio::{
        AudioSessionStateActive, AudioSessionStateInactive, DEVICE_STATE_ACTIVE,
        DisconnectReasonDeviceRemoval, IAudioSessionEvents, IAudioSessionNotification,
        IMMNotificationClient, eCapture, eConsole,
    };
    use windows::core::PCWSTR;

    fn counter() -> (Arc<AtomicUsize>, Waker) {
        let count = Arc::new(AtomicUsize::new(0));
        let woken = Arc::clone(&count);
        (
            count,
            Arc::new(move || {
                woken.fetch_add(1, Ordering::SeqCst);
            }),
        )
    }

    // spec: detection R7
    #[test]
    fn only_a_change_that_can_move_a_capture_session_wakes_the_watch() {
        let (count, waker) = counter();
        let devices: IMMNotificationClient = Devices {
            waker: Arc::clone(&waker),
        }
        .into();
        let made: IAudioSessionNotification = Made {
            waker: Arc::clone(&waker),
            made: Arc::default(),
        }
        .into();
        let states: IAudioSessionEvents = States { waker }.into();
        let id = PCWSTR::null();
        let key = PROPERTYKEY::default();
        // SAFETY: the clients are this test's own objects; no pointer they get is read.
        unsafe {
            devices
                .OnDefaultDeviceChanged(eCapture, eConsole, id)
                .unwrap();
            devices.OnPropertyValueChanged(id, key).unwrap();
            states.OnDisplayNameChanged(id, std::ptr::null()).unwrap();
            states.OnIconPathChanged(id, std::ptr::null()).unwrap();
            states
                .OnSimpleVolumeChanged(0.5, false, std::ptr::null())
                .unwrap();
            states
                .OnChannelVolumeChanged(&[], 0, std::ptr::null())
                .unwrap();
            states
                .OnGroupingParamChanged(std::ptr::null(), std::ptr::null())
                .unwrap();
            assert_eq!(
                count.load(Ordering::SeqCst),
                0,
                "nothing that moves no session"
            );
            devices.OnDeviceAdded(id).unwrap();
            devices.OnDeviceRemoved(id).unwrap();
            devices
                .OnDeviceStateChanged(id, DEVICE_STATE_ACTIVE)
                .unwrap();
            made.OnSessionCreated(None).unwrap();
            states.OnStateChanged(AudioSessionStateActive).unwrap();
            states.OnStateChanged(AudioSessionStateInactive).unwrap();
            states
                .OnSessionDisconnected(DisconnectReasonDeviceRemoval)
                .unwrap();
        }
        assert_eq!(count.load(Ordering::SeqCst), 7);
    }

    // spec: detection R1
    #[test]
    fn a_process_is_named_by_its_executable_without_the_extension() {
        let own = std::env::current_exe().unwrap();
        assert_eq!(
            process_name(std::process::id()).as_deref(),
            own.file_stem().and_then(|stem| stem.to_str())
        );
        // The System process: Windows gives no name to a process it protects.
        assert_eq!(process_name(4), None);
    }

    // spec: detection R1 R2
    #[test]
    fn a_device_windows_does_not_answer_for_keeps_its_last_names_for_a_while() {
        let read = |id: &str, names: &[&str], whole| DeviceRead {
            id: id.into(),
            names: names.iter().map(|name| name.to_string()).collect(),
            whole,
        };
        let holding = |names: &[&str], stale| Holding {
            names: names.iter().map(|name| name.to_string()).collect(),
            stale,
        };
        let (start, keep) = (Instant::now(), Duration::from_secs(300));
        let at = |s| start + Duration::from_secs(s);
        let mut last = LastRead::default();
        // Never read whole: nothing to keep.
        let first = last.take(vec![read("usb", &[], false)], at(0), keep);
        assert_eq!(first, holding(&[], false));
        let call = last.take(
            vec![read("usb", &["zoom"], true), read("web", &[], true)],
            at(1),
            keep,
        );
        assert_eq!(call, holding(&["zoom"], false));
        // Hours later both the read and the one that confirms it fail: Zoom still holds it.
        for s in [9_000, 9_020, 9_299] {
            let failed = vec![read("usb", &[], false), read("web", &[], true)];
            assert_eq!(last.take(failed, at(s), keep), holding(&["zoom"], true));
        }
        // Not for ever.
        let failed = last.take(vec![read("usb", &[], false)], at(9_300), keep);
        assert_eq!(failed, holding(&[], false));
        // An app seen on it now is read again however long Windows has failed, as nothing may tell of its end.
        let seen = last.take(vec![read("usb", &["zoom"], false)], at(9_301), keep);
        assert_eq!(seen, holding(&["zoom"], true));
        // A whole read is what it says, and a device gone is forgotten.
        last.take(vec![read("usb", &["zoom"], true)], at(9_400), keep);
        assert_eq!(
            last.take(vec![read("usb", &[], true)], at(9_401), keep),
            holding(&[], false)
        );
        last.take(vec![read("usb", &["zoom"], true)], at(9_402), keep);
        assert_eq!(last.take(Vec::new(), at(9_403), keep), holding(&[], false));
        assert_eq!(
            last.take(vec![read("usb", &[], false)], at(9_404), keep),
            holding(&[], false)
        );
    }

    // spec: detection R1 R7
    #[test]
    fn the_watch_reads_the_capture_sessions_and_never_names_its_own_process() {
        let (_, waker) = counter();
        let mut watch = SessionWatch::start(waker).unwrap();
        let own = std::env::current_exe().unwrap();
        let own = own.file_stem().unwrap().to_string_lossy().into_owned();
        // Twice: the second read unregisters what the first registered.
        for _ in 0..2 {
            let names = watch.holding().unwrap().names;
            assert!(!names.contains(&own), "{names:?}");
        }
    }

    /// The child of the hardware test below: opens the default microphone for a few seconds, and nothing else.
    #[test]
    #[ignore = "a child process of the_watch_wakes_when_another_process_opens_and_lets_go_of_the_microphone"]
    fn hold_the_microphone() {
        if std::env::var_os("DELIA_HOLD_MICROPHONE").is_none() {
            return;
        }
        use cpal::traits::{DeviceTrait, HostTrait, StreamTrait};
        let device = cpal::default_host().default_input_device().unwrap();
        let config = device.default_input_config().unwrap();
        let stream = device
            .build_input_stream(
                config.config(),
                |_: &[f32], _: &cpal::InputCallbackInfo| {},
                |_| {},
                None,
            )
            .unwrap();
        stream.play().unwrap();
        std::thread::sleep(Duration::from_secs(4));
    }

    // spec: detection R1 R7
    #[test]
    #[ignore = "hardware: opens the default microphone in a child process; set DELIA_HW_TESTS=1"]
    fn the_watch_wakes_when_another_process_opens_and_lets_go_of_the_microphone() {
        if std::env::var_os("DELIA_HW_TESTS").is_none() {
            return;
        }
        let (count, waker) = counter();
        let mut watch = SessionWatch::start(waker).unwrap();
        let exe = std::env::current_exe().unwrap();
        let name = exe.file_stem().unwrap().to_string_lossy().into_owned();
        assert!(!watch.holding().unwrap().names.contains(&name));
        let kept = watch.made.lock().unwrap().len();
        let before = count.load(Ordering::SeqCst);
        let mut child = std::process::Command::new(&exe)
            .args([
                "--exact",
                "sessions::tests::hold_the_microphone",
                "--ignored",
            ])
            .env("DELIA_HOLD_MICROPHONE", "1")
            .stdout(std::process::Stdio::null())
            .spawn()
            .unwrap();
        // The child's own process holds the microphone: it is named, as another process.
        let started = Instant::now();
        let mut seen = None;
        while started.elapsed() < Duration::from_secs(10) {
            if count.load(Ordering::SeqCst) != before
                && watch.holding().unwrap().names.contains(&name)
            {
                seen = Some(started.elapsed());
                break;
            }
            std::thread::sleep(Duration::from_millis(50));
        }
        let seen = seen.expect("the child's capture session woke the watch and was read");
        assert!(
            watch.made.lock().unwrap().len() > kept,
            "the session Windows reported made is kept"
        );
        println!("named {} ms after the child started", seen.as_millis());
        let woken = count.load(Ordering::SeqCst);
        assert!(child.wait().unwrap().success());
        let ended = Instant::now();
        let mut gone = None;
        while ended.elapsed() < Duration::from_secs(5) {
            if count.load(Ordering::SeqCst) != woken
                && !watch.holding().unwrap().names.contains(&name)
            {
                gone = Some(ended.elapsed());
                break;
            }
            std::thread::sleep(Duration::from_millis(50));
        }
        let gone = gone.expect("the end of the child's session woke the watch");
        println!("let go {} ms after the child ended", gone.as_millis());
    }

    // spec: detection R1
    #[test]
    fn a_running_processs_parent_and_start_are_read() {
        let own = std::process::id();
        let parents = parents_now();
        let parent = parents[&own];
        // The test runner that started this process is still running, and started before it.
        assert!(started(parent).unwrap() <= started(own).unwrap());
        let found = host(own, process_name, |p| parents.get(&p).copied(), started);
        assert_eq!(found.map(|(pid, _)| pid), Some(own));
        assert_eq!(started(0), None);
    }

    // spec: detection R1
    #[test]
    fn a_webview2_session_is_named_after_the_program_that_started_its_webview2() {
        // pid: (name, parent, started)
        let tree = |pid: u32| match pid {
            10 => Some(("WhatsApp.Root", 1, 100)),
            20 => Some(("msedgewebview2", 10, 200)),
            30 => Some(("msedgewebview2", 20, 300)),
            40 => Some(("msedgewebview2", 50, 400)),
            50 => Some(("explorer", 1, 900)),
            60 => Some(("msedgewebview2", 61, 600)),
            61 => Some(("msedgewebview2", 60, 600)),
            70 => Some(("Zoom", 1, 700)),
            80 => Some(("msedgewebview2", 99, 800)),
            _ => None,
        };
        let find = |pid| {
            host(
                pid,
                |p| tree(p).map(|(name, ..)| name.to_string()),
                |p| tree(p).map(|(_, parent, _)| parent),
                |p| tree(p).map(|(.., started)| started),
            )
        };
        // The audio service's process, a child of WebView2's browser process, a child of the app.
        assert_eq!(find(30), Some((10, "WhatsApp.Root".to_string())));
        assert_eq!(
            find(70),
            Some((70, "Zoom".to_string())),
            "any other process is itself"
        );
        // A parent started after its child has an id Windows gave again, once the WebView2's program had ended.
        assert_eq!(find(40), None);
        assert_eq!(find(60), None, "a loop of ids names no one");
        assert_eq!(find(80), None, "a parent gone names no one");
        assert_eq!(find(99), None);
    }
}
