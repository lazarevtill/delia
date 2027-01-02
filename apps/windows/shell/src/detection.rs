// Spec: docs/specs/detection.md
//! Meeting detection (R1 to R7): while `detectMeetings` is on, a thread of its own waits on the capture sessions'
//! watch, the recorder's changes and the detector's next moment, and nothing else. It offers a meeting in the pill,
//! starts a recording with no question for a native app when `recordMeetings` is on, and stops the recordings it
//! started, or that a call corroborates, when their app's episode ends, cut back to when the app let go of the
//! microphone.

use crate::notes::{self, NotesState};
use crate::strings::s;
use delia_audio::{SessionWatch, Waker};
use delia_core::clock::Instant;
#[cfg(windows)]
use delia_core::detection::same_name;
use delia_core::detection::{Action, Detector, MeetingApp, OthersQuiet, Rules, Running, holding};
use delia_core::log::log;
use delia_notes::{ActionError, CallEndStop, RecorderStatus};
use delia_store::settings::save_settings;
use delia_store::stop_file::StopReason;
use serde::Deserialize;
use std::sync::atomic::{AtomicBool, AtomicU64, Ordering};
use std::sync::mpsc::{Receiver, RecvTimeoutError, Sender, channel};
use std::sync::{Arc, Mutex, OnceLock, PoisonError};
use std::time::Duration;
use tauri::{AppHandle, Manager};
#[cfg(windows)]
use windows::Win32::Foundation::{HWND, LPARAM};
#[cfg(windows)]
use windows::Win32::UI::WindowsAndMessaging::{
    EnumWindows, GetWindowTextW, GetWindowThreadProcessId, IsWindowVisible,
};
#[cfg(windows)]
use windows::core::BOOL;

/// `shared/config/detection.json`.
#[derive(Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
struct Config {
    sustain_seconds: u64,
    grace_seconds: u64,
    stop_margin_seconds: u64,
    min_kept_seconds: u64,
    call_min_seconds: u64,
    call_end_quiet_seconds: u64,
    prompt_seconds: u32,
    apps: Vec<App>,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct App {
    name: String,
    /// Empty for an app only the Mac has, as FaceTime.
    windows: Vec<String>,
    #[serde(default)]
    linux: Vec<String>,
    /// The Mac's bundle ids (R1), which Windows does not read.
    #[serde(rename = "mac")]
    _mac: Vec<String>,
    browser: bool,
    /// The hosts of its calls' links, by which a recording of its call takes its calendar event (calendar R2).
    #[serde(rename = "linkHosts")]
    link_hosts: Vec<String>,
}

fn config() -> &'static Config {
    static CONFIG: OnceLock<Config> = OnceLock::new();
    CONFIG.get_or_init(|| {
        serde_json::from_str(include_str!("../../../../shared/config/detection.json"))
            .expect("shared/config/detection.json; a test reads it")
    })
}

/// The detector's timings and apps, from the shared config.
fn rules() -> Rules {
    rules_for(cfg!(target_os = "linux"))
}

fn rules_for(linux: bool) -> Rules {
    let config = config();
    Rules {
        sustain_ms: config.sustain_seconds * 1000,
        grace_ms: config.grace_seconds * 1000,
        margin_ms: config.stop_margin_seconds * 1000,
        floor_ms: config.min_kept_seconds * 1000,
        call_min_ms: config.call_min_seconds * 1000,
        call_end_quiet_ms: config.call_end_quiet_seconds * 1000,
        apps: config
            .apps
            .iter()
            .map(|app| MeetingApp {
                name: app.name.clone(),
                windows: if linux {
                    app.linux.clone()
                } else {
                    app.windows.clone()
                },
                browser: app.browser,
            })
            .collect(),
    }
}

/// Summary R27: the names of the meeting apps a detected recording is named after (`notes.title.app`).
pub(crate) fn app_names() -> Vec<&'static str> {
    config().apps.iter().map(|app| app.name.as_str()).collect()
}

/// R4: how long the prompt shows with nothing holding the pill open.
pub(crate) fn prompt_ms() -> u32 {
    config().prompt_seconds * 1000
}

/// The listed apps holding the microphone at a runner's last read, in the file's order, with that runner's
/// generation: only the running one's count.
static HOLDING: Mutex<(u64, Vec<String>)> = Mutex::new((0, Vec::new()));
/// Apps, each with the start of its episode on the detector's clock.
type EpisodeStarts = Vec<(String, u64)>;
// Held under the same generation fence as HOLDING: active, sustained observed episode starts; `None` after an
// incomplete read, which neither confirms an episode nor ends it.
static EPISODES: Mutex<(u64, Option<EpisodeStarts>)> = Mutex::new((0, None));

/// Recording R45: whether an episode of a listed app was open at a runner's last step, with that runner's generation.
static EPISODE: Mutex<(u64, bool)> = Mutex::new((0, false));

/// Calendar R2: runner `generation`'s read of the listed apps holding the microphone, and recording R45: whether an
/// episode is `open`, kept only while it is the running one, so a runner turned off or started again never overwrites
/// a newer runner's read.
fn publish(
    generation: u64,
    apps: &[&str],
    open: bool,
    episodes: impl Into<Option<EpisodeStarts>>,
    change: AdmissionChange,
) {
    if let Some(_fence) = current(generation) {
        // Publish the new winner in the very same fence as its observed episode.
        AUTOMATIC_ADMISSION.lock().unwrap().apply(change);
        *HOLDING.lock().unwrap() = (generation, apps.iter().map(|app| app.to_string()).collect());
        *EPISODES.lock().unwrap() = (generation, episodes.into());
        *EPISODE.lock().unwrap() = (generation, open);
    }
}

/// Recording R34: whether detection runs and its runner's last read found no listed meeting app holding the
/// microphone; false while detection is off or has not read yet, as then no one knows.
pub(crate) fn none_holding() -> bool {
    let running = RUNNER
        .lock()
        .unwrap_or_else(PoisonError::into_inner)
        .is_some();
    let holding = HOLDING.lock().unwrap_or_else(PoisonError::into_inner);
    running && holding.0 == GENERATION.load(Ordering::SeqCst) && holding.1.is_empty()
}

/// Recording R45: whether a call is on for detection: an episode was open at the running runner's last step (R2), so
/// an app that lets go of the microphone for a moment is still in its call.
pub(crate) fn in_call() -> bool {
    *EPISODE.lock().unwrap() == (GENERATION.load(Ordering::SeqCst), true)
}

/// Calendar R2, R10: what a recording knows of its call: the meeting app `meeting` names, or with none the first one
/// holding the microphone at detection's last read, with the hosts of its links and the titles of its windows, read
/// now and kept nowhere; nothing when no app is known.
pub(crate) fn call(meeting: Option<&str>) -> (Vec<String>, Vec<String>) {
    let name = match meeting {
        Some(name) => Some(name.to_string()),
        None => {
            let holding = HOLDING.lock().unwrap();
            (holding.0 == GENERATION.load(Ordering::SeqCst))
                .then(|| holding.1.first().cloned())
                .flatten()
        }
    };
    match name.and_then(|name| config().apps.iter().find(|app| app.name == name)) {
        Some(app) => (app.link_hosts.clone(), window_titles(&app.windows)),
        None => Default::default(),
    }
}

/// Calendar R2: the titles of the visible top-level windows whose process is one of `executables`, compared without
/// regard to case (R1). Read only: no window is focused, sent anything or changed.
#[cfg(windows)]
fn window_titles(executables: &[String]) -> Vec<String> {
    struct Found<'a> {
        executables: &'a [String],
        titles: Vec<String>,
    }
    unsafe extern "system" fn each(hwnd: HWND, found: LPARAM) -> BOOL {
        // SAFETY: `found` is the `Found` below, alive for the whole enumeration, on this thread only.
        let found = unsafe { &mut *(found.0 as *mut Found) };
        let mut pid = 0;
        // SAFETY: a window Windows enumerates now; `pid` is an out value.
        let visible = unsafe {
            GetWindowThreadProcessId(hwnd, Some(&mut pid));
            IsWindowVisible(hwnd).as_bool()
        };
        // Delia's own windows are never a call's, and their titles would be asked of the main thread.
        if !visible || pid == std::process::id() {
            return true.into();
        }
        // SAFETY: as above; another process's caption is read without a message, at most the buffer's length.
        let text = whole(|buffer| unsafe { GetWindowTextW(hwnd, buffer) });
        let ours = !text.is_empty()
            && delia_audio::process_name(pid)
                .is_some_and(|name| found.executables.iter().any(|e| same_name(e, &name)));
        if ours {
            found.titles.push(String::from_utf16_lossy(&text));
        }
        true.into()
    }
    let mut found = Found {
        executables,
        titles: Vec::new(),
    };
    if !executables.is_empty() {
        // SAFETY: the callback reads `found` only during the call; a failure leaves the titles read so far.
        let _ = unsafe { EnumWindows(Some(each), LPARAM(&mut found as *mut Found as isize)) };
    }
    found.titles
}

