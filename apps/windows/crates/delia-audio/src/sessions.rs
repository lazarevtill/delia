// Spec: docs/specs/detection.md
//! R1, R7: which other processes hold the microphone now, the processes with an active capture session on an active
//! capture device, and Windows' notifications when that may have changed: a capture device added, removed or changing
//! state, a capture session made, and a capture session's state. Notifications queue new references and wake the
//! owner, which reads the sessions again and registers for every session's notifications anew. A session Windows
//! reports made is kept by the watch until it expires, as an enumeration may miss it once the notification's
//! reference is released (`IAudioSessionEnumerator`'s remarks).

use delia_core::detection::same_name;
use delia_core::log::log;
use std::cell::OnceCell;
use std::collections::{BTreeMap, HashMap, HashSet};
use std::path::Path;
use std::sync::{Arc, Mutex, mpsc};
use std::time::{Duration, Instant};
use windows::Win32::Foundation::{CloseHandle, FILETIME, PROPERTYKEY};
use windows::Win32::Media::Audio::{
    AUDCLNT_E_DEVICE_INVALIDATED, AUDCLNT_E_SERVICE_NOT_RUNNING, AudioSessionDisconnectReason,
    AudioSessionState, AudioSessionStateActive, AudioSessionStateExpired, DEVICE_STATE,
    DEVICE_STATE_ACTIVE, EDataFlow, ERole, IAudioSessionControl, IAudioSessionControl2,
    IAudioSessionEvents, IAudioSessionEvents_Impl, IAudioSessionManager2,
    IAudioSessionNotification, IAudioSessionNotification_Impl, IMMDeviceEnumerator,
    IMMNotificationClient, IMMNotificationClient_Impl, MMDeviceEnumerator, eCapture,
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
use windows::core::{
    AgileReference, BOOL, GUID, IUnknown, Interface, PCWSTR, PWSTR, Ref, Result, implement,
};

/// Called on a thread of Windows' own when the capture sessions may have changed.
pub type Waker = Arc<dyn Fn() + Send + Sync>;

/// Only an agile reference or its error code crosses from the callback to the owner.
type CreatedSession =
    std::result::Result<AgileReference<IAudioSessionControl>, windows::core::HRESULT>;

/// What is known after subscribing and reading one session.
#[derive(Clone, Default)]
struct SessionRead {
    name: Option<String>,
    /// An active session cannot tell us when it ends.
    untold: bool,
}

/// A session can appear both in enumeration and in a callback, sometimes through
/// different controls. IDs are in-memory only. Keep the canonical COM identity
/// when an older or disconnecting control has no instance ID.
#[derive(Clone)]
enum SessionKey {
    Instance(Vec<u16>),
    Control(IUnknown),
}

impl SessionKey {
    fn of(session: &IAudioSessionControl) -> Result<Self> {
        // SAFETY: Windows owns the session. The returned ID belongs to us until CoTaskMemFree.
        unsafe {
            if let Ok(id) = session
                .cast::<IAudioSessionControl2>()
                .and_then(|control| control.GetSessionInstanceIdentifier())
                && !id.is_null()
            {
                let value = id.as_wide().to_vec();
                CoTaskMemFree(Some(id.0.cast()));
                if !value.is_empty() {
                    return Ok(Self::Instance(value));
                }
            }
        }
        session.cast().map(Self::Control)
    }

    fn same(&self, other: &Self) -> bool {
        match (self, other) {
            (Self::Instance(a), Self::Instance(b)) => a == b,
            (Self::Control(a), Self::Control(b)) => a.as_raw() == b.as_raw(),
            _ => false,
        }
    }
}

/// Reuse even a failed read, so a duplicate cannot clear a name or revive a dead session.
#[derive(Default)]
struct SessionPass(Vec<(SessionKey, Result<Option<SessionRead>>)>);

impl SessionPass {
    fn get(&self, key: &SessionKey) -> Option<&Result<Option<SessionRead>>> {
        self.0
            .iter()
            .find(|(seen, _)| seen.same(key))
            .map(|(_, read)| read)
    }

    fn read(
        &mut self,
        key: SessionKey,
        inspect: impl FnOnce() -> Result<Option<SessionRead>>,
    ) -> Result<Option<SessionRead>> {
        if let Some(read) = self.get(&key) {
            return read.clone();
        }
        let read = inspect();
        self.0.push((key, read.clone()));
        read
    }
}

fn disconnected(error: &windows::core::Error) -> bool {
    matches!(
        error.code(),
        AUDCLNT_E_DEVICE_INVALIDATED | AUDCLNT_E_SERVICE_NOT_RUNNING
    )
}

/// Windows may miss a new session at enumeration. Keep its reference across short read failures.
struct ReportedSession {
    reference: AgileReference<IAudioSessionControl>,
    failing_since: Option<Instant>,
    last: SessionRead,
}

impl ReportedSession {
    fn new(reference: AgileReference<IAudioSessionControl>) -> Self {
        Self {
            reference,
            failing_since: None,
            last: SessionRead::default(),
        }
    }

    /// Only the failing session keeps its old name. A successful inactive read clears it.
    fn read(
        &mut self,
        now: Instant,
        keep: Duration,
        inspect: impl FnOnce(IAudioSessionControl) -> Result<Option<SessionRead>>,
    ) -> Result<bool> {
        match self.reference.resolve().and_then(inspect) {
            Ok(None) => Ok(false),
            Ok(Some(read)) => {
                self.failing_since = None;
                self.last = read;
                Ok(true)
            }
            Err(error) if disconnected(&error) => Ok(false),
            Err(error) => {
                let since = self.failing_since.get_or_insert_with(|| {
                    log(
                        "meeting detection could not read a new session",
                        &[("hresult", &(error.code().0 as u32))],
                    );
                    now
                });
                if now.duration_since(*since) < keep {
                    Err(error)
                } else {
                    Ok(false)
                }
            }
        }
    }
}

/// Return whether a transient failure needs another read before trusting an empty list.
fn refresh_reported(
    sessions: &mut Vec<ReportedSession>,
    now: Instant,
    keep: Duration,
    mut inspect: impl FnMut(IAudioSessionControl) -> Result<Option<SessionRead>>,
) -> bool {
    let mut retry = false;
    sessions.retain_mut(|session| {
        session.read(now, keep, &mut inspect).unwrap_or_else(|_| {
            retry = true;
            true
        })
    });
    retry
}

/// The admission worker needs the same controls, but only its own fresh readings.
fn fresh_sessions(
    sessions: &[ReportedSession],
    active: &[IAudioSessionControl],
) -> impl FnOnce() -> Result<Vec<ReportedSession>> + Send + use<> {
    let references: Result<Vec<_>> = sessions
        .iter()
        .map(|session| Ok(session.reference.clone()))
        .chain(active.iter().map(AgileReference::new))
        .collect();
    move || Ok(references?.into_iter().map(ReportedSession::new).collect())
}

/// A failed subscription on an inactive session would lose the next activation. Give
/// Windows time to recover, then wait for a real notification from another source.
#[derive(Default)]
struct SubscriptionRetry(Option<Instant>);

impl SubscriptionRetry {
    fn again(&mut self, missing: bool, now: Instant, keep: Duration) -> bool {
        if !missing {
            self.0 = None;
            return false;
        }
        now.duration_since(*self.0.get_or_insert(now)) < keep
    }
}

/// Each missing subscription gets its own deadline. Sessions for which Windows
/// provides no stable ID share one bound so changing COM wrappers cannot keep us awake.
#[derive(Default)]
struct MissingSubscriptions(HashMap<Option<Vec<u16>>, Instant>);

impl MissingSubscriptions {
    fn retry(
        &mut self,
        missing: impl IntoIterator<Item = Option<Vec<u16>>>,
        now: Instant,
        keep: Duration,
    ) -> bool {
        let mut previous = std::mem::take(&mut self.0);
        for id in missing {
            let since = previous.remove(&id).unwrap_or(now);
            self.0.entry(id).or_insert(since);
        }
        self.0
            .values()
            .any(|since| now.duration_since(*since) < keep)
    }
}

/// Losing endpoint enumeration briefly should not look like every app let go.
#[derive(Default)]
struct EnumerationRecovery {
    names: Vec<String>,
    failing: SubscriptionRetry,
}

impl EnumerationRecovery {
    fn finish(&mut self, read: Result<Holding>, now: Instant, keep: Duration) -> Result<Holding> {
        match read {
            Ok(holding) => {
                self.names.clone_from(&holding.names);
                self.failing = SubscriptionRetry::default();
                Ok(holding)
            }
            Err(_) if self.failing.again(true, now, keep) => Ok(Holding {
                names: self.names.clone(),
                stale: true,
                whole: false,
            }),
            Err(error) => Err(error),
        }
    }
}

/// What `SessionWatch::holding` read. Stale means the owner must read again
/// even without a notification, including while a subscription is being retried.
#[derive(Debug, Default, PartialEq, Eq)]
pub struct Holding {
    pub names: Vec<String>,
    pub stale: bool,
    /// Every enumerated device/session was read; unlike stale, false even when an unanswered device has no cached names.
    pub whole: bool,
}

type ActiveNames = Vec<(SessionKey, String)>;

/// One read of an active capture device.
struct DeviceRead {
    id: String,
    names: ActiveNames,
    whole: bool,
}

struct RememberedName {
    key: SessionKey,
    name: String,
    failing: Option<Instant>,
}

#[derive(Default)]
struct DeviceHistory {
    names: Vec<RememberedName>,
    failing: Option<Instant>,
}

/// Last names and independent failure windows for each device and each active session.
#[derive(Default)]
struct LastRead(HashMap<String, DeviceHistory>);

impl LastRead {
    /// A failed Item or GetId may stand for any previously active endpoint missing from the list.
    fn include_unidentified(&self, reads: &mut Vec<DeviceRead>, inactive: impl Fn(&str) -> bool) {
        for id in self.0.keys() {
            if !reads.iter().any(|read| read.id == *id) && !inactive(id) {
                reads.push(DeviceRead {
                    id: id.clone(),
                    names: vec![],
                    whole: false,
                });
            }
        }
    }

    /// A known end wins over the fallback for an unrelated error on the same device.
    fn forget_ended(&mut self, pass: &SessionPass) {
        for device in self.0.values_mut() {
            device
                .names
                .retain(|previous| match pass.get(&previous.key) {
                    Some(Ok(read)) => read.as_ref().is_some_and(|read| read.name.is_some()),
                    Some(Err(error)) => !disconnected(error),
                    None => true,
                });
        }
    }

    fn needs_retry(&self, now: Instant, keep: Duration) -> bool {
        self.0.values().any(|device| {
            device
                .failing
                .is_some_and(|since| now.duration_since(since) < keep)
        })
    }

    /// R1: an unplugged device is forgotten. A partial read remembers each session
    /// from its own first missed read, even when a sibling has failed for much longer.
    fn take(&mut self, reads: Vec<DeviceRead>, now: Instant, keep: Duration) -> Holding {
        let mut before = std::mem::take(&mut self.0);
        let mut holding = Holding {
            whole: true,
            ..Holding::default()
        };
        for read in reads {
            let mut next = DeviceHistory::default();
            if !read.whole {
                holding.whole = false;
                next = before.remove(&read.id).unwrap_or_default();
                next.failing.get_or_insert(now);
                next.names.retain_mut(|old| {
                    !read.names.iter().any(|(key, _)| key.same(&old.key))
                        && now.duration_since(*old.failing.get_or_insert(now)) < keep
                });
                holding.stale |= !next.names.is_empty() || !read.names.is_empty();
            }
            next.names
                .extend(read.names.into_iter().map(|(key, name)| RememberedName {
                    key,
                    name,
                    failing: None,
                }));
            holding
                .names
                .extend(next.names.iter().map(|entry| entry.name.clone()));
            self.0.insert(read.id, next);
        }
        holding
    }

    /// Whether the last `take`, at `now`, added names of an earlier read.
    fn keeps(&self, now: Instant, keep: Duration) -> bool {
        self.0.values().any(|device| {
            device.names.iter().any(|entry| {
                entry
                    .failing
                    .is_some_and(|since| now.duration_since(since) < keep)
            })
        })
    }
}

/// R3: the devices Windows answered whole for since Delia started, each with since when it no longer does; shared by
/// every watch, as a new one has read nothing yet.
static ANSWERED: Mutex<Answered> = Mutex::new(Answered(BTreeMap::new()));

struct Answered(BTreeMap<String, Option<Instant>>);

impl Answered {
    /// Whether the read of device `id` at `now`, `whole` or not, holds back no offer: one Windows never answered for,
    /// or no longer for `keep`, says nothing about the others, so a broken device never turns detection off.
    fn settles(&mut self, id: &str, whole: bool, now: Instant, keep: Duration) -> bool {
        if whole {
            self.0.insert(id.to_string(), None);
            return true;
        }
        self.0.get_mut(id).is_none_or(|failing| {
            now.saturating_duration_since(*failing.get_or_insert(now)) >= keep
        })
    }

    /// The same for a device that did not even tell its id, beside the devices `read`: it holds back offers only as
    /// one that answered before and is not among them, which it may be.
    fn settles_unnamed(&mut self, read: &[DeviceRead], now: Instant, keep: Duration) -> bool {
        let missing: Vec<String> = self
            .0
            .keys()
            .filter(|&id| !id.is_empty() && read.iter().all(|read| read.id != *id))
            .cloned()
            .collect();
        // Each one's time runs from here, so all are asked.
        let holding = missing
            .iter()
            .filter(|id| !self.settles(id, false, now, keep));
        holding.count() == 0
    }
}

/// The owner creates, uses and drops this watch on one thread. Only CreatedSession crosses threads.
pub struct SessionWatch {
    enumerator: IMMDeviceEnumerator,
    devices: IMMNotificationClient,
    waker: Waker,
    /// Each active capture device's session manager, with the client it calls when a session is made.
    managers: Vec<(IAudioSessionManager2, IAudioSessionNotification)>,
    /// Each capture session read last, with the client it calls when its state changes.
    sessions: Vec<(IAudioSessionControl, IAudioSessionEvents)>,
    send: mpsc::Sender<CreatedSession>,
    receive: mpsc::Receiver<CreatedSession>,
    /// Active controls the next admission worker must also check.
    active: Vec<IAudioSessionControl>,
    /// Only the owner touches the resolved sessions, kept until they expire.
    made: Vec<ReportedSession>,
    subscriptions: MissingSubscriptions,
    unnamed: SubscriptionRetry,
    enumeration: EnumerationRecovery,
    last: LastRead,
    settled: bool,
    /// Last, so it drops after everything that lives in the apartment.
    _mta: Mta,
}

impl SessionWatch {
    /// Carry only agile references into a new watch on the admission worker.
    pub fn carry_reported(&self) -> impl FnOnce(&mut Self) -> Result<()> + Send + use<> {
        let fresh = fresh_sessions(&self.made, &self.active);
        move |other| {
            other.made.extend(fresh()?);
            Ok(())
        }
    }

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
            let (send, receive) = mpsc::channel();
            Ok(SessionWatch {
                enumerator,
                devices,
                waker,
                managers: Vec::new(),
                sessions: Vec::new(),
                send,
                receive,
                made: Vec::new(),
                active: Vec::new(),
                subscriptions: MissingSubscriptions::default(),
                unnamed: SubscriptionRetry::default(),
                enumeration: EnumerationRecovery::default(),
                last: LastRead::default(),
                settled: false,
                _mta: mta,
            })
        }
    }

    /// The executable names, without `.exe`, of the other processes with an active capture session on an active
    /// capture device, each once. Every device's and session's notification is registered anew first, so a change
    /// after the read always calls the waker. A device Windows could not be asked about whole keeps the names of its
    /// last whole read (`LastRead`), so a read that failed is never a let-go; one no longer active is left out.
    pub fn holding(&mut self) -> Result<Holding> {
        self.settled = false;
        let keep = Duration::from_secs(crate::config().sessions_unread_seconds);
        let current = self.read_current(keep);
        self.enumeration.finish(current, Instant::now(), keep)
    }

    fn read_current(&mut self, keep: Duration) -> Result<Holding> {
        self.release();
        // Each active device: its endpoint id, the names read and whether every question about it was answered.
        let mut reads: Vec<DeviceRead> = Vec::new();
        let mut unnamed = false;
        // Each session found, with its device's place in `reads`.
        let mut found: Vec<(IAudioSessionControl, usize)> = Vec::new();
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
                    unnamed = true;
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
                    send: self.send.clone(),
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
                        Ok(session) => found.push((session, at)),
                        Err(_) => reads[at].whole = false,
                    }
                }
            }
        }
        if unnamed {
            self.last.include_unidentified(&mut reads, |id| {
                let id: Vec<_> = id.encode_utf16().chain([0]).collect();
                // SAFETY: the endpoint ID stays NUL-terminated throughout this apartment's lookup.
                unsafe {
                    match self
                        .enumerator
                        .GetDevice(PCWSTR(id.as_ptr()))
                        .and_then(|device| device.GetState())
                    {
                        Ok(state) => state != DEVICE_STATE_ACTIVE,
                        Err(error) => {
                            error.code() == windows::Win32::Foundation::ERROR_NOT_FOUND.to_hresult()
                        }
                    }
                }
            });
        }
        // The sessions reported made, which the enumeration may have missed; an expired one goes.
        let mut retry = false;
        for created in self.receive.try_iter() {
            match created {
                Ok(reference) => self.made.push(ReportedSession::new(reference)),
                Err(code) => {
                    // Without a reference, ask for a fresh enumeration before trusting an empty read.
                    log(
                        "meeting detection could not keep a new session",
                        &[("hresult", &(code.0 as u32))],
                    );
                    retry = true;
                }
            }
        }
        let own = std::process::id();
        let mut pass = SessionPass::default();
        let mut missing = Vec::new();
        // Read once, and only when a WebView2 process holds the microphone.
        let parents = OnceCell::new();
        let mut inspect = |key: SessionKey, session: IAudioSessionControl| {
            pass.read(key.clone(), || {
                let events: IAudioSessionEvents = States {
                    waker: Arc::clone(&self.waker),
                }
                .into();
                // SAFETY: COM calls on a session of this apartment. Keep every registered client.
                unsafe {
                    let told = session.RegisterAudioSessionNotification(&events).is_ok();
                    if told {
                        self.sessions.push((session.clone(), events));
                    }
                    // Read after registration to cover changes during registration.
                    let state = session.GetState()?;
                    if state == AudioSessionStateExpired {
                        return Ok(None);
                    }
                    if state != AudioSessionStateActive {
                        if !told {
                            missing.push(match key {
                                SessionKey::Instance(id) => Some(id),
                                SessionKey::Control(_) => None,
                            });
                        }
                        return Ok(Some(SessionRead::default()));
                    }
                    let pid = session.cast::<IAudioSessionControl2>()?.GetProcessId()?;
                    let parent = |pid| parents.get_or_init(parents_now).get(&pid).copied();
                    let name = if pid == 0 || pid == own {
                        None
                    } else {
                        host(pid, process_name, parent, started)
                            .filter(|(pid, _)| *pid != own)
                            .map(|(_, name)| name)
                    };
                    if name.is_some() {
                        self.active.push(session);
                    }
                    Ok(Some(SessionRead {
                        name,
                        untold: !told,
                    }))
                }
            })
        };
        for (session, at) in found {
            let Ok(key) = SessionKey::of(&session) else {
                reads[at].whole = false;
                continue;
            };
            match inspect(key.clone(), session) {
                Ok(Some(read)) => {
                    reads[at].whole &= !read.untold;
                    if let Some(name) = read.name {
                        reads[at].names.push((key, name));
                    }
                }
                Ok(None) => {}
                Err(_) => reads[at].whole = false,
            }
        }
        retry |= refresh_reported(&mut self.made, Instant::now(), keep, |session| {
            inspect(SessionKey::of(&session)?, session)
        });
        let made_untold = self
            .made
            .iter()
            .any(|session| session.last.untold && session.last.name.is_some());
        let now = Instant::now();
        {
            let mut answered = ANSWERED.lock().unwrap();
            self.settled = answered.settles("", !retry && !made_untold, now, keep) && !retry;
            self.settled &= !unnamed || answered.settles_unnamed(&reads, now, keep);
            for read in &reads {
                self.settled &= answered.settles(&read.id, read.whole, now, keep);
            }
        }
        for (key, result) in &pass.0 {
            if let Err(error) = result
                && !disconnected(error)
            {
                missing.push(match key {
                    SessionKey::Instance(id) => Some(id.clone()),
                    SessionKey::Control(_) => None,
                });
            }
        }
        self.last.forget_ended(&pass);
        let mut holding = self.last.take(reads, now, keep);
        self.settled &= !self.last.keeps(now, keep);
        holding.names.extend(
            self.made
                .iter()
                .filter_map(|session| session.last.name.clone()),
        );
        holding.stale |= made_untold || retry;
        holding.stale |= self.last.needs_retry(now, keep);
        holding.stale |= self.unnamed.again(unnamed, now, keep);
        holding.stale |= self.subscriptions.retry(missing, now, keep);
        holding.whole &= !retry && !unnamed && !made_untold;
        let mut seen = HashSet::new();
        holding.names.retain(|name| seen.insert(name.clone()));
        Ok(holding)
    }

    /// R3: whether the last `holding` may bring an offer though a device did not answer whole: its names were all read
    /// then, and only devices Windows has not answered for lately are missing.
    pub fn settled(&self) -> bool {
        self.settled
    }

    /// Unregisters every session's and manager's client.
    fn release(&mut self) {
        self.active.clear();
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
    send: mpsc::Sender<CreatedSession>,
}

impl IAudioSessionNotification_Impl for Made_Impl {
    /// Keeps the new session before the reference Windows lent goes, then wakes the owner.
    fn OnSessionCreated(&self, session: Ref<IAudioSessionControl>) -> Result<()> {
        if let Some(session) = session.as_ref() {
            let _ = self
                .send
                .send(AgileReference::new(session).map_err(|error| error.code()));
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
        Answered, DeviceRead, Devices, Holding, LastRead, Made, SessionWatch, States, Waker, host,
        parents_now, process_name, started,
    };
    use std::collections::BTreeMap;
    use std::sync::Arc;
    use std::sync::atomic::{AtomicI32, AtomicUsize, Ordering};
    use std::time::{Duration, Instant};
    use windows::Win32::Foundation::{E_FAIL, PROPERTYKEY};
    use windows::Win32::Media::Audio::{
        AudioSessionState, AudioSessionStateActive, AudioSessionStateExpired,
        AudioSessionStateInactive, DEVICE_STATE_ACTIVE, DisconnectReasonDeviceRemoval,
        IAudioSessionControl, IAudioSessionControl_Impl, IAudioSessionEvents,
        IAudioSessionNotification, IMMNotificationClient, eCapture, eConsole,
    };
    use windows::core::{GUID, PCWSTR, PWSTR, Ref, Result as WinResult, implement};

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

    // A COM object owned by the test. No audio device or system session is opened.
    #[implement(IAudioSessionControl)]
    struct TestSession(Arc<AtomicI32>);

    impl IAudioSessionControl_Impl for TestSession_Impl {
        fn GetState(&self) -> WinResult<AudioSessionState> {
            let state = self.0.load(Ordering::SeqCst);
            if state < 0 {
                Err(windows::core::HRESULT(state).into())
            } else {
                Ok(AudioSessionState(state))
            }
        }

        fn GetDisplayName(&self) -> WinResult<PWSTR> {
            Ok(PWSTR::null())
        }

        fn SetDisplayName(&self, _: &PCWSTR, _: *const GUID) -> WinResult<()> {
            Ok(())
        }

        fn GetIconPath(&self) -> WinResult<PWSTR> {
            Ok(PWSTR::null())
        }

        fn SetIconPath(&self, _: &PCWSTR, _: *const GUID) -> WinResult<()> {
            Ok(())
        }

        fn GetGroupingParam(&self) -> WinResult<GUID> {
            Ok(GUID::zeroed())
        }

        fn SetGroupingParam(&self, _: *const GUID, _: *const GUID) -> WinResult<()> {
            Ok(())
        }

        fn RegisterAudioSessionNotification(&self, _: Ref<IAudioSessionEvents>) -> WinResult<()> {
            Ok(())
        }

        fn UnregisterAudioSessionNotification(&self, _: Ref<IAudioSessionEvents>) -> WinResult<()> {
            Ok(())
        }
    }

    // spec: detection R1, R7
    #[test]
    fn the_owner_can_read_a_new_session_after_the_notification_thread_exits() {
        // SAFETY: keep the implicit multithreaded apartment alive until all references drop.
        let _mta = super::Mta(unsafe { super::CoIncrementMTAUsage() }.unwrap());
        let (send, receive) = std::sync::mpsc::channel();
        let (count, waker) = counter();
        std::thread::spawn(move || {
            let made: IAudioSessionNotification = Made { waker, send }.into();
            let session: IAudioSessionControl =
                TestSession(Arc::new(AtomicI32::new(AudioSessionStateActive.0))).into();
            // SAFETY: the callback and the supplied session are this test's objects.
            unsafe { made.OnSessionCreated(&session) }.unwrap();
        })
        .join()
        .unwrap();
        assert_eq!(count.load(Ordering::SeqCst), 1);
        let session = receive.try_recv().unwrap().unwrap().resolve().unwrap();
        // SAFETY: the test session was resolved on this thread.
        assert_eq!(
            unsafe { session.GetState() }.unwrap(),
            AudioSessionStateActive
        );
    }

    // spec: detection R1, R7
    #[test]
    fn the_fresh_check_reads_the_reported_session_again_on_its_own_thread() {
        // SAFETY: both threads resolve only this test's own session, without any device.
        let _mta = super::Mta(unsafe { super::CoIncrementMTAUsage() }.unwrap());
        let state = Arc::new(AtomicI32::new(AudioSessionStateActive.0));
        let control: IAudioSessionControl = TestSession(state.clone()).into();
        let mut session =
            super::ReportedSession::new(super::AgileReference::new(&control).unwrap());
        session.last.name = Some("old".into());
        let snapshot = super::fresh_sessions(&[session], &[control]);
        state.store(AudioSessionStateInactive.0, Ordering::SeqCst);
        std::thread::spawn(move || {
            let _mta = super::Mta(unsafe { super::CoIncrementMTAUsage() }.unwrap());
            let mut sessions = snapshot().unwrap();
            assert_eq!(sessions.len(), 2);
            let mut session = sessions.pop().unwrap();
            assert!(session.last.name.is_none());
            assert!(
                session
                    .read(Instant::now(), Duration::ZERO, |control| {
                        assert_eq!(unsafe { control.GetState()? }, AudioSessionStateInactive);
                        Ok(Some(super::SessionRead::default()))
                    })
                    .unwrap()
            );
        })
        .join()
        .unwrap();
    }

    // spec: detection R1, R7
    #[test]
    fn a_reported_session_survives_a_short_error_but_not_expiry_or_a_permanent_failure() {
        // SAFETY: the MTA is kept alive until the test's local COM objects drop.
        let _mta = super::Mta(unsafe { super::CoIncrementMTAUsage() }.unwrap());
        let state = Arc::new(AtomicI32::new(E_FAIL.0));
        let session: IAudioSessionControl = TestSession(state.clone()).into();
        let create = || super::ReportedSession::new(super::AgileReference::new(&session).unwrap());
        let now = Instant::now();
        let keep = Duration::from_secs(3);
        let probe = |session: IAudioSessionControl| {
            // SAFETY: the control belongs to this test.
            let current = unsafe { session.GetState()? };
            Ok((current != AudioSessionStateExpired).then(super::SessionRead::default))
        };
        let mut reported = create();
        assert!(reported.read(now, keep, probe).is_err());
        state.store(AudioSessionStateActive.0, Ordering::SeqCst);
        assert!(reported.read(now + keep, keep, probe).unwrap());
        state.store(E_FAIL.0, Ordering::SeqCst);
        assert!(reported.read(now + keep, keep, probe).is_err());
        assert!(!reported.read(now + keep * 2, keep, probe).unwrap());
        state.store(AudioSessionStateExpired.0, Ordering::SeqCst);
        assert!(!create().read(now, keep, probe).unwrap());
        state.store(super::AUDCLNT_E_DEVICE_INVALIDATED.0, Ordering::SeqCst);
        assert!(!create().read(now, keep, probe).unwrap());
    }

    // spec: detection R7
    #[test]
    fn each_failed_subscription_has_its_own_retry_window() {
        let mut missing = super::MissingSubscriptions::default();
        let now = Instant::now();
        let keep = Duration::from_secs(3);
        let a = Some(vec![1]);
        let b = Some(vec![2]);
        assert!(missing.retry([a.clone()], now, keep));
        assert!(!missing.retry([a.clone()], now + keep, keep));
        assert!(missing.retry([a.clone(), b.clone()], now + keep, keep));
        assert!(!missing.retry([a.clone(), b], now + keep * 2, keep));
        assert!(!missing.retry([], now + keep * 2, keep));
        assert!(missing.retry([a], now + keep * 2, keep));
    }

    // spec: detection R1 R3 R7
    #[test]
    fn an_unreadable_new_endpoint_retries_for_a_while_without_vetoing_other_offers() {
        let (now, keep) = (Instant::now(), Duration::from_secs(3));
        let mut last = LastRead::default();
        let read = || DeviceRead {
            id: "usb".into(),
            names: vec![],
            whole: false,
        };
        last.take(vec![read()], now, keep);
        assert!(last.needs_retry(now, keep));
        assert!(!last.keeps(now, keep));
        last.take(vec![read()], now + keep, keep);
        assert!(!last.needs_retry(now + keep, keep));
        last.take(vec![], now + keep, keep);
        last.take(vec![read()], now + keep, keep);
        assert!(last.needs_retry(now + keep, keep));
    }

    // spec: detection R1 R3 R7
    #[test]
    fn a_session_keeps_its_name_if_a_different_failure_used_up_the_devices_window() {
        let (now, keep) = (Instant::now(), Duration::from_secs(3));
        let mut last = LastRead::default();
        let read = |active| DeviceRead {
            id: "usb".into(),
            names: if active {
                vec![(super::SessionKey::Instance(vec![1]), "A".into())]
            } else {
                vec![]
            },
            whole: false,
        };
        last.take(vec![read(true)], now, keep);
        last.take(vec![read(true)], now + keep, keep);
        let failing = now + keep * 2;
        let held = last.take(vec![read(false)], failing, keep);
        assert_eq!(held.names, ["A"]);
        assert!(held.stale && last.keeps(failing, keep));
        assert!(
            last.take(vec![read(false)], failing + keep, keep)
                .names
                .is_empty()
        );
        assert!(!last.keeps(failing + keep, keep));
    }

    // spec: detection R1 R7
    #[test]
    fn an_unnamed_endpoint_may_be_the_previous_one_unless_windows_confirms_removal() {
        let (now, keep) = (Instant::now(), Duration::from_secs(3));
        let mut last = LastRead::default();
        let read = || DeviceRead {
            id: "usb".into(),
            names: vec![(super::SessionKey::Instance(vec![1]), "A".into())],
            whole: true,
        };
        last.take(vec![read()], now, keep);
        let mut missing = vec![];
        last.include_unidentified(&mut missing, |_| false);
        let held = last.take(missing, now, keep);
        assert_eq!(held.names, ["A"]);
        assert!(held.stale && last.keeps(now, keep));
        let mut known = vec![read()];
        last.include_unidentified(&mut known, |_| panic!("already listed"));
        last.take(known, now, keep);
        let mut gone = vec![];
        last.include_unidentified(&mut gone, |id| id == "usb");
        assert!(last.take(gone, now, keep).names.is_empty());
    }

    // spec: detection R1 R3 R7
    #[test]
    fn endpoint_enumeration_failure_cannot_end_a_call_or_grant_an_offer() {
        let (now, keep) = (Instant::now(), Duration::from_secs(3));
        let mut recovery = super::EnumerationRecovery::default();
        let call = Holding {
            names: vec!["app".into()],
            whole: true,
            stale: false,
        };
        recovery.finish(Ok(call), now, keep).unwrap();
        let failure = || Err(E_FAIL.into());
        let held = recovery.finish(failure(), now, keep).unwrap();
        assert_eq!(held.names, ["app"]);
        assert!(held.stale && !held.whole);
        assert!(recovery.finish(failure(), now + keep, keep).is_err());
        recovery
            .finish(Ok(Holding::default()), now + keep, keep)
            .unwrap();
        assert!(
            recovery
                .finish(failure(), now + keep, keep)
                .unwrap()
                .names
                .is_empty()
        );
    }

    // spec: detection R1 R7
    #[test]
    fn a_listed_and_reported_session_shares_a_single_read_even_on_failure_or_expiry() {
        let key = super::SessionKey::Instance(vec![42]);
        let mut pass = super::SessionPass::default();
        assert!(pass.read(key.clone(), || Err(E_FAIL.into())).is_err());
        assert!(pass.read(key.clone(), || panic!("second read")).is_err());
        let mut ended = super::SessionPass::default();
        assert!(ended.read(key.clone(), || Ok(None)).unwrap().is_none());
        assert!(
            ended
                .read(key.clone(), || panic!("second read"))
                .unwrap()
                .is_none()
        );
        let mut last = LastRead::default();
        let (now, keep) = (Instant::now(), Duration::from_secs(3));
        last.take(
            vec![DeviceRead {
                id: "usb".into(),
                names: vec![
                    (key, "A".into()),
                    (super::SessionKey::Instance(vec![1]), "B".into()),
                ],
                whole: true,
            }],
            now,
            keep,
        );
        last.forget_ended(&pass);
        assert_eq!(last.0["usb"].names.len(), 2);
        last.forget_ended(&ended);
        let partial = last.take(
            vec![DeviceRead {
                id: "usb".into(),
                names: vec![],
                whole: false,
            }],
            now,
            keep,
        );
        assert_eq!(partial.names, ["B"]);
    }

    // spec: detection R7
    #[test]
    fn an_inactive_session_without_notifications_gets_a_bounded_retry_after_each_failure() {
        let mut window = super::SubscriptionRetry::default();
        let now = Instant::now();
        let keep = Duration::from_secs(3);
        assert!(!window.again(false, now, keep));
        assert!(window.again(true, now, keep));
        assert!(window.again(true, now + keep / 2, keep));
        assert!(!window.again(true, now + keep, keep));
        assert!(!window.again(true, now + keep * 2, keep));
        assert!(!window.again(false, now + keep * 2, keep));
        assert!(window.again(true, now + keep * 2, keep));
    }

    // spec: detection R1, R7
    #[test]
    fn a_failed_session_read_keeps_only_its_own_name_until_it_recovers_or_expires() {
        // SAFETY: only the test's own COM objects are resolved in this apartment.
        let _mta = super::Mta(unsafe { super::CoIncrementMTAUsage() }.unwrap());
        let session: IAudioSessionControl =
            TestSession(Arc::new(AtomicI32::new(AudioSessionStateActive.0))).into();
        let create = || super::ReportedSession::new(super::AgileReference::new(&session).unwrap());
        let now = Instant::now();
        let keep = Duration::from_secs(3);
        let mut sessions = vec![create(), create()];
        let mut names = ["First", "Second"].into_iter();
        assert!(!super::refresh_reported(&mut sessions, now, keep, |_| {
            Ok(Some(super::SessionRead {
                name: Some(names.next().unwrap().into()),
                untold: false,
            }))
        }));
        let mut results = [Ok(None), Err(E_FAIL.into())].into_iter();
        assert!(super::refresh_reported(&mut sessions, now, keep, |_| {
            results.next().unwrap()
        }));
        assert_eq!(sessions.len(), 1);
        assert_eq!(sessions[0].last.name.as_deref(), Some("Second"));
        assert!(!super::refresh_reported(
            &mut sessions,
            now + keep / 2,
            keep,
            |_| { Ok(Some(super::SessionRead::default())) }
        ));
        assert!(sessions[0].last.name.is_none());
        assert!(super::refresh_reported(
            &mut sessions,
            now + keep,
            keep,
            |_| Err(E_FAIL.into())
        ));
        assert!(!super::refresh_reported(
            &mut sessions,
            now + keep * 2,
            keep,
            |_| Err(E_FAIL.into())
        ));
        assert!(sessions.is_empty());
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
            send: std::sync::mpsc::channel().0,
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
            names: names
                .iter()
                .map(|name| {
                    (
                        super::SessionKey::Instance(name.encode_utf16().collect()),
                        name.to_string(),
                    )
                })
                .collect(),
            whole,
        };
        let holding = |names: &[&str], stale, whole| Holding {
            names: names.iter().map(|name| name.to_string()).collect(),
            stale,
            whole,
        };
        let (start, keep) = (Instant::now(), Duration::from_secs(300));
        let at = |s| start + Duration::from_secs(s);
        let mut last = LastRead::default();
        // Never read whole: nothing to keep.
        let first = last.take(vec![read("usb", &[], false)], at(0), keep);
        assert_eq!(first, holding(&[], false, false));
        let call = last.take(
            vec![read("usb", &["zoom"], true), read("web", &[], true)],
            at(1),
            keep,
        );
        assert_eq!(call, holding(&["zoom"], false, true));
        // Hours later both the read and the one that confirms it fail: Zoom still holds it.
        for s in [9_000, 9_020, 9_299] {
            let failed = vec![read("usb", &[], false), read("web", &[], true)];
            assert_eq!(
                last.take(failed, at(s), keep),
                holding(&["zoom"], true, false)
            );
        }
        // Not for ever.
        let failed = last.take(vec![read("usb", &[], false)], at(9_300), keep);
        assert_eq!(failed, holding(&[], false, false));
        // An app seen on it now is read again however long Windows has failed, as nothing may tell of its end.
        let seen = last.take(vec![read("usb", &["zoom"], false)], at(9_301), keep);
        assert_eq!(seen, holding(&["zoom"], true, false));
        // A whole read is what it says, and a device gone is forgotten.
        last.take(vec![read("usb", &["zoom"], true)], at(9_400), keep);
        assert_eq!(
            last.take(vec![read("usb", &[], true)], at(9_401), keep),
            holding(&[], false, true)
        );
        last.take(vec![read("usb", &["zoom"], true)], at(9_402), keep);
        assert_eq!(
            last.take(Vec::new(), at(9_403), keep),
            holding(&[], false, true)
        );
        assert_eq!(
            last.take(vec![read("usb", &[], false)], at(9_404), keep),
            holding(&[], false, false)
        );
    }