/// The whole of a text `read` copies as GetWindowTextW does, at most a buffer's length less its closing nul: read
/// again into a buffer twice as long while it comes back full, so no caption is cut.
#[cfg(any(windows, test))]
fn whole(mut read: impl FnMut(&mut [u16]) -> i32) -> Vec<u16> {
    let mut buffer = vec![0u16; 256];
    loop {
        let length = read(&mut buffer).max(0) as usize;
        if length + 1 < buffer.len() {
            buffer.truncate(length);
            return buffer;
        }
        buffer = vec![0u16; buffer.len() * 2];
    }
}

/// What wakes the runner.
enum Wake {
    /// The capture sessions may have changed.
    Sessions,
    /// Setup readiness changed; the next step reads current sessions, never an old pending offer.
    SetupChanged,
    /// `recordMeetings` changed.
    Changed,
    /// A recording took or changed the slot; an outstanding automatic offer must not be replayed.
    RecorderChanged,
    /// An automatic worker did not admit this exact offer. Only temporary refusals may retry.
    AdmissionRefused {
        offer: AutomaticOffer,
        temporary: bool,
    },
    /// R2, R5: the recorder reported while an episode waits for the computer's sound to be quiet.
    Quiet,
    /// R5: the recording of this note belongs to this app.
    Owns {
        app: String,
        note: String,
    },
    /// R5: the stop of this note's recording was refused, as by a Pause that came first.
    Refused(String),
    /// R2, R5: the stop of this note's recording was refused as the computer's sound spoke again: the call goes on.
    Sounding(String),
    /// R5: what holds the microphone was uncertain as this note's continuation was decided. It is decided again once
    /// after the sustain time, then at each change of the sessions, the settings or the recorder (`Continuation`).
    RetryContinuation(String),
    /// R5: the recording ended without a new note for this app's call, which goes on: it is offered.
    Offer(String),
    DeferContinuation(String),
    /// Detection was turned off.
    Quit,
}

/// The running detection's channel, while it runs.
static RUNNER: Mutex<Option<Sender<Wake>>> = Mutex::new(None);

/// The runner of now: each start and each stop takes the next number, so what an older runner decided is not done
/// (R6).
static GENERATION: AtomicU64 = AtomicU64::new(0);
// Turning automatic recording off cancels even an older worker which sees it on again later.
static AUTOMATIC_CONSENT: AtomicU64 = AtomicU64::new(0);
// A manual start/stop (even if it ends before a runner step) invalidates an old queued offer.
static RECORDER_REVISION: AtomicU64 = AtomicU64::new(0);
// Read or written only while holding EFFECTS. An older worker cannot consume a newer offer.
static AUTOMATIC_ADMISSION: Mutex<AdmissionSlot> = Mutex::new(AdmissionSlot(None));

/// Held by each effect of a runner, a prompt, a start or a stop, from its check of the generation until it is done,
/// and by turning detection or `recordMeetings` off: the off waits for an effect past its check, and an effect after
/// it is not done.
static EFFECTS: Mutex<()> = Mutex::new(());

/// The fence of runner `generation`'s effects: held while it is the running one, `None` once detection was turned
/// off or started again since.
fn current(generation: u64) -> Option<std::sync::MutexGuard<'static, ()>> {
    let effects = EFFECTS.lock().unwrap_or_else(PoisonError::into_inner);
    (GENERATION.load(Ordering::SeqCst) == generation).then_some(effects)
}

/// The recorder's newest report: its recording, whether it is paused or was ever paused, and its live lines of the
/// computer's sound (R5).
static RECORDING: Mutex<RecorderStatus> = Mutex::new(RecorderStatus {
    seq: 0,
    recording: None,
    elapsed_ms: 0,
    paused: false,
    paused_once: false,
    others_lines: 0,
    others_quiet: None,
    resuming: false,
    saving: false,
    sources: Vec::new(),
});

/// Recording R36: whether a recording is paused, so its devices stay closed until Resume.
pub(crate) fn recording_paused() -> bool {
    let recording = RECORDING.lock().unwrap();
    recording.recording.is_some() && recording.paused
}

fn wake(wake: Wake) {
    if let Some(runner) = RUNNER.lock().unwrap().as_ref() {
        let _ = runner.send(wake);
    }
}

/// Called after setup has released its runner lock. Read the actual meeting list when readiness changes.
pub(crate) fn setup_changed() {
    wake(Wake::SetupChanged);
}

fn capture_ready(app: &AppHandle) -> bool {
    let call_sound = app
        .state::<NotesState>()
        .settings
        .lock()
        .unwrap()
        .record_call_sound;
    app.state::<crate::setup::Setup>().capture_ready(call_sound)
}

/// A scheduled automatic start must still have a whole, current observation of its meeting. It is off the
/// main thread, and no runner/recorder fence is held during the extra device-session read.
fn complete_observation(whole: bool, stale: bool) -> bool {
    whole && !stale
}

fn fresh_meetings(_source: &SessionWatch) -> impl FnOnce() -> Option<Vec<String>> + Send + use<> {
    #[cfg(windows)]
    let carry = _source.carry_reported();
    move || {
        let mut watch = SessionWatch::start(Arc::new(|| {})).ok()?;
        #[cfg(windows)]
        carry(&mut watch).ok()?;
        let observed = watch.holding().ok()?;
        (complete_observation(observed.whole, observed.stale) || watch.settled()).then(|| {
            holding(&rules(), &observed.names)
                .into_iter()
                .map(str::to_string)
                .collect()
        })
    }
}

/// Whether `meeting` still is in the episode that began at `start`; `None` when the last read cannot tell.
fn same_episode(generation: u64, meeting: &str, start: u64) -> Option<bool> {
    let episodes = EPISODES.lock().unwrap();
    if episodes.0 != generation {
        return Some(false);
    }
    episode_in(episodes.1.as_deref(), meeting, start)
}