    // spec: detection R3
    #[test]
    fn a_device_windows_never_answers_for_holds_back_no_offer() {
        let (start, keep) = (Instant::now(), Duration::from_secs(300));
        let at = |s| start + Duration::from_secs(s);
        let mut answered = Answered(BTreeMap::new());
        assert!(answered.settles("usb", true, at(0), keep));
        for s in [0, 5, 9_000] {
            assert!(answered.settles("broken", false, at(s), keep));
        }
        // One that answered may be where the call is, for a while.
        assert!(!answered.settles("usb", false, at(9_000), keep));
        assert!(!answered.settles("usb", false, at(9_299), keep));
        assert!(answered.settles("usb", false, at(9_300), keep));
        assert!(answered.settles("usb", true, at(9_301), keep));
        assert!(!answered.settles("usb", false, at(9_302), keep));

        // One without an id may be a device that answered before, but none that answers beside it.
        let known = |ids: &[&str]| -> Vec<DeviceRead> {
            let read = |id: &&str| DeviceRead {
                id: id.to_string(),
                names: Vec::new(),
                whole: true,
            };
            ids.iter().map(read).collect()
        };
        let mut answered = Answered(BTreeMap::new());
        for id in ["", "usb", "built-in"] {
            assert!(answered.settles(id, true, at(0), keep));
        }
        assert!(answered.settles_unnamed(&known(&["usb", "built-in"]), at(1), keep));
        assert!(!answered.settles_unnamed(&known(&["built-in"]), at(2), keep));
        assert!(answered.settles_unnamed(&known(&["built-in"]), at(302), keep));

        // Nor do names of an earlier read bring one.
        let read = |names: &[&str], whole| DeviceRead {
            id: "usb".into(),
            names: names
                .iter()
                .map(|name| {
                    (
                        super::SessionKey::Instance(name.encode_utf16().collect()),
                        name.to_string(),
                    )
                })
                .collect(),
            whole,
        };
        let mut last = LastRead::default();
        last.take(vec![read(&["zoom"], false)], at(0), keep);
        assert!(!last.keeps(at(0), keep), "read now");
        last.take(vec![read(&["zoom"], true)], at(1), keep);
        assert!(!last.keeps(at(1), keep));
        last.take(vec![read(&[], false)], at(2), keep);
        assert!(last.keeps(at(2), keep));
        last.take(vec![read(&[], false)], at(302), keep);
        assert!(!last.keeps(at(302), keep));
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
        let kept = watch.made.len();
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
            watch.made.len() > kept,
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