fn episode_in(seen: Option<&[(String, u64)]>, meeting: &str, start: u64) -> Option<bool> {
    Some(seen?.iter().any(|(app, at)| app == meeting && *at == start))
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
enum ContinuationDecision {
    Start,
    Finish,
    Recheck,
}

/// Only a whole current observation of the intended next app, still the same episode and authorized, can start
/// a new unattended note. A confirmed ended call may finish uncut even when the next start is refused.
/// R4: a call in a browser is only ever offered, a next call too.
fn starts_unasked(rules: &Rules, app: &str) -> bool {
    rules.apps.iter().any(|a| a.name == app && !a.browser)
}

fn continuation_decision(
    next: &str,
    fresh: Option<&[String]>,
    known: &[String],
    episode_matches: bool,
    authorized: bool,
) -> ContinuationDecision {
    let Some(fresh) = fresh else {
        return ContinuationDecision::Recheck;
    };
    if fresh.iter().any(|app| app != next) || known.iter().any(|app| app != next) {
        return ContinuationDecision::Recheck;
    }
    if fresh.is_empty() || known.is_empty() || !episode_matches || !authorized {
        ContinuationDecision::Finish
    } else {
        ContinuationDecision::Start
    }
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
enum ContinuationRetry {
    Once,
    Defer { notify: bool },
}

fn continuation_retry(retried: bool, warned: bool) -> ContinuationRetry {
    if retried {
        ContinuationRetry::Defer { notify: !warned }
    } else {
        ContinuationRetry::Once
    }
}

/// The launch and the Settings switch: the runner starts while `detectMeetings` is on and ends at once when it is off,
/// taking the prompt with it and leaving a recording it started to the user (R6).
pub(crate) fn follow(app: &AppHandle) {
    let on = app
        .state::<NotesState>()
        .settings
        .lock()
        .unwrap()
        .detect_meetings
        && available();
    let effects = EFFECTS.lock().unwrap();
    let mut runner = RUNNER.lock().unwrap();
    match (on, runner.is_some()) {
        (true, false) => {
            AUTOMATIC_ADMISSION
                .lock()
                .unwrap()
                .apply(AdmissionChange::Clear);
            let (sender, receiver) = channel();
            let handle = app.clone();
            let waker = sender.clone();
            let generation = GENERATION.fetch_add(1, Ordering::SeqCst) + 1;
            match std::thread::Builder::new()
                .name("meeting detection".into())
                .spawn(move || {
                    let _ended = Ended {
                        app: handle.clone(),
                        generation,
                    };
                    run(&handle, &receiver, waker, generation);
                }) {
                Ok(_) => *runner = Some(sender),
                Err(e) => log("meeting detection could not start", &[("error", &e)]),
            }
        }
        (false, true) => {
            AUTOMATIC_ADMISSION
                .lock()
                .unwrap()
                .apply(AdmissionChange::Clear);
            GENERATION.fetch_add(1, Ordering::SeqCst);
            if let Some(sender) = runner.take() {
                let _ = sender.send(Wake::Quit);
            }
            drop(runner);
            drop(effects);
            crate::island::prompt(app, None);
        }
        _ => {}
    }
}

/// A recorder report: a recording that started, paused, resumed or ended wakes the runner; its other news waits for
/// the runner's next step.
pub(crate) fn recorder(status: &RecorderStatus) {
    let mut recording = RECORDING.lock().unwrap();
    let changed = (&recording.recording, recording.paused) != (&status.recording, status.paused);
    *recording = status.clone();
    if changed {
        RECORDER_REVISION.fetch_add(1, Ordering::SeqCst);
    }
    drop(recording);
    if changed {
        wake(Wake::RecorderChanged);
    } else if WAITING.load(Ordering::Relaxed) {
        wake(Wake::Quiet);
    }
}

/// R2, R5, R7: an episode of the running runner waits for the computer's sound to be quiet, so each recorder report
/// wakes it, as the live transcript's quiet is what it waits for.
static WAITING: AtomicBool = AtomicBool::new(false);

/// R5: the prompt's Record, off the main thread, as the tray's Record runs. The recording belongs to the runner of the
/// click, which showed the prompt.
pub(crate) fn record_prompted(app: &AppHandle, meeting: String) {
    let handle = app.clone();
    let generation = GENERATION.load(Ordering::SeqCst);
    tauri::async_runtime::spawn_blocking(move || record(&handle, &meeting, generation, None, None));
}

/// R4: the automatic start of runner `generation`, off the main thread.
fn record_automatically(app: &AppHandle, offer: AutomaticOffer, watch: &SessionWatch) {
    let handle = app.clone();
    let check = fresh_meetings(watch);
    tauri::async_runtime::spawn_blocking(move || {
        record(
            &handle,
            &offer.meeting,
            offer.generation,
            Some(&offer),
            check(),
        )
    });
}

#[derive(Clone, Debug, PartialEq, Eq)]
struct AutomaticOffer {
    meeting: String,
    generation: u64,
    episode: u64,
    consent: u64,
    recorder_revision: u64,
}

enum AdmissionChange {
    Keep,
    Clear,
    Replace(AutomaticOffer),
}

struct AdmissionSlot(Option<AutomaticOffer>);

impl AdmissionSlot {
    fn apply(&mut self, change: AdmissionChange) {
        match change {
            AdmissionChange::Keep => {}
            AdmissionChange::Clear => self.0 = None,
            AdmissionChange::Replace(offer) => self.0 = Some(offer),
        }
    }

    fn permits(&self, offer: &AutomaticOffer) -> bool {
        self.0.as_ref() == Some(offer)
    }

    fn consume(&mut self, offer: &AutomaticOffer) -> bool {
        self.0.take_if(|current| *current == *offer).is_some()
    }
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
enum Admission {
    Start,
    Temporary,
    Cancel,
}

fn admission(
    offer: &AutomaticOffer,
    fresh: Option<&[String]>,
    ready: bool,
    same: bool,
    authorized: bool,
    slot_free: bool,
) -> Admission {
    if !authorized || !slot_free || fresh.is_some_and(|apps| !apps.contains(&offer.meeting)) {
        Admission::Cancel
    } else if !ready || fresh.is_none() || !same {
        // The runner alone can distinguish an incomplete published observation from a new episode.
        // It will only retry the exact still-held episode after a complete native read.
        Admission::Temporary
    } else {
        Admission::Start
    }
}

#[derive(Clone, Copy)]
struct AdmissionSnapshot {
    generation: u64,
    consent: u64,
    recorder_revision: u64,
    automatic: bool,
    slot_free: bool,
    complete: bool,
    episode: Option<u64>,
}

/// One worker or one deferred retry of the original automatic offer, never a new prompt.
/// After its first refusal there is one timed wake; subsequent refusals wait for a real change.
struct PendingAutomatic {
    offer: AutomaticOffer,
    retried: bool,
    waiting: bool,
    deadline: Option<u64>,
    changed: bool,
}

impl PendingAutomatic {
    fn new(offer: AutomaticOffer) -> Self {
        Self {
            offer,
            retried: false,
            waiting: false,
            deadline: None,
            changed: false,
        }
    }

    fn still_current(&self, current: AdmissionSnapshot) -> bool {
        self.offer.generation == current.generation
            && self.offer.consent == current.consent
            && self.offer.recorder_revision == current.recorder_revision
            && current.automatic
            && current.slot_free
            && (!current.complete || current.episode == Some(self.offer.episode))
    }

    fn refused(&mut self, now: u64, delay: u64) {
        self.waiting = true;
        self.deadline = (!self.retried).then(|| now.saturating_add(delay));
    }

    fn changed(&mut self) {
        self.changed = true;
    }

    fn take_due(&mut self, now: u64, allowed: bool) -> Option<AutomaticOffer> {
        if !self.waiting || !(self.changed || self.deadline.is_some_and(|at| now >= at)) {
            return None;
        }
        self.changed = false;
        self.deadline = None;
        if !allowed {
            return None;
        }
        self.waiting = false;
        self.retried = true;
        Some(self.offer.clone())
    }
}

/// R5: a recording of `meeting` in a note named after it, which then belongs to it while runner `generation` is the
/// running one; one refused says why. An automatic start records only while its runner is the running one and
/// `recordMeetings` is on, checked and started inside its runner's fence (R6).
fn record(
    app: &AppHandle,
    meeting: &str,
    generation: u64,
    offer: Option<&AutomaticOffer>,
    fresh: Option<Vec<String>>,
) {
    let state = app.state::<NotesState>();
    let fence = if let Some(offer) = offer {
        let Some(fence) = current(generation) else {
            return;
        };
        if !AUTOMATIC_ADMISSION.lock().unwrap().permits(offer) {
            return; // A newer prompt/start or cancellation already won this fence.
        }
        let authorized = {
            let settings = state.settings.lock().unwrap();
            settings.detect_meetings
                && settings.record_meetings
                && offer.consent == AUTOMATIC_CONSENT.load(Ordering::SeqCst)
        };
        let slot_free = {
            let status = RECORDING.lock().unwrap();
            status.recording.is_none()
                && !status.saving
                && offer.recorder_revision == RECORDER_REVISION.load(Ordering::SeqCst)
        };
        let result = admission(
            offer,
            fresh.as_deref(),
            capture_ready(app),
            same_episode(generation, meeting, offer.episode) == Some(true),
            authorized,
            slot_free,
        );
        // Terminal refusal or actual admission consumes only this ticket, never a replacement.
        if result != Admission::Temporary && !AUTOMATIC_ADMISSION.lock().unwrap().consume(offer) {
            return;
        }
        if result != Admission::Start {
            wake(Wake::AdmissionRefused {
                offer: offer.clone(),
                temporary: result == Admission::Temporary,
            });
            return;
        }
        Some(fence)
    } else {
        None
    };
    let started = notes::record_meeting(app, meeting);
    drop(fence);
    match started {
        // A runner turned off, or started again, while the devices opened takes no recording: it stays the user's.
        Ok(note) => {
            if let Some(_fence) = current(generation) {
                wake(Wake::Owns {
                    app: meeting.to_string(),
                    note,
                });
            }
        }
        Err(text) => {
            if let Some(offer) = offer
                && let Some(_fence) = current(generation)
            {
                wake(Wake::AdmissionRefused {
                    offer: offer.clone(),
                    temporary: false,
                });
            }
            crate::error_dialog(&text);
        }
    }
}

/// The runner: reads the sessions when the watch says they may have changed, steps the detector, does what it asks,
/// and waits until the next wake or the detector's next moment (R7).
fn run(app: &AppHandle, receiver: &Receiver<Wake>, sender: Sender<Wake>, generation: u64) {
    let waker: Waker = Arc::new(move || {
        let _ = sender.send(Wake::Sessions);
    });
    let mut watch = match SessionWatch::start(waker) {
        Ok(watch) => watch,
        Err(e) => return refused(&e, generation),
    };
    let rules = rules();
    let started = Instant::now();
    let mut detector = Detector::default();
    let mut processes = Vec::new();
    let (mut read, mut stale, mut complete) = (true, false, false);
    let mut offers_allowed = false;
    let mut pending_automatic: Option<PendingAutomatic> = None;
    let mut continuation: Option<Continuation> = None;
    loop {
        let (recording, recorder_revision) = {
            let status = RECORDING.lock().unwrap();
            (status.clone(), RECORDER_REVISION.load(Ordering::SeqCst))
        };
        let running = recording.recording.as_deref().map(|note| Running {
            note,
            paused: recording.paused,
            paused_once: recording.paused_once,
            others_lines: recording.others_lines,
            others_quiet: recording.others_quiet.map(|(since, examined)| OthersQuiet {
                since: off_clock(started, since),
                examined: off_clock(started, examined),
            }),
        });
        let ready = capture_ready(app);
        // R5: an episode's end, also one the computer's sound's quiet brings, is decided on a fresh read.
        // A readiness transition cannot turn a cached, outdated meeting observation into an offer.
        let mut recovered = false;
        if read || (ready && !offers_allowed) || detector.quiet_may_end(&rules, running) {
            read = false;
            let before = complete;
            processes = match watch.holding() {
                Ok(holding) => {
                    stale = holding.stale;
                    complete = complete_observation(holding.whole, stale) || watch.settled();
                    // Nothing else may tell that Windows answers again.
                    recovered = complete && !before;
                    holding.names
                }
                Err(e) => return refused(&e, generation),
            };
        }
        let now = started.elapsed().as_millis() as u64;
        let (automatic, consent) = {
            let state = app.state::<NotesState>();
            let settings = state.settings.lock().unwrap();
            (
                settings.record_meetings,
                AUTOMATIC_CONSENT.load(Ordering::SeqCst),
            )
        };
        let apps = holding(&rules, &processes);
        let allowed = ready && capture_ready(app) && complete;
        if allowed
            && !offers_allowed
            && let Some(pending) = &mut pending_automatic
        {
            pending.changed();
        }
        offers_allowed = allowed;
        let action = detector.step_with_offers(&rules, now, &apps, running, automatic, allowed);
        let mut admission_change = AdmissionChange::Keep;
        // A complete observation can disprove this episode; an incomplete read never authorizes it.
        if pending_automatic.as_ref().is_some_and(|pending| {
            !pending.still_current(AdmissionSnapshot {
                generation,
                consent,
                recorder_revision,
                automatic,
                slot_free: running.is_none() && !recording.saving,
                complete,
                episode: detector.episode_start(&pending.offer.meeting),
            })
        }) {
            pending_automatic = None;
            admission_change = AdmissionChange::Clear;
        }
        // Replacing the outstanding winner is atomic with publishing the observed episodes.
        match &action {
            Some(Action::Prompt(_) | Action::Stop { .. }) => {
                pending_automatic = None;
                admission_change = AdmissionChange::Clear;
            }
            Some(Action::Start(meeting)) => {
                if let Some(episode) = detector.episode_start(meeting) {
                    let offer = AutomaticOffer {
                        meeting: meeting.clone(),
                        generation,
                        episode,
                        consent,
                        recorder_revision,
                    };
                    pending_automatic = Some(PendingAutomatic::new(offer.clone()));
                    admission_change = AdmissionChange::Replace(offer);
                } else {
                    pending_automatic = None;
                    admission_change = AdmissionChange::Clear;
                }
            }
            None => {}
        }
        WAITING.store(detector.waiting_for_quiet(), Ordering::Relaxed);
        let episodes = complete.then(|| {
            apps.iter()
                .filter_map(|app| {
                    detector
                        .episode_start(app)
                        .map(|start| (app.to_string(), start))
                })
                .collect::<Vec<_>>()
        });
        publish(
            generation,
            &apps,
            detector.in_call(),
            episodes,
            admission_change,
        );
        // Recording R45: this step may start or end a call.
        crate::call::changed(app);
        match action {
            Some(Action::Prompt(meeting)) => {
                // Inside the fence, so a prompt never comes after the off that takes prompts away.
                let Some(_fence) = current(generation) else {
                    return;
                };
                crate::island::prompt(app, Some(crate::island::Offer::Meeting(meeting)));
            }
            Some(Action::Start(_)) => {
                if let Some(pending) = &pending_automatic {
                    record_automatically(app, pending.offer.clone(), &watch);
                }
            }
            Some(Action::Stop {
                note,
                left,
                inferred,
                next,
            }) => {
                let left = on_clock(started, left);
                let next = next.map(|meeting| {
                    let episode = detector.episode_start(&meeting);
                    (meeting, episode)
                });
                let request = StopRequest {
                    pauses: app.state::<NotesState>().notes.pauses(&note),
                    note,
                    left,
                    inferred,
                    next,
                    rules: rules.clone(),
                    generation,
                    retried: false,
                    warned: false,
                };
                continuation = (request.next.is_some()).then(|| Continuation::new(request.clone()));
                stop(app, request, &watch);
            }
            None => {
                if let Some(pending) = &mut pending_automatic
                    && let Some(offer) = pending.take_due(now, allowed && automatic)
                {
                    record_automatically(app, offer, &watch);
                }
            }
        }
        // R5: a recording that ended, or that the user paused, needs no continuation any more.
        continuation.take_if(|c| !detector.is_stopping(&c.request.note));
        if let Some(continuation) = &mut continuation {
            if recovered {
                continuation.changed();
            }
            if let Some(request) = continuation.take_due() {
                stop(app, request, &watch);
            }
        }
        // Recording R45: also when an episode holding the microphone becomes a call.
        // R1: names of an earlier read, as Windows did not answer for their device, are read again soon.
        let again = (stale || !complete).then(|| now + rules.sustain_ms);
        let moment = [
            detector.next_with_offers(&rules, allowed),
            detector.call_next(&rules),
            again,
            pending_automatic
                .as_ref()
                .and_then(|pending| pending.deadline),
        ]
        .into_iter()
        .flatten()
        .min();
        let first = match moment {
            Some(next) => receiver.recv_timeout(Duration::from_millis(next.saturating_sub(now))),
            None => receiver.recv().map_err(|_| RecvTimeoutError::Disconnected),
        };
        // A burst of notifications is one read.
        for wake in
            std::iter::once(first).chain(std::iter::from_fn(|| receiver.try_recv().ok().map(Ok)))
        {
            read |= rereads(&wake);
            if matches!(
                &wake,
                Ok(Wake::Sessions | Wake::SetupChanged | Wake::Changed | Wake::RecorderChanged)
            ) && let Some(continuation) = &mut continuation
            {
                continuation.changed();
                read = true;
            }
            match wake {
                Ok(Wake::AdmissionRefused { offer, temporary }) => {
                    if let Some(pending) = &mut pending_automatic
                        && pending.offer == offer
                    {
                        if temporary {
                            pending.refused(started.elapsed().as_millis() as u64, rules.sustain_ms);
                            read = true;
                        } else {
                            pending_automatic = None;
                        }
                    }
                }
                Ok(Wake::Sessions | Wake::SetupChanged) => {
                    if let Some(pending) = &mut pending_automatic {
                        pending.changed();
                    }
                }
                Ok(Wake::RecorderChanged) => {
                    if pending_automatic.as_ref().is_some_and(|pending| {
                        pending.offer.recorder_revision != RECORDER_REVISION.load(Ordering::SeqCst)
                    }) && let Some(pending) = pending_automatic.take()
                        && let Some(_fence) = current(generation)
                    {
                        AUTOMATIC_ADMISSION.lock().unwrap().consume(&pending.offer);
                    }
                }
                Ok(Wake::Owns { app, note }) => {
                    if let Some(pending) = pending_automatic.take()
                        && let Some(_fence) = current(generation)
                    {
                        AUTOMATIC_ADMISSION.lock().unwrap().consume(&pending.offer);
                    }
                    continuation = None;
                    detector.own(&app, &note);
                }
                Ok(Wake::RetryContinuation(note)) => {
                    if let Some(continuation) = &mut continuation {
                        continuation.retry(&note);
                        read = true;
                    }
                }
                Ok(Wake::DeferContinuation(note)) => {
                    if let Some(continuation) = &mut continuation {
                        continuation.defer(&note);
                    }
                }
                Ok(Wake::Offer(app)) => detector.offer_again(&app),
                Ok(Wake::Refused(note)) => detector.refused(&note),
                Ok(Wake::Sounding(note)) => detector.sounding(&note),
                Ok(Wake::Changed | Wake::Quiet) | Err(RecvTimeoutError::Timeout) => {}
                Ok(Wake::Quit) | Err(RecvTimeoutError::Disconnected) => return,
            }
        }
    }
}

/// Whether a wake reads the capture sessions again: the watch's notification, and the detector's next moment, so an
/// episode's end, and the stop it brings, is decided on a fresh read, never on one a missed notification left stale
/// (R5, R7).
fn rereads(wake: &Result<Wake, RecvTimeoutError>) -> bool {
    matches!(
        wake,
        Ok(Wake::Sessions | Wake::SetupChanged) | Err(RecvTimeoutError::Timeout)
    )
}

/// A moment of the detector, `ms` since the runner's `started`, on the recorder's clock: both are
/// QueryPerformanceCounter (recording R13).
fn on_clock(started: Instant, ms: u64) -> Instant {
    started + Duration::from_millis(ms)
}

/// An instant on the recorder's clock as a moment of the detector, 0 for one before the runner `started`.
fn off_clock(started: Instant, at: Instant) -> u64 {
    at.saturating_duration_since(started).as_millis() as u64
}

/// The watch Windows refused to runner `generation`: logged, and detection rests until the next launch or the next
/// time it is turned on. A runner turned off or started again meanwhile leaves the registration of the newer one.
#[cfg(windows)]
fn refused(error: &windows::core::Error, generation: u64) {
    log(
        "meeting detection could not watch the microphone",
        &[("hresult", &(error.code().0 as u32))],
    );
    forget(generation);
}

/// Runner `generation`, gone, holds no registration and no read, unless a newer one runs.
fn forget(generation: u64) {
    if let Some(_fence) = current(generation) {
        AUTOMATIC_ADMISSION
            .lock()
            .unwrap()
            .apply(AdmissionChange::Clear);
        RUNNER.lock().unwrap_or_else(PoisonError::into_inner).take();
        HOLDING
            .lock()
            .unwrap_or_else(PoisonError::into_inner)
            .1
            .clear();
        EPISODES.lock().unwrap_or_else(PoisonError::into_inner).1 = None;
        WAITING.store(false, Ordering::Relaxed);
        EPISODE.lock().unwrap_or_else(PoisonError::into_inner).1 = false;
    }
}

/// Recording R45: a runner that ended, as when detection was turned off, holds no call, and one that panicked is gone
/// as one Windows refused is, so a call it saw does not stay on.
struct Ended {
    app: AppHandle,
    generation: u64,
}

impl Drop for Ended {
    fn drop(&mut self) {
        if std::thread::panicking() {
            forget(self.generation);
        }
        crate::call::changed(&self.app);
    }
}

/// R5: the recording ends with its meeting, as Stop does, cut back where `rules` say from its app's let-go `left`, only
/// while it is that note's and not paused, or for an `inferred` stop never paused, and only while runner `generation`
/// is the running one, checked as it stops (R6). With `next`, the call that began during it and goes on, a new note
/// records that call at once, as the prompt's Record does (R5's continuation).
#[derive(Clone)]
struct StopRequest {
    note: String,
    left: Instant,
    inferred: bool,
    next: Option<(String, Option<u64>)>,
    /// The recording's pauses as the call's end was decided: one made since, also resumed, keeps it (recording R36).
    pauses: Option<u32>,
    rules: Rules,
    generation: u64,
    retried: bool,
    warned: bool,
}

/// R5: a stop with a next call, kept until its recording ended: each new decision is of the same call to come and the
/// same episode of it, never of another app that holds the microphone by then, and it only ever ends the note whole.
struct Continuation {
    request: StopRequest,
    /// A worker decides it now.
    working: bool,
    /// Something changed since that worker, or the last one, read the sessions.
    due: bool,
}

impl Continuation {
    fn new(request: StopRequest) -> Continuation {
        Continuation {
            request,
            working: true,
            due: false,
        }
    }

    fn changed(&mut self) {
        self.due = true;
    }

    /// The worker found what holds the microphone uncertain, for the first time, and has waited.
    fn retry(&mut self, note: &str) {
        if self.request.note == note {
            self.request.retried = true;
            self.working = false;
            self.due = true;
        }
    }

    /// The worker found it uncertain again, and the user knows.
    fn defer(&mut self, note: &str) {
        if self.request.note == note {
            self.request.retried = true;
            self.request.warned = true;
            self.working = false;
        }
    }

    fn take_due(&mut self) -> Option<StopRequest> {
        if self.working || !self.due {
            return None;
        }
        self.working = true;
        self.due = false;
        Some(self.request.clone())
    }
}

fn stop(app: &AppHandle, request: StopRequest, watch: &SessionWatch) {
    let StopRequest {
        note,
        left,
        inferred,
        next,
        pauses,
        rules,
        generation,
        retried,
        warned,
    } = request;
    let handle = app.clone();
    let check = next.as_ref().map(|_| fresh_meetings(watch));
    tauri::async_runtime::spawn_blocking(move || {
        // Fresh native read is outside the fence and never starts capture.
        let fresh = check.and_then(|check| check());
        let Some(_fence) = current(generation) else {
            return;
        };
        let state = handle.state::<NotesState>();
        let notes = &state.notes;
        // R5's continuation: the next call's note starts first, inside this runner's fence, and the note ends whole
        // as it does, the next call's start being in its last seconds.
        if let Some((next, episode)) = next {
            if notes.pauses(&note) != pauses {
                return wake(Wake::Refused(note));
            }
            let authorized = {
                let settings = state.settings.lock().unwrap();
                settings.detect_meetings && settings.record_meetings
            } && capture_ready(&handle)
                && starts_unasked(&rules, &next);
            let decision = {
                let known = HOLDING.lock().unwrap();
                let same =
                    episode.map_or(Some(false), |start| same_episode(generation, &next, start));
                continuation_decision(
                    &next,
                    fresh.as_deref().filter(|_| same.is_some()),
                    &known.1,
                    same == Some(true),
                    authorized,
                )
            };
            match decision {
                ContinuationDecision::Start => {
                    match notes::continue_meeting(&handle, &note, inferred, &next) {
                        Ok(Some(started)) => {
                            stopped(&handle, &note);
                            wake(Wake::Owns {
                                app: next,
                                note: started,
                            });
                        }
                        Ok(None) => wake(Wake::Refused(note)),
                        Err(text) => {
                            // The old recording was accepted. Keep its already captured samples, without attempting
                            // another new note. A user's Pause or replacement note still wins the guarded stop.
                            if notes.pauses(&note) == pauses {
                                finish_whole(&handle, &note, inferred);
                            } else {
                                wake(Wake::Refused(note));
                            }
                            drop(_fence);
                            crate::error_dialog(&text);
                        }
                    }
                }
                ContinuationDecision::Finish => {
                    finish_whole(&handle, &note, inferred);
                    wake(Wake::Offer(next));
                }
                ContinuationDecision::Recheck => {
                    // No lock across the bounded timer or a dialog.
                    drop(_fence);
                    if let ContinuationRetry::Defer { notify } = continuation_retry(retried, warned)
                    {
                        let still_current = if let Some(_fence) = current(generation) {
                            let ours = notes.status().recording.as_deref() == Some(note.as_str());
                            if ours {
                                wake(Wake::DeferContinuation(note));
                            }
                            ours
                        } else {
                            false
                        };
                        if still_current && notify {
                            crate::error_dialog(&s::record_continuation_deferred());
                        }
                    } else {
                        std::thread::sleep(Duration::from_millis(rules.sustain_ms));
                        if let Some(_fence) = current(generation) {
                            wake(Wake::RetryContinuation(note));
                        }
                    }
                }
            }
            return;
        }
        match notes.stop_running_at(&note, left, inferred, &rules) {
            Ok(CallEndStop::Stopped) => stopped(&handle, &note),
            // A Pause came first; the runner learns it, as a Resume may come before its next step sees the Pause.
            Ok(CallEndStop::Refused) => wake(Wake::Refused(note)),
            // The recorder already reported the quiet gone, so the call waits for it again.
            Ok(CallEndStop::Sounding) => wake(Wake::Sounding(note)),
            Err(ActionError::NotRecording) => {}
            Err(e) => crate::error_dialog(&notes::action_error(e)),
        }
    });
}

fn finish_whole(app: &AppHandle, note: &str, inferred: bool) {
    match app
        .state::<NotesState>()
        .notes
        .stop_running_whole(note, inferred)
    {
        Ok(CallEndStop::Stopped) => stopped(app, note),
        Ok(CallEndStop::Refused) => wake(Wake::Refused(note.to_string())),
        Ok(CallEndStop::Sounding) => wake(Wake::Sounding(note.to_string())),
        Err(ActionError::NotRecording) => {}
        Err(e) => crate::error_dialog(&notes::action_error(e)),
    }
}

/// Note R25: a recording that stopped by itself says so, on the pill or in a notification, from its note's end, also
/// when why could not be saved beside it.
fn stopped(app: &AppHandle, note: &str) {
    let end = app
        .state::<NotesState>()
        .notes
        .get(note)
        .and_then(|n| n.end_ms);
    if let Some(end) = end {
        let line = notes::stop_line(StopReason::CallEnded, end);
        crate::island::stopped(app, note.to_string(), line);
    }
}

fn available() -> bool {
    #[cfg(target_os = "linux")]
    {
        !crate::system::flatpak()
    }
    #[cfg(windows)]
    {
        true
    }
}

/// The Settings switches (R6).
#[derive(serde::Serialize)]
#[serde(rename_all = "camelCase")]
pub struct Switches {
    detect: bool,
    record: bool,
    available: bool,
}

/// Whether meetings are detected, and recorded with no question.
#[tauri::command(async)]
pub fn detection_get(state: tauri::State<NotesState>) -> Switches {
    let settings = state.settings.lock().unwrap();
    Switches {
        detect: settings.detect_meetings && available(),
        record: settings.record_meetings && available(),
        available: available(),
    }
}

/// "Detect meetings": saved first and only then taken, so a choice that cannot be saved changes nothing (recording
/// R28); then detection starts or ends at once.
#[tauri::command(async)]
pub fn detection_set(
    app: AppHandle,
    state: tauri::State<NotesState>,
    on: bool,
) -> Result<(), String> {
    if on && !available() {
        return Err(s::linux_detection_unavailable());
    }
    save(&state, |settings| settings.detect_meetings = on)?;
    follow(&app);
    Ok(())
}

/// "Record meetings automatically": saved first and only then taken; the next offer reads it.
#[tauri::command(async)]
pub fn record_meetings_set(state: tauri::State<NotesState>, on: bool) -> Result<(), String> {
    if on && !available() {
        return Err(s::linux_detection_unavailable());
    }
    save(&state, |settings| settings.record_meetings = on)?;
    // An automatic start past its check finishes first; the next one reads the switch.
    {
        let _fence = EFFECTS.lock().unwrap();
        let mut admission = AUTOMATIC_ADMISSION.lock().unwrap();
        if admission
            .0
            .as_ref()
            .is_some_and(|offer| offer.consent != AUTOMATIC_CONSENT.load(Ordering::SeqCst))
        {
            admission.apply(AdmissionChange::Clear);
        }
    }
    wake(Wake::Changed);
    Ok(())
}

fn save(
    state: &NotesState,
    edit: impl FnOnce(&mut delia_store::settings::Settings),
) -> Result<(), String> {
    let mut settings = state.settings.lock().unwrap();
    let mut changed = settings.clone();
    edit(&mut changed);
    save_settings(&state.data_dir, &changed).map_err(|e| s::settings_error_save(&e.to_string()))?;
    if settings.record_meetings && !changed.record_meetings {
        AUTOMATIC_CONSENT.fetch_add(1, Ordering::SeqCst);
    }
    *settings = changed;
    Ok(())
}

/// Wayland does not expose other applications' window captions. Calendar matching uses
/// configured meeting hosts and attendees; ambiguous meetings remain the user's choice.
#[cfg(target_os = "linux")]
fn window_titles(_executables: &[String]) -> Vec<String> {
    Vec::new()
}

#[cfg(target_os = "linux")]
fn refused(_error: &std::io::Error, generation: u64) {
    log("meeting detection could not watch the microphone", &[]);
    forget(generation);
}

#[cfg(test)]
mod linux_rules_tests {
    // spec: detection R1 R4. A Linux process name maps only to its listed native app or browser.
    #[test]
    fn linux_detection_uses_its_own_process_list() {
        let rules = super::rules_for(true);
        for (process, expected) in [
            ("zoom", "Zoom"),
            ("Discord", "Discord"),
            ("firefox", "Firefox"),
            ("Telegram", "Telegram Desktop"),
        ] {
            assert_eq!(super::holding(&rules, &[process.into()]), [expected]);
        }
        assert!(super::holding(&rules, &["ms-teams.exe".into()]).is_empty());
    }
}

#[cfg(test)]
mod tests {
    #[cfg(windows)]
    fn watch_error() -> windows::core::Error {
        windows::core::Error::empty()
    }
    #[cfg(target_os = "linux")]
    fn watch_error() -> std::io::Error {
        std::io::ErrorKind::PermissionDenied.into()
    }
    use super::{
        AdmissionChange, GENERATION, HOLDING, RUNNER, Wake, call, config, current, holding,
        in_call, on_clock, prompt_ms, publish, refused, rereads, rules, whole, window_titles,
    };
    use delia_core::clock::Instant;
    use std::sync::atomic::Ordering;
    use std::sync::mpsc::{RecvTimeoutError, channel};
    use std::time::Duration;

    // spec: detection R5 R7
    #[test]
    fn the_detectors_next_moment_reads_the_sessions_again_before_it_decides() {
        assert!(
            rereads(&Err(RecvTimeoutError::Timeout)),
            "an end's grace is up"
        );
        assert!(rereads(&Ok(Wake::Sessions)));
        assert!(rereads(&Ok(Wake::SetupChanged)));
        assert!(
            !rereads(&Ok(Wake::Changed)),
            "the recorder's news changes no session"
        );
        assert!(!rereads(&Ok(Wake::Owns {
            app: "Teams".into(),
            note: "n1".into()
        })));
        assert!(
            !rereads(&Ok(Wake::Refused("n1".into()))),
            "a refused stop changes no session"
        );
        assert!(!rereads(&Ok(Wake::Sounding("n1".into()))));
        assert!(!rereads(&Err(RecvTimeoutError::Disconnected)));
    }

    // spec: detection R5
    #[test]
    fn a_let_go_on_the_detectors_clock_is_the_same_moment_on_the_recorders() {
        let started = Instant::now();
        let now = started.elapsed().as_millis() as u64;
        assert_eq!(on_clock(started, 6000) - started, Duration::from_secs(6));
        assert!(on_clock(started, now) <= Instant::now());
        assert_eq!(on_clock(started, 0), started);
    }

    // spec: detection R6 recording R45
    #[test]
    fn a_runner_turned_off_does_nothing_more_and_clears_only_its_own_registration() {
        // A runner started, detection turned off, and on again: the first runner's generation is no longer current.
        let first = GENERATION.fetch_add(1, Ordering::SeqCst) + 1;
        GENERATION.fetch_add(1, Ordering::SeqCst);
        let newer = GENERATION.fetch_add(1, Ordering::SeqCst) + 1;
        let (sender, _receiver) = channel();
        *RUNNER.lock().unwrap() = Some(sender);
        assert!(
            current(first).is_none(),
            "the first runner's effects are fenced off"
        );
        assert!(current(newer).is_some());
        // Calendar R2: the first runner's late read leaves the newer runner's snapshot of the microphone's apps.
        publish(newer, &["Zoom"], true, vec![], AdmissionChange::Keep);
        publish(first, &["Teams"], false, vec![], AdmissionChange::Keep);
        assert_eq!(*HOLDING.lock().unwrap(), (newer, vec!["Zoom".to_string()]));
        // Recording R45: the running runner's open episode is a call, also while its app let go for a moment; once
        // detection is off or started again, it is none.
        assert!(in_call());
        publish(newer, &[], true, vec![], AdmissionChange::Keep);
        assert!(in_call(), "an episode within its grace");
        GENERATION.fetch_add(1, Ordering::SeqCst);
        assert!(!in_call());
        GENERATION.fetch_sub(1, Ordering::SeqCst);
        // The first runner's watch fails late: the newer runner keeps its registration.
        refused(&watch_error(), first);
        assert!(RUNNER.lock().unwrap().is_some());
        // The newer runner's own failure clears it.
        refused(&watch_error(), newer);
        assert!(RUNNER.lock().unwrap().is_none());
        assert!(!in_call(), "no call for a runner that failed");
    }

    // spec: detection R1 R4
    #[test]
    fn the_shared_config_names_native_apps_and_browsers_with_their_executables() {
        let config = config();
        assert!(config.sustain_seconds > 0 && config.sustain_seconds < config.grace_seconds);
        // R5: the cut lies before the stop, which comes `graceSeconds` after the let-go, and keeps a floor.
        assert!(config.stop_margin_seconds < config.grace_seconds);
        assert!(config.min_kept_seconds > config.stop_margin_seconds);
        assert!(config.call_min_seconds > config.sustain_seconds);
        assert!(prompt_ms() > 0);
        let rules = rules();
        // An app only the Mac has, as FaceTime and Safari, lists no executable.
        assert!(
            rules
                .apps
                .iter()
                .any(|app| app.browser && !app.windows.is_empty())
        );
        assert!(
            rules
                .apps
                .iter()
                .any(|app| !app.browser && !app.windows.is_empty())
        );
        for app in &rules.apps {
            for name in &app.windows {
                assert!(
                    !name.ends_with(".exe") && *name == name.to_lowercase(),
                    "{name}"
                );
            }
        }
    }

    // spec: calendar R2
    #[test]
    fn each_apps_link_hosts_are_bare_hosts() {
        let config = config();
        assert!(
            config
                .apps
                .iter()
                .any(|app| !app.browser && !app.link_hosts.is_empty())
        );
        assert!(
            config
                .apps
                .iter()
                .any(|app| app.browser && !app.link_hosts.is_empty())
        );
        for host in config.apps.iter().flat_map(|app| &app.link_hosts) {
            assert!(
                host.contains('.')
                    && *host == host.to_lowercase()
                    && !host.contains(['/', ':', ' ']),
                "{host}"
            );
        }
        let hosts = |name: &str| {
            &config
                .apps
                .iter()
                .find(|app| app.name == name)
                .unwrap()
                .link_hosts
        };
        assert_eq!(hosts("Zoom"), &["zoom.us"]);
        // A browser can hold any web meeting, so its host alone prefers none: its window's title decides.
        for browser in config.apps.iter().filter(|app| app.browser) {
            for host in ["Teams", "Zoom", "Webex"].into_iter().flat_map(hosts) {
                assert!(browser.link_hosts.contains(host), "{} {host}", browser.name);
            }
            assert!(browser.link_hosts.iter().any(|h| h == "meet.google.com"));
        }
    }

    // spec: detection R1 R4
    #[test]
    fn a_meeting_in_samsung_browser_is_a_browsers_offer() {
        // Samsung Browser for Windows holds the microphone in its own `samsunginternet.exe` during a web meeting.
        let rules = super::rules_for(false);
        assert_eq!(
            holding(&rules, &["SamsungInternet".into()]),
            ["Samsung Browser"]
        );
        let app = config()
            .apps
            .iter()
            .find(|app| app.name == "Samsung Browser")
            .unwrap();
        assert!(app.browser);
    }

    // spec: detection R1
    #[test]
    fn each_added_app_is_named_by_its_processes() {
        let rules = super::rules_for(false);
        for (process, app) in [
            ("CiscoJabber", "Cisco Jabber"),
            ("CallingShellApp", "Phone Link"),
            ("DiscordPTB", "Discord PTB"),
            ("browser", "Yandex Browser"),
            ("vkws-call-service", "VK WorkSpace"),
            // MTS Link's executable is `МТС Линк.exe`, a name in Cyrillic.
            ("МТС Линк", "MTS Link"),
        ] {
            assert_eq!(holding(&rules, &[process.into()]), [app], "{process}");
        }
        let yandex = config()
            .apps
            .iter()
            .find(|app| app.name == "Yandex Browser")
            .unwrap();
        assert!(yandex.browser);
        // A name another program that takes the microphone also runs as is not listed, as a native app's
        // automatic start would record it: Express Dictate's, Max's, and LINE's main window, which records voice messages.
        for other in ["express", "max", "line"] {
            assert!(holding(&rules, &[other.into()]).is_empty(), "{other}");
        }
    }

    // spec: detection R1
    #[test]
    fn a_macs_listed_helper_extends_its_apps_bundle_id() {
        // As the Mac checks it: another build of an app, with an id of its own, is an app of its own.
        for app in &config().apps {
            for id in app._mac.iter().skip(1) {
                assert!(
                    id == "com.apple.avconferenced" || id.starts_with(&format!("{}.", app._mac[0])),
                    "{}: {id}",
                    app.name
                );
            }
        }
    }

    // spec: calendar R2
    #[test]
    fn no_call_is_known_for_an_app_not_listed() {
        assert_eq!(call(Some("an app not listed")), (Vec::new(), Vec::new()));
        // Every window on this desktop is looked at, and read only; none is of a process that does not exist.
        assert!(window_titles(&["delia-no-such-process".into()]).is_empty());
        assert!(window_titles(&[]).is_empty());
    }

    // spec: calendar R2
    #[test]
    fn a_window_caption_is_read_whole_however_long() {
        let caption: Vec<u16> = "abc-defg-hij ".repeat(100).encode_utf16().collect();
        // As GetWindowTextW: copies what fits with room for the closing nul, and returns how many it copied.
        let read = |buffer: &mut [u16]| {
            let n = caption.len().min(buffer.len().saturating_sub(1));
            buffer[..n].copy_from_slice(&caption[..n]);
            n as i32
        };
        assert_eq!(whole(read), caption);
        assert!(whole(|_: &mut [u16]| 0).is_empty());
    }
}

#[cfg(test)]
mod continuation_gate_tests {
    use super::{
        Continuation, ContinuationDecision, ContinuationRetry, StopRequest, continuation_decision,
        continuation_retry, episode_in, rules, starts_unasked,
    };
    use delia_core::clock::Instant;

    #[test]
    fn new_note_requires_same_episode_current_call_and_unattended_consent_and_readiness() {
        let next = vec!["Next".to_string()];
        let other = vec!["Old".to_string()];
        let both = vec!["Old".to_string(), "Next".to_string()];
        use ContinuationDecision::*;
        assert_eq!(
            continuation_decision("Next", Some(&next), &next, true, true),
            Start
        );
        assert_eq!(
            continuation_decision("Next", Some(&next), &next, true, false),
            Finish
        );
        assert_eq!(
            continuation_decision("Next", Some(&next), &next, false, true),
            Finish
        );
        assert_eq!(
            continuation_decision("Next", Some(&[]), &next, true, true),
            Finish
        );
        assert_eq!(
            continuation_decision("Next", Some(&next), &[], true, true),
            Finish
        );
        assert_eq!(
            continuation_decision("Next", None, &next, true, true),
            Recheck
        );
        assert_eq!(
            continuation_decision("Next", Some(&other), &next, true, true),
            Recheck
        );
        assert_eq!(
            continuation_decision("Next", Some(&next), &both, true, true),
            Recheck
        );
    }

    #[test]
    fn incomplete_observation_cannot_be_used_to_authorize_an_unattended_offer() {
        assert!(!super::complete_observation(false, false));
        assert!(!super::complete_observation(false, true));
        assert!(!super::complete_observation(true, true));
        assert!(super::complete_observation(true, false));
    }

    #[test]
    fn uncertain_continuation_gets_one_timed_retry_then_only_external_wakes_and_one_notice() {
        assert_eq!(continuation_retry(false, false), ContinuationRetry::Once);
        assert_eq!(
            continuation_retry(true, false),
            ContinuationRetry::Defer { notify: true }
        );
        assert_eq!(
            continuation_retry(true, true),
            ContinuationRetry::Defer { notify: false }
        );
    }

    // spec: detection R5
    #[test]
    fn an_uncertain_continuation_is_decided_again_for_the_same_next_call_and_loses_no_change() {
        let mut continuation = Continuation::new(StopRequest {
            note: "n1".into(),
            left: Instant::now(),
            inferred: false,
            next: Some(("Teams".into(), Some(7))),
            pauses: Some(0),
            rules: rules(),
            generation: 1,
            retried: false,
            warned: false,
        });
        assert!(continuation.take_due().is_none(), "its first worker runs");
        continuation.retry("another note");
        assert!(continuation.take_due().is_none());
        continuation.retry("n1");
        let again = continuation.take_due().unwrap();
        assert_eq!(again.next, Some(("Teams".to_string(), Some(7))));
        assert!(again.retried && !again.warned);
        assert!(continuation.take_due().is_none(), "one worker at a time");
        // The microphone was let go of after that worker read it and before it said that it could not tell.
        continuation.changed();
        assert!(continuation.take_due().is_none());
        continuation.defer("n1");
        let last = continuation.take_due().unwrap();
        assert!(last.retried && last.warned);
        assert_eq!(last.next, Some(("Teams".to_string(), Some(7))));
        continuation.defer("n1");
        assert!(continuation.take_due().is_none(), "then only at a change");
        continuation.changed();
        assert!(continuation.take_due().is_some());
    }

    // spec: detection R4 R5
    #[test]
    fn a_next_call_in_a_browser_never_starts_without_a_click() {
        assert!(starts_unasked(&rules(), "Teams"));
        assert!(!starts_unasked(&rules(), "Chrome"));
        assert!(!starts_unasked(&rules(), "Unlisted"));
    }

    // spec: detection R4 R5
    #[test]
    fn an_incomplete_read_neither_confirms_an_episode_nor_ends_it() {
        assert_eq!(episode_in(None, "Teams", 7), None);
        let seen = [("Teams".to_string(), 7)];
        assert_eq!(episode_in(Some(&seen), "Teams", 7), Some(true));
        assert_eq!(episode_in(Some(&seen), "Teams", 8), Some(false));
        assert_eq!(episode_in(Some(&[]), "Teams", 7), Some(false));
    }
}

#[cfg(test)]
mod automatic_retry_tests {
    use super::*;

    fn offer() -> AutomaticOffer {
        AutomaticOffer {
            meeting: "Zoom".into(),
            generation: 1,
            episode: 10,
            consent: 2,
            recorder_revision: 3,
        }
    }

    fn snapshot() -> AdmissionSnapshot {
        AdmissionSnapshot {
            generation: 1,
            consent: 2,
            recorder_revision: 3,
            automatic: true,
            slot_free: true,
            complete: true,
            episode: Some(10),
        }
    }

    // spec: detection R4 R5 R6 R7
    #[test]
    fn temporary_readiness_and_incomplete_reads_get_one_delayed_retry_then_a_change() {
        let offer = offer();
        let fresh = vec![offer.meeting.clone()];
        assert_eq!(
            admission(&offer, Some(&fresh), false, true, true, true),
            Admission::Temporary
        );
        assert_eq!(
            admission(&offer, None, true, true, true, true),
            Admission::Temporary
        );
        assert_eq!(
            admission(&offer, Some(&fresh), true, false, true, true),
            Admission::Temporary
        );
        assert_eq!(
            admission(&offer, Some(&fresh), true, true, true, true),
            Admission::Start
        );

        let mut pending = PendingAutomatic::new(offer.clone());
        assert_eq!(
            pending.take_due(10, true),
            None,
            "initial worker owns this attempt"
        );
        pending.refused(10, 5);
        assert_eq!(pending.deadline, Some(15));
        assert_eq!(pending.take_due(14, true), None);
        assert_eq!(
            pending.take_due(15, false),
            None,
            "still not ready; no work"
        );
        assert_eq!(pending.deadline, None, "no busy loop");
        assert_eq!(pending.take_due(1000, true), None, "needs a real change");
        pending.changed();
        assert_eq!(pending.take_due(1001, true), Some(offer.clone()));
        assert_eq!(pending.take_due(1001, true), None, "one in-flight attempt");
        pending.refused(1001, 5);
        assert_eq!(pending.deadline, None, "no second timed retry");
        assert_eq!(pending.take_due(2000, true), None);
        pending.changed();
        assert_eq!(pending.take_due(2001, true), Some(offer));
        assert_eq!(pending.take_due(2002, true), None);
    }

    // spec: detection R4 R5 R6
    #[test]
    fn a_pending_attempt_cannot_survive_opt_out_a_new_runner_or_manual_slot_changes() {
        let offer = offer();
        let fresh = vec![offer.meeting.clone()];
        assert_eq!(
            admission(&offer, Some(&fresh), false, true, false, true),
            Admission::Cancel
        );
        assert_eq!(
            admission(&offer, None, true, true, true, false),
            Admission::Cancel
        );
        assert_eq!(
            admission(&offer, Some(&[]), false, true, true, true),
            Admission::Cancel
        );
        assert_eq!(
            admission(&offer, Some(&["Teams".into()]), true, true, true, true),
            Admission::Cancel
        );
        let pending = PendingAutomatic::new(offer);
        assert!(pending.still_current(snapshot()));
        for current in [
            AdmissionSnapshot {
                generation: 2,
                ..snapshot()
            },
            AdmissionSnapshot {
                consent: 3,
                ..snapshot()
            },
            AdmissionSnapshot {
                automatic: false,
                ..snapshot()
            },
            AdmissionSnapshot {
                recorder_revision: 4,
                ..snapshot()
            },
            AdmissionSnapshot {
                slot_free: false,
                ..snapshot()
            },
            AdmissionSnapshot {
                episode: None,
                ..snapshot()
            },
            AdmissionSnapshot {
                episode: Some(11),
                ..snapshot()
            },
        ] {
            assert!(!pending.still_current(current));
        }
        assert!(
            pending.still_current(AdmissionSnapshot {
                complete: false,
                episode: None,
                ..snapshot()
            }),
            "incomplete observation is unknown, not proof of the same episode"
        );
    }

    // spec: detection R2 R3 R4 R7
    #[test]
    fn only_the_original_sustained_episode_is_retried_without_a_duplicate_offer() {
        let rules = rules_for(false);
        let mut detector = Detector::default();
        let now = 10;
        let due = now + rules.sustain_ms;
        assert_eq!(detector.step(&rules, now, &["Zoom"], None, true), None);
        assert_eq!(
            detector.step(&rules, due, &["Zoom"], None, true),
            Some(Action::Start("Zoom".into()))
        );
        let mut pending = PendingAutomatic::new(offer());
        pending.refused(due, rules.sustain_ms);
        // A readiness or read failure didn't erase the offered flag or create another prompt.
        assert_eq!(
            detector.step_with_offers(&rules, due + 1, &["Zoom"], None, true, false),
            None
        );
        assert_eq!(detector.step(&rules, due + 2, &["Zoom"], None, true), None);
        assert!(pending.still_current(AdmissionSnapshot {
            episode: detector.episode_start("Zoom"),
            ..snapshot()
        }));
        pending.changed();
        assert_eq!(pending.take_due(due + 2, true), Some(offer()));
        assert_eq!(pending.take_due(due + 2, true), None);
        // A complete observation of the app gone disallows even a transient retry.
        let left = due + 3;
        assert_eq!(detector.step(&rules, left, &[], None, true), None);
        assert!(!pending.still_current(AdmissionSnapshot {
            episode: detector.episode_start("Zoom"),
            ..snapshot()
        }));
        let next = left + rules.grace_ms;
        assert_eq!(detector.step(&rules, next, &["Zoom"], None, true), None);
        assert_eq!(
            detector.step(&rules, next + rules.sustain_ms, &["Zoom"], None, true),
            Some(Action::Start("Zoom".into()))
        );
        assert_ne!(detector.episode_start("Zoom"), Some(pending.offer.episode));
        assert!(!pending.still_current(AdmissionSnapshot {
            episode: detector.episode_start("Zoom"),
            ..snapshot()
        }));
    }

    // spec: detection R3 R4 R5 R6
    #[test]
    fn a_newer_offer_invalidates_the_old_dispatched_retry_even_while_both_apps_hold() {
        let old = offer();
        let fresh = vec!["Zoom".into(), "Teams".into()];
        let mut pending = PendingAutomatic::new(old.clone());
        pending.refused(10, 5);
        let queued = pending.take_due(15, true).unwrap();
        let mut slot = AdmissionSlot(Some(old.clone()));
        assert!(slot.permits(&queued));
        // A later browser prompt atomically publishes a clear; the old worker still sees Zoom.
        slot.apply(AdmissionChange::Clear);
        assert_eq!(
            admission(&queued, Some(&fresh), true, true, true, true),
            Admission::Start
        );
        assert!(
            !slot.permits(&queued),
            "the additional fence forbids the old start"
        );
        assert!(!slot.consume(&queued));
        // Or a new native automatic offer wins; the old refusal cannot consume it.
        let newer = AutomaticOffer {
            meeting: "Teams".into(),
            episode: 20,
            ..old
        };
        slot.apply(AdmissionChange::Replace(newer.clone()));
        assert!(!slot.permits(&queued));
        assert!(!slot.consume(&queued));
        slot.apply(AdmissionChange::Keep);
        assert!(slot.permits(&newer));
        assert_eq!(
            admission(&newer, Some(&fresh), true, true, false, true),
            Admission::Cancel
        );
        assert_eq!(
            admission(&newer, Some(&fresh), true, true, true, true),
            Admission::Start
        );
        assert!(slot.consume(&newer));
        assert!(!slot.permits(&newer));
        assert!(!slot.consume(&newer), "no second admission");
    }
}
