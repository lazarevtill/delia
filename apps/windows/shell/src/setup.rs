//! The guided setup's executor (docs/specs/setup.md, design 7.11): the step list, what each step does and the
//! Tauri commands. `delia_core::setup::SetupRunner` decides which step starts; this file runs it and reports back.

use crate::strings::s;
use delia_audio::{OpenError, Probe, Source, probe};
use delia_core::log::log;
use delia_core::setup::{
    CaptureChecks, SetupEffect, SetupEvent, SetupRunner, StepDef, StepState, capture_checks,
    enough_disk,
};
#[cfg(any(windows, test))]
use delia_core::version::version_at_least;
use delia_net::{Http, NetError, install_set_until, set_installed};
use delia_store::{DataDir, free_bytes, load_setup_state, save_setup_state};
use serde::{Deserialize, Serialize};
use std::collections::BTreeMap;
use std::panic::{self, AssertUnwindSafe};
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicBool, AtomicU64, Ordering};
use std::sync::{Condvar, LazyLock, Mutex, MutexGuard, PoisonError};
use std::time::{Duration, Instant};
use tauri::{AppHandle, Emitter, Manager};
#[cfg(windows)]
use windows_sys::Wdk::System::SystemServices::RtlGetVersion;
#[cfg(windows)]
use windows_sys::Win32::System::SystemInformation::OSVERSIONINFOW;

/// Every setup step in definition order: its id, whether it needs the user, and the steps it depends on.
/// A new step goes here and into `run_step`; a step that downloads a model set goes into `model_set` instead.
/// The device tests come before the model steps, which hold their slots while they wait to download (R17), and the
/// small diarizer comes first among the models, so a note made meanwhile still tells voices apart.
const AI_ASSISTANTS: &str = "ai-assistants";
// A completed marker preserves an unanswered invitation across launches, while an old fully set-up installation
// migrates to Skipped without reopening first-run setup. It is not a visible step or a model dependency.
const ASSISTANTS_INTRODUCED: &str = "ai-assistants-introduced";

const STEPS: &[(&str, bool, &[&str])] = &[
    ("os-version", false, &[]),
    ("disk-space", false, &[]),
    ("mic-test", false, &[]),
    ("system-audio-test", false, &[]),
    ("model-diarizer", false, &["disk-space"]),
    ("model-parakeet", false, &["disk-space"]),
    (AI_ASSISTANTS, true, &[]),
];

/// The model set a step installs: the set `shared/config/speech.json` names for the engine and for the diarizer, so
/// setup installs the set that Record and the runner look for.
fn model_set(id: &str) -> Option<&'static str> {
    match id {
        "model-parakeet" => Some(delia_speech::model_set()),
        "model-diarizer" => Some(delia_speech::diarizer_set()),
        _ => None,
    }
}

/// The step that installs the engine's model set.
pub(crate) fn engine_step() -> &'static str {
    STEPS
        .iter()
        .map(|&(id, ..)| id)
        .find(|&id| model_set(id) == Some(delia_speech::model_set()))
        .expect("the engine has a model step")
}

/// R17: the model downloads, one set at a time.
#[derive(Default)]
struct DownloadQueue {
    state: Mutex<Downloads>,
    turn: Condvar,
}

#[derive(Default)]
struct Downloads {
    /// The sets whose worker waits for its turn, one entry per worker: the engine's set can have two, its step's and
    /// the background download's (speech R12).
    queued: Vec<&'static str>,
    /// Whether a set is downloading.
    busy: bool,
    /// The sets notes need, the most recently needed first.
    preferred: Vec<&'static str>,
}

/// A set's turn to download. The next set's turn comes when it drops, also when the step panics.
struct Turn<'a>(&'a DownloadQueue);

impl DownloadQueue {
    /// R17: `set`'s step is starting. Setup queues every set it starts before any worker runs, so the order of the
    /// workers' threads never decides which set downloads first.
    fn enqueue(&self, set: &'static str) {
        self.lock().queued.push(set);
    }

    /// R17: waits until the queued `set` is the next to download, and holds the turn until the result drops.
    fn take_turn(&self, set: &'static str) -> Turn<'_> {
        let mut downloads = self.lock();
        while downloads.busy || next_download(&downloads.queued, &downloads.preferred) != Some(set)
        {
            downloads = self
                .turn
                .wait(downloads)
                .unwrap_or_else(PoisonError::into_inner);
        }
        leave(&mut downloads.queued, set);
        downloads.busy = true;
        Turn(self)
    }

    /// R17: `set`'s worker never started, so its step failed: the set leaves the queue and the next one takes the turn.
    fn dequeue(&self, set: &'static str) {
        leave(&mut self.lock().queued, set);
        self.turn.notify_all();
    }

    /// R17: a note needs `set`, so it downloads next.
    fn prefer(&self, set: &'static str) {
        let mut downloads = self.lock();
        downloads.preferred.retain(|preferred| *preferred != set);
        downloads.preferred.insert(0, set);
        self.turn.notify_all();
    }

    /// A list change cannot stop halfway, so a poisoned lock still holds a consistent queue.
    fn lock(&self) -> MutexGuard<'_, Downloads> {
        self.state.lock().unwrap_or_else(PoisonError::into_inner)
    }
}

impl Drop for Turn<'_> {
    fn drop(&mut self) {
        self.0.lock().busy = false;
        self.0.turn.notify_all();
    }
}

/// One worker's entry for `set` leaves the queue; another worker's for the same set stays.
fn leave(queued: &mut Vec<&'static str>, set: &'static str) {
    if let Some(i) = queued.iter().position(|queued| *queued == set) {
        queued.remove(i);
    }
}

/// R17: the queued set that downloads next: the one notes needed most recently, else the first in definition order,
/// the set that reads Chinese (speech R14), which has no step, last.
fn next_download(queued: &[&'static str], preferred: &[&'static str]) -> Option<&'static str> {
    let in_order = STEPS
        .iter()
        .filter_map(|&(id, ..)| model_set(id))
        .chain([delia_speech::chinese_set()]);
    preferred
        .iter()
        .copied()
        .chain(in_order)
        .find(|set| queued.contains(set))
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
pub(crate) struct Config {
    max_parallel: usize,
    min_free_disk_bytes: u64,
    #[cfg_attr(target_os = "linux", allow(dead_code))]
    min_versions: MinVersions,
    progress_interval_ms: u64,
    /// R19: Settings > Apps > Startup, where Windows keeps the user's own launch-at-login switch.
    #[cfg_attr(target_os = "linux", allow(dead_code))]
    pub(crate) startup_apps_uri: String,
    /// R20: Settings > Privacy & security > Microphone.
    #[cfg_attr(target_os = "linux", allow(dead_code))]
    pub(crate) microphone_settings_uri: String,
}

#[derive(Deserialize)]
struct MinVersions {
    #[cfg_attr(target_os = "linux", allow(dead_code))]
    windows: String,
}

pub(crate) static CONFIG: LazyLock<Config> = LazyLock::new(|| {
    serde_json::from_str(include_str!("../../../../shared/config/setup.json"))
        .expect("shared/config/setup.json is valid; a test parses it")
});

static HTTP: LazyLock<Http> = LazyLock::new(Http::new);

/// One step as the UI shows it; `state` is a fixture state name.
#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
pub struct StepView {
    id: String,
    state: String,
    reason: Option<String>,
    needs_user: bool,
    /// The share done, from 0 to 1, of a running step that reports it.
    progress: Option<f64>,
}

/// The payload of `setup-changed`: every step, and the event's number, which starts at 1 and grows with each
/// change. Events can reach the window out of order; the window keeps the list with the highest number.
#[derive(Clone, Serialize)]
struct SetupChanged<'a> {
    seq: u64,
    steps: &'a [StepView],
}

pub struct Setup {
    runner: Mutex<SetupRunner>,
    mic_recheck: AtomicBool,
    /// Recording R36: that new probe waits, as the recording is paused and opens no device until Resume.
    mic_held: AtomicBool,
    /// The number of the last `setup-changed` event. It only grows while `runner` is locked, so the numbers
    /// follow the order of the changes.
    sent: AtomicU64,
    /// The last progress of each running step that reports it. Locked only while `runner` is.
    progress: Mutex<BTreeMap<String, f64>>,
    /// Speech R12, R14: the share of the speech set downloaded in the background, while it downloads. Locked only while
    /// `runner` is.
    update: Mutex<Option<f64>>,
    /// Speech R12, recording R45: that download's stop, and whether a call held or stopped it, so it starts again once
    /// the call ends.
    update_stop: AtomicBool,
    update_called: AtomicBool,
    dir: DataDir,
    /// False when the saved state could not be read at launch: saving would lose its done and skipped steps, so this
    /// launch leaves the file as it is (R7).
    writable: bool,
    downloads: DownloadQueue,
}

impl Setup {
    /// The runner of `launch_runner` over the saved state (R7, R15), with the sets the engine's set replaces deleted
    /// once it is installed (speech R12); it fails only on an invalid step list (R10).
    pub fn new(dir: DataDir) -> Result<Setup, String> {
        let (saved, writable) = match load_setup_state(&dir) {
            Ok(saved) => (saved, true),
            Err(e) => {
                log(
                    "could not read the setup state, so this launch does not save it",
                    &[("error", &e)],
                );
                (BTreeMap::new(), false)
            }
        };
        let models = models_dir(dir.root());
        let runner = launch_runner(&saved, |set| set_installed(&models, set))?;
        remove_replaced(&models);
        Ok(Setup {
            runner: Mutex::new(runner),
            mic_recheck: AtomicBool::new(false),
            mic_held: AtomicBool::new(false),
            sent: AtomicU64::new(0),
            progress: Mutex::new(BTreeMap::new()),
            update: Mutex::new(None),
            update_stop: AtomicBool::new(false),
            update_called: AtomicBool::new(false),
            dir,
            writable,
            downloads: DownloadQueue::default(),
        })
    }

    pub fn is_complete(&self) -> bool {
        self.lock().is_complete()
    }

    /// The optional invitation does not hold background downloads or login registration.
    pub(crate) fn technical_complete(&self) -> bool {
        technical_complete(&self.lock().states())
    }

    /// Setup readiness for unattended capture is independent of model/assistant readiness.
    pub(crate) fn capture_ready(&self, call_sound: bool) -> bool {
        self.capture_checks(call_sound) == CaptureChecks::Ready
    }

    fn capture_checks(&self, call_sound: bool) -> CaptureChecks {
        let runner = self.lock();
        if self.mic_recheck.load(Ordering::SeqCst) {
            CaptureChecks::Waiting
        } else {
            capture_checks(&runner.states(), call_sound)
        }
    }

    /// Recording R36: no device opens while the recording is paused, so a new probe is held until Resume or its end.
    fn held(&self) -> bool {
        if !self.mic_recheck.load(Ordering::SeqCst) || !crate::detection::recording_paused() {
            return false;
        }
        self.mic_held.store(true, Ordering::SeqCst);
        // A Resume just now may have looked before the line above.
        crate::detection::recording_paused()
    }

    /// A changed selected source or restored permission requires a fresh probe, not the previous source's result.
    /// A probe already running finishes first, then one new probe is scheduled before readiness is announced.
    pub(crate) fn mark_microphone_changed(&self) {
        self.mic_recheck.store(true, Ordering::SeqCst);
    }

    pub(crate) fn recheck_microphone(&self, app: &AppHandle) {
        self.mark_microphone_changed();
        self.apply(app, SetupEvent::Start);
    }

    pub(crate) fn microphone_denied(&self, app: &AppHandle) {
        let was_ready = self
            .lock()
            .states()
            .iter()
            .any(|(id, state)| id == "mic-test" && *state == StepState::Done);
        if was_ready {
            self.recheck_microphone(app);
        }
    }

    /// R17: a note records or waits while the engine is missing, so its set downloads next.
    pub fn prefer(&self) {
        self.downloads.prefer(delia_speech::model_set());
    }

    /// R20: retries the step when it has failed. Any other state is left alone, so a check that finds nothing to
    /// retry saves and sends nothing.
    pub(crate) fn retry_failed(&self, app: &AppHandle, id: &str) {
        let failed = self
            .lock()
            .states()
            .iter()
            .any(|(step, state)| step == id && matches!(state, StepState::Failed(_)));
        if failed {
            self.apply(app, SetupEvent::Retry(id.to_string()));
        }
    }

    fn view(&self) -> Vec<StepView> {
        let runner = self.lock();
        view(&runner.states(), &self.progress(), *self.update())
    }

    /// Speech R12: the engine's set downloading in the background, its share or none once it ended, sent with
    /// `setup-changed`.
    fn report_update(&self, app: &AppHandle, share: Option<f64>) {
        let runner = self.lock();
        *self.update() = share;
        self.send(app, &runner.states());
    }

    /// Applies one event, saves the state, sends `setup-changed`, and starts each step the runner asks for on its own
    /// thread, which reports back with `Finished` or `Failed`, also when the step panics; a step whose thread cannot
    /// start fails at once. Then the notes hear of it, so a note waiting for an engine that just landed runs
    /// (recording R30), and while setup is complete, launch at login is registered or kept on the running exe (R18).
    pub fn apply(&self, app: &AppHandle, event: SetupEvent) -> Vec<StepView> {
        let (mut view, mut unstarted) = self.apply_locked(app, event);
        // A step whose thread could not start fails as its thread would have reported it, after the runner lock.
        while let Some(failed) = unstarted.pop() {
            let (next, more) = self.apply_locked(app, failed);
            view = next;
            unstarted.extend(more);
        }
        // After the runner lock: the notes take their own locks, and may ask setup about a step.
        if let Some(notes) = app.try_state::<crate::notes::NotesState>() {
            notes.notes.engines_changed();
        }
        // R18, at launch too, through `Start`.
        // Readiness is rechecked by the detector after setup releases its runner lock.
        crate::detection::setup_changed();
        if self.technical_complete() {
            crate::login::setup_complete(app);
            // Summary R30: the file the engine on this PC writes with downloads by itself, after the speech sets.
            crate::local_download::start(app);
            // Speech R12, R14: so do the speech set that replaces an installed one and the one that reads Chinese.
            self.update_engine(app);
        }
        view
    }

    /// Applies one event under the runner lock; returns the view and a `Failed` for each step whose thread did not
    /// start.
    fn apply_locked(&self, app: &AppHandle, event: SetupEvent) -> (Vec<StepView>, Vec<SetupEvent>) {
        let mut runner = self.lock();
        let mut effects = runner.handle(event);
        if !self.held() {
            effects.extend(recheck_microphone_step(&mut runner, &self.mic_recheck));
        }
        let states = runner.states();
        let mut persisted = states.clone();
        persisted.push((ASSISTANTS_INTRODUCED.to_string(), StepState::Done));
        // The saved result is of another microphone until the new probe ran, so a launch before that probes again.
        if self.mic_recheck.load(Ordering::SeqCst) {
            persisted.retain(|(id, _)| id != "mic-test");
        }
        if self.writable
            && let Err(e) = save_setup_state(&self.dir, &persisted)
        {
            log("could not save the setup state", &[("error", &e)]);
        }
        self.progress().retain(|id, _| {
            states
                .iter()
                .any(|(s, state)| s == id && *state == StepState::Running)
        });
        let view = self.send(app, &states);
        for SetupEffect::StartStep(id) in &effects {
            if let Some(set) = model_set(id) {
                self.downloads.enqueue(set);
            }
        }
        let mut unstarted = Vec::new();
        for SetupEffect::StartStep(id) in effects {
            let app = app.clone();
            let step = id.clone();
            let started = std::thread::Builder::new().spawn(move || {
                let setup = app.state::<Setup>();
                let event = run_caught(id, |id| {
                    // R17: one model download at a time, the set a note needs first.
                    let _turn = model_set(id).map(|set| setup.downloads.take_turn(set));
                    run_step(id, setup.dir.root(), &mut |share| {
                        setup.report(&app, id, share)
                    })
                });
                setup.apply(&app, event);
            });
            if let Err(e) = started {
                log("could not start a setup step", &[("error", &e)]);
                if let Some(set) = model_set(&step) {
                    self.downloads.dequeue(set);
                }
                unstarted.push(SetupEvent::Failed(step, s::setup_fail_crashed()));
            }
        }
        (view, unstarted)
    }

    /// A running step's progress, from 0 to 1, sent with `setup-changed`.
    fn report(&self, app: &AppHandle, id: &str, share: f64) {
        let runner = self.lock();
        self.progress().insert(id.to_string(), share);
        self.send(app, &runner.states());
    }

    /// Sends `setup-changed` with the next number; the caller holds the runner lock.
    fn send(&self, app: &AppHandle, states: &[(String, StepState)]) -> Vec<StepView> {
        let view = view(states, &self.progress(), *self.update());
        let seq = self.sent.fetch_add(1, Ordering::Relaxed) + 1;
        if app
            .emit("setup-changed", SetupChanged { seq, steps: &view })
            .is_err()
        {
            log("could not send setup-changed", &[]);
        }
        view
    }

    /// The runner changes state only inside `handle`, which cannot panic halfway, so even a poisoned lock holds
    /// a consistent runner; setup keeps working instead of the app crashing.
    fn lock(&self) -> MutexGuard<'_, SetupRunner> {
        self.runner.lock().unwrap_or_else(PoisonError::into_inner)
    }

    /// A map insert or retain cannot stop halfway either.
    fn progress(&self) -> MutexGuard<'_, BTreeMap<String, f64>> {
        self.progress.lock().unwrap_or_else(PoisonError::into_inner)
    }

    fn update(&self) -> MutexGuard<'_, Option<f64>> {
        self.update.lock().unwrap_or_else(PoisonError::into_inner)
    }
}

impl Setup {
    /// Recording R45: a call started: the speech set downloading stops, keeping its bytes, also while it checks a
    /// `.part` (models R5), and starts again once the call ends.
    pub(crate) fn call_started(&self) {
        let _runner = self.lock();
        if self.update().is_some() {
            self.update_called.store(true, Ordering::SeqCst);
            self.update_stop.store(true, Ordering::SeqCst);
        }
    }

    /// Recording R45: the call ended: the speech set a call held or stopped starts again; one that failed or ended
    /// otherwise waits for the next launch.
    pub(crate) fn call_ended(&self, app: &AppHandle) {
        if self.resumes_after_call() {
            self.update_engine(app);
        }
    }

    /// Recording R45: whether a download a call held or stopped is to start again now: no longer in flight, and once.
    fn resumes_after_call(&self) -> bool {
        let _runner = self.lock();
        self.update().is_none() && self.update_called.swap(false, Ordering::SeqCst)
    }

    /// Speech R12, R14: once setup is complete, at launch or when it completes, as the file of the engine on this PC
    /// (summary R30), the speech set `wanted_set` names downloads in the background, one set at a time with setup's
    /// (R17), only while the connection is not metered, by summary R30's look at its cost, and no call is on (recording
    /// R45). Its share shows on the engine's done step; once the engine's set is in place, the replaced set goes, and
    /// the next set wanted starts. It is looked at again when its turn comes. One that fails, or stops
    /// as the connection turns metered, goes on at the next launch, from its `.part` (models R5); one a call held or
    /// stopped, once the call ends.
    fn update_engine(&self, app: &AppHandle) {
        let models = models_dir(self.dir.root());
        let set = {
            let runner = self.lock();
            let call = crate::call::on();
            if self.update().is_some() {
                return;
            }
            let Some(wanted) = self.wanted_now(&runner, &models, call) else {
                // Recording R45: one only the call holds back starts once it ends.
                if call && self.wanted_now(&runner, &models, false).is_some() {
                    self.update_called.store(true, Ordering::SeqCst);
                }
                return;
            };
            // In flight from here, so a second start finds it, and the step shows it while it waits for its turn.
            *self.update() = Some(0.0);
            self.update_stop.store(false, Ordering::SeqCst);
            self.update_called.store(false, Ordering::SeqCst);
            self.send(app, &runner.states());
            wanted
        };
        self.downloads.enqueue(set);
        let worker = app.clone();
        let started = std::thread::Builder::new()
            .name("delia-speech-update".into())
            .spawn(move || {
                let setup = worker.state::<Setup>();
                let mut watch = crate::local_download::CostWatch::new();
                let installed = {
                    let _turn = setup.downloads.take_turn(set);
                    // The connection, setup or a call may have changed while it waited.
                    let call = crate::call::on();
                    if call {
                        setup.update_called.store(true, Ordering::SeqCst);
                    }
                    let allowed = setup.wanted_now(&setup.lock(), &models, call) == Some(set);
                    allowed.then(|| {
                        install_model(&models, set, &setup.update_stop, &mut |share| {
                            if watch.turned_metered() {
                                setup.update_stop.store(true, Ordering::SeqCst);
                            }
                            setup.report_update(&worker, Some(share))
                        })
                    })
                };
                let done = matches!(installed, Some(Ok(())));
                match installed {
                    Some(Ok(())) if set == delia_speech::model_set() => remove_replaced(&models),
                    Some(Ok(())) => {}
                    _ if setup.update_called.load(Ordering::SeqCst) => {}
                    _ => log(
                        "the speech model set did not download; it goes on at the next launch",
                        &[],
                    ),
                }
                setup.report_update(&worker, None);
                if done {
                    setup.update_engine(&worker);
                }
                // Recording R45: a call that ended while this one stopped found it still in flight.
                if !crate::call::on() {
                    setup.call_ended(&worker);
                }
            });
        if started.is_err() {
            self.downloads.dequeue(set);
            self.report_update(app, None);
            log("could not start the speech model set's download", &[]);
        }
    }

    /// `wanted_set` now, with the runner its caller holds, and whether a call is on (recording R45).
    fn wanted_now(&self, runner: &SetupRunner, models: &Path, call: bool) -> Option<&'static str> {
        let step = runner
            .states()
            .into_iter()
            .find(|(id, _)| id == engine_step())
            .map(|(_, state)| state);
        wanted_set(
            technical_complete(&runner.states()),
            step.as_ref(),
            |set| set_installed(models, set),
            free_bytes(self.dir.root()).ok(),
            call,
            crate::local_download::metered,
        )
    }
}

/// Speech R12, R14: the speech set that downloads by itself: the engine's while only one it replaces is installed, then
/// the one that reads Chinese. Only when setup is complete with the engine's step done, the data folder's volume has the
/// free space setup's `disk-space` step asks, no `call` is on (recording R45), and Windows says the connection is not
/// metered (summary R30).
fn wanted_set(
    complete: bool,
    engine_step: Option<&StepState>,
    installed: impl Fn(&str) -> bool,
    free: Option<u64>,
    call: bool,
    metered: impl FnOnce() -> Option<bool>,
) -> Option<&'static str> {
    let set = [delia_speech::model_set(), delia_speech::chinese_set()]
        .into_iter()
        .find(|set| !installed(set))?;
    (complete
        && engine_step == Some(&StepState::Done)
        && delia_speech::engine_installed(&installed)
        && free.is_some_and(|free| enough_disk(free, CONFIG.min_free_disk_bytes))
        && !call
        && metered() == Some(false))
    .then_some(set)
}

/// A recorder report: a new microphone probe held during a pause runs once the recording goes on or ended.
pub(crate) fn recorder(app: &AppHandle) {
    let Some(setup) = app.try_state::<Setup>() else {
        return;
    };
    if setup.mic_held.load(Ordering::SeqCst)
        && !crate::detection::recording_paused()
        && setup.mic_held.swap(false, Ordering::SeqCst)
    {
        let app = app.clone();
        tauri::async_runtime::spawn_blocking(move || {
            app.state::<Setup>().apply(&app, SetupEvent::Start);
        });
    }
}

fn recheck_microphone_step(runner: &mut SetupRunner, pending: &AtomicBool) -> Vec<SetupEffect> {
    let state = runner
        .states()
        .into_iter()
        .find(|(id, _)| id == "mic-test")
        .map(|(_, state)| state);
    let event = match state {
        Some(StepState::Done | StepState::Skipped) => SetupEvent::Rerun("mic-test".into()),
        Some(StepState::Failed(_)) => SetupEvent::Retry("mic-test".into()),
        _ => return Vec::new(),
    };
    if pending.swap(false, Ordering::SeqCst) {
        runner.handle(event)
    } else {
        Vec::new()
    }
}

pub(crate) fn technical_complete(states: &[(String, StepState)]) -> bool {
    STEPS
        .iter()
        .filter(|&&(id, ..)| id != AI_ASSISTANTS)
        .all(|&(id, ..)| {
            states.iter().any(|(step, state)| {
                step == id && matches!(state, StepState::Done | StepState::Skipped)
            })
        })
}

fn defs() -> Vec<StepDef> {
    STEPS
        .iter()
        .map(|&(id, needs_user, depends_on)| StepDef {
            id: id.to_string(),
            needs_user,
            depends_on: depends_on.iter().map(|d| d.to_string()).collect(),
        })
        .collect()
}

/// `states` comes from the runner, in definition order, so it lines up with `STEPS`.
/// The engine's done step carries the share of its set downloading in the background, `update` (speech R12).
fn view(
    states: &[(String, StepState)],
    progress: &BTreeMap<String, f64>,
    update: Option<f64>,
) -> Vec<StepView> {
    states
        .iter()
        .zip(STEPS)
        .map(|((id, state), &(_, needs_user, _))| StepView {
            id: id.clone(),
            state: match state {
                StepState::Pending => "pending",
                StepState::Running => "running",
                StepState::WaitingForUser => "waitingForUser",
                StepState::Done => "done",
                StepState::Failed(_) => "failed",
                StepState::Skipped => "skipped",
            }
            .to_string(),
            reason: match state {
                StepState::Failed(reason) => Some(reason.clone()),
                _ => None,
            },
            needs_user,
            progress: match state {
                StepState::Running => progress.get(id).copied(),
                StepState::Done if id == engine_step() => update,
                _ => None,
            },
        })
        .collect()
}

/// R15: the model steps saved as done whose set is not installed; for the engine, with no set notes can use, neither
/// its own nor one it replaces, which notes use while its own downloads in the background (speech R12).
fn steps_to_rerun(
    saved: &BTreeMap<String, StepState>,
    installed: impl Fn(&str) -> bool,
) -> Vec<String> {
    let usable = |set: &str| {
        if set == delia_speech::model_set() {
            delia_speech::engine_installed(&installed)
        } else {
            installed(set)
        }
    };
    STEPS
        .iter()
        .map(|&(id, ..)| id)
        .filter(|&id| {
            saved.get(id) == Some(&StepState::Done) && model_set(id).is_some_and(|set| !usable(set))
        })
        .map(str::to_string)
        .collect()
}

/// The runner at launch: over the saved state (R7), with each model step of `steps_to_rerun` run again (R15).
pub(crate) fn launch_runner(
    saved: &BTreeMap<String, StepState>,
    installed: impl Fn(&str) -> bool,
) -> Result<SetupRunner, String> {
    let mut saved = saved.clone();
    let states = saved
        .iter()
        .map(|(id, state)| (id.clone(), state.clone()))
        .collect::<Vec<_>>();
    if !saved.contains_key(AI_ASSISTANTS)
        && !saved.contains_key(ASSISTANTS_INTRODUCED)
        && technical_complete(&states)
    {
        saved.insert(AI_ASSISTANTS.to_string(), StepState::Skipped);
    }
    let mut runner = SetupRunner::new(defs(), CONFIG.max_parallel, &saved)?;
    for id in steps_to_rerun(&saved, installed) {
        runner.handle(SetupEvent::Rerun(id));
    }
    Ok(runner)
}

fn models_dir(data_dir: &Path) -> PathBuf {
    data_dir.join("models")
}

/// Runs one step body and returns the event that reports it back. A panic fails the step with
/// `setup.fail.crashed`, so the step never stays `running` with its slot taken.
fn run_caught(id: String, body: impl FnOnce(&str) -> Result<(), String>) -> SetupEvent {
    // AssertUnwindSafe: after a panic only `id` is used, and it is never mutated.
    match panic::catch_unwind(AssertUnwindSafe(|| body(&id))) {
        Ok(Ok(())) => SetupEvent::Finished(id),
        Ok(Err(reason)) => SetupEvent::Failed(id, reason),
        Err(_) => SetupEvent::Failed(id, s::setup_fail_crashed()),
    }
}

/// Runs one automatic step; the error is the reason the step shows. A step that reports progress passes the share
/// done, from 0 to 1.
fn run_step(id: &str, data_dir: &Path, progress: &mut dyn FnMut(f64)) -> Result<(), String> {
    if let Some(set) = model_set(id) {
        let models = models_dir(data_dir);
        install_model(&models, set, &AtomicBool::new(false), progress)?;
        if set == delia_speech::model_set() {
            remove_replaced(&models);
        }
        return Ok(());
    }
    match id {
        "os-version" => check_platform(),
        "disk-space" => check_disk(
            free_bytes(data_dir).map_err(|e| e.to_string())?,
            CONFIG.min_free_disk_bytes,
        ),
        "mic-test" => test_microphone(crate::permissions::microphone_denied(), || {
            probe(Source::Microphone, delia_audio::config().probe_seconds)
        }),
        "system-audio-test" => test_device(Source::System),
        _ => unreachable!("{id} is not in STEPS"),
    }
}

/// R16: opens the source for `probeSeconds` on this step's thread, keeping no audio.
fn test_device(source: Source) -> Result<(), String> {
    let result = probe(source, delia_audio::config().probe_seconds);
    probe_reason(source, &result).map_or(Ok(()), Err)
}

/// R16, R20: the microphone's test. With access off in Windows' privacy settings it fails with the card's text and
/// never opens the device.
fn test_microphone(
    denied: bool,
    probe: impl FnOnce() -> Result<Probe, OpenError>,
) -> Result<(), String> {
    if denied {
        return Err(s::permissions_mic_denied());
    }
    probe_reason(Source::Microphone, &probe()).map_or(Ok(()), Err)
}

/// R16: why a device test failed. The microphone must open and send audio that is not all exact digital silence, which
/// a muted microphone sends; the loopback must only open, because it sends nothing while nothing plays.
fn probe_reason(source: Source, result: &Result<Probe, OpenError>) -> Option<String> {
    match (source, result) {
        // The text adds its own full stop after the cause.
        (Source::Microphone, Err(e)) => {
            Some(s::setup_fail_mic(open_cause(e).trim_end_matches('.')))
        }
        (Source::Microphone, Ok(probe)) if !probe.received => Some(s::setup_fail_mic_silent(
            &delia_audio::config().probe_seconds.to_string(),
        )),
        (Source::Microphone, Ok(probe)) if probe.peak == 0.0 => Some(s::setup_fail_mic_muted()),
        (Source::System, Err(e)) => Some(s::setup_fail_system_audio(&open_cause(e))),
        _ => None,
    }
}

/// Why a device did not open, in the user's language; what the device or Windows said stays as they said it.
fn open_cause(error: &OpenError) -> String {
    match error {
        OpenError::NoDevice => s::audio_cause_no_device(),
        #[cfg(target_os = "linux")]
        OpenError::AccessDenied => s::audio_cause_denied(),
        #[cfg(target_os = "linux")]
        OpenError::Server => s::audio_cause_server(),
        OpenError::NoAnswer(ms) => s::audio_cause_no_answer(&ms.to_string()),
        OpenError::Format(format) => s::audio_cause_format(format),
        OpenError::Device(text) => text.clone(),
    }
}

/// Speech R12: the sets the engine's set replaces go once it is installed, which its step verified; a deletion that
/// fails is logged and tried again at the next launch.
fn remove_replaced(models: &Path) {
    if let Err(e) = delia_speech::remove_replaced_sets(models) {
        log(
            "could not delete the speech model set the engine's replaces",
            &[("error", &e)],
        );
    }
}

/// Downloads a model set through `delia-net`, reporting progress at most every `progressIntervalMs`, until `stop` is
/// set, which keeps the bytes so far (models R5).
fn install_model(
    models: &Path,
    set: &str,
    stop: &AtomicBool,
    progress: &mut dyn FnMut(f64),
) -> Result<(), String> {
    let every = Duration::from_millis(CONFIG.progress_interval_ms);
    let mut last: Option<Instant> = None;
    let mut report = |done: u64, total: u64| {
        if total > 0 && last.is_none_or(|t| t.elapsed() >= every) {
            last = Some(Instant::now());
            progress(done as f64 / total as f64);
        }
    };
    install_set_until(&HTTP, models, set, &mut report, stop).map_err(|e| download_failed(&e))
}

/// Why a model download failed, in the user's words; the download of the engine on this PC says it the same way.
pub(crate) fn download_failed(error: &NetError) -> String {
    match error {
        NetError::Checksum { file } => s::setup_fail_checksum(file),
        NetError::Redirect { from, to } => s::setup_fail_redirect(from, to),
        NetError::Status(code) => {
            s::setup_fail_download(&s::download_error_status(&code.to_string()))
        }
        NetError::TooManyRedirects { max } => {
            s::setup_fail_download(&s::download_error_redirects(&max.to_string()))
        }
        NetError::TooLong { file } => s::setup_fail_download(&s::download_error_too_long(file)),
        // What the network or the disk said, as it said it.
        NetError::Io(text) | NetError::Network(text) => s::setup_fail_download(text),
        // Setup never stops a download; a stopped one is shown as it waits, not as a failure (summary R30).
        NetError::Stopped => s::setup_fail_download(&error.to_string()),
    }
}

/// `10.0.<build>`. `RtlGetVersion`, unlike `GetVersionEx`, reports the real version whatever the app manifest says.
#[cfg(windows)]
fn windows_version() -> Result<String, String> {
    let mut info = OSVERSIONINFOW {
        dwOSVersionInfoSize: size_of::<OSVERSIONINFOW>() as u32,
        ..Default::default()
    };
    // SAFETY: `info` is a valid OSVERSIONINFOW with its size field set, as the call requires.
    let status = unsafe { RtlGetVersion(&mut info) };
    if status != 0 {
        return Err(s::setup_fail_os_unknown(&format!(
            "NTSTATUS {status:#010x}"
        )));
    }
    Ok(format!(
        "{}.{}.{}",
        info.dwMajorVersion, info.dwMinorVersion, info.dwBuildNumber
    ))
}

/// R11: the running version against the lowest one `os-version` accepts.
#[cfg(any(windows, test))]
fn check_os(actual: &str, min: &str) -> Result<(), String> {
    match version_at_least(actual, min) {
        Some(true) => Ok(()),
        Some(false) => Err(s::setup_fail_os("Windows", min, actual)),
        None => Err(s::setup_fail_os_unknown(actual)),
    }
}

/// R12: the free bytes against the minimum.
fn check_disk(free: u64, min: u64) -> Result<(), String> {
    if enough_disk(free, min) {
        Ok(())
    } else {
        Err(s::setup_fail_disk(&gb(min), &gb(free)))
    }
}

/// How often a download reports its progress (`progressIntervalMs`).
pub(crate) fn progress_interval() -> Duration {
    Duration::from_millis(CONFIG.progress_interval_ms)
}

/// Decimal gigabytes to one decimal, rounded down, so a shortfall never reads as enough.
pub(crate) fn gb(bytes: u64) -> String {
    s::unit_gigabytes(
        &(bytes / 1_000_000_000).to_string(),
        &(bytes / 100_000_000 % 10).to_string(),
    )
}

// The commands run off the main thread (`async`): they wait for the lock, and a change saves the state to disk.

#[tauri::command(async)]
pub fn setup_view(app: AppHandle) -> Vec<StepView> {
    app.state::<Setup>().view()
}

/// R13: whether calls may be offered and recorded automatically now, for the page's line about it.
#[tauri::command(async)]
pub fn setup_capture(app: AppHandle) -> &'static str {
    let call_sound = {
        let notes = app.state::<crate::notes::NotesState>();
        notes.settings.lock().unwrap().record_call_sound
    };
    match app.state::<Setup>().capture_checks(call_sound) {
        CaptureChecks::Ready => "ready",
        CaptureChecks::Waiting => "waiting",
        CaptureChecks::Blocked => "blocked",
    }
}

#[tauri::command(async)]
pub fn setup_retry(app: AppHandle, id: String) -> Vec<StepView> {
    app.state::<Setup>().apply(&app, SetupEvent::Retry(id))
}

#[tauri::command(async)]
pub fn setup_skip(app: AppHandle, id: String) -> Vec<StepView> {
    app.state::<Setup>()
        .apply(&app, SetupEvent::UserSkipped(id))
}

#[tauri::command(async)]
pub fn setup_rerun(app: AppHandle, id: String) -> Vec<StepView> {
    app.state::<Setup>().apply(&app, SetupEvent::Rerun(id))
}

#[tauri::command(async)]
pub fn setup_card_done(app: AppHandle, id: String) -> Vec<StepView> {
    app.state::<Setup>()
        .apply(&app, SetupEvent::UserCompleted(id))
}

#[cfg(windows)]
fn check_platform() -> Result<(), String> {
    check_os(&windows_version()?, &CONFIG.min_versions.windows)
}

#[cfg(target_os = "linux")]
fn check_platform() -> Result<(), String> {
    // Runtime capabilities matter across distributions; the audio steps separately probe
    // the actual microphone and output monitor and report their own failures.
    crate::system::check_media()
}

#[cfg(test)]
pub(crate) mod tests {
    use super::{
        CONFIG, DownloadQueue, STEPS, Setup, SetupChanged, check_disk, check_os, defs, gb,
        launch_runner, model_set, next_download, probe_reason, run_caught, run_step,
        steps_to_rerun, test_microphone, view, wanted_set,
    };
    use crate::strings::s;
    use delia_audio::{OpenError, Probe, Source};
    use delia_core::setup::{SetupEffect, SetupEvent, SetupRunner, StepDef, StepState};
    use serde_json::json;
    use std::collections::BTreeMap;
    use std::sync::{Arc, Mutex};

    // spec: setup R10
    #[test]
    fn the_step_list_and_the_setup_config_are_valid() {
        assert!(SetupRunner::new(defs(), CONFIG.max_parallel, &BTreeMap::new()).is_ok());
        for &(id, ..) in STEPS {
            if let Some(set) = model_set(id) {
                assert!(
                    !delia_net::set_files(set).is_empty(),
                    "{id}: no rows for {set} in models.json"
                );
            }
        }
    }

    // spec: setup R11
    #[test]
    fn os_check_names_the_versions() {
        assert_eq!(check_os("10.0.22631", "10.0.22000"), Ok(()));
        assert_eq!(
            check_os("10.0.19045", "10.0.22000"),
            Err(s::setup_fail_os("Windows", "10.0.22000", "10.0.19045"))
        );
        assert_eq!(
            check_os("abc", "10.0.22000"),
            Err(s::setup_fail_os_unknown("abc"))
        );
        #[cfg(windows)]
        assert!(super::windows_version().unwrap().starts_with("10.0."));
    }

    // spec: setup R12
    #[test]
    fn disk_check_shows_gigabytes_rounded_down_and_the_os_error() {
        assert_eq!(check_disk(5_000_000_000, 5_000_000_000), Ok(()));
        assert_eq!(
            check_disk(4_999_999_999, 5_000_000_000),
            Err(s::setup_fail_disk(
                &s::unit_gigabytes("5", "0"),
                &s::unit_gigabytes("4", "9")
            ))
        );
        assert_eq!(gb(123_456_789_012), s::unit_gigabytes("123", "4"));
        assert_eq!(gb(0), s::unit_gigabytes("0", "0"));
        let missing =
            std::env::temp_dir().join(format!("delia-shell-{}-missing", std::process::id()));
        assert!(run_step("disk-space", &missing, &mut |_| {}).is_err());
    }

    // spec: setup R4
    #[test]
    fn a_step_that_panics_fails_with_a_reason_and_frees_its_slot() {
        let step = |id: &str| StepDef {
            id: id.to_string(),
            needs_user: false,
            depends_on: Vec::new(),
        };
        let mut runner = SetupRunner::new(vec![step("a"), step("b")], 1, &BTreeMap::new()).unwrap();
        assert_eq!(
            runner.handle(SetupEvent::Start),
            [SetupEffect::StartStep("a".to_string())]
        );
        let event = run_caught("a".to_string(), |_| panic!("a step body that panics"));
        assert_eq!(
            runner.handle(event),
            [SetupEffect::StartStep("b".to_string())]
        );
        assert_eq!(
            runner.states()[0].1,
            StepState::Failed(s::setup_fail_crashed())
        );
        let event = run_caught("b".to_string(), |id| Err(format!("{id} failed")));
        assert!(runner.handle(event).is_empty());
        assert_eq!(
            runner.states()[1].1,
            StepState::Failed("b failed".to_string())
        );
    }

    #[test]
    fn setup_changed_carries_its_number_and_the_fixture_state_names() {
        let states = [
            (
                "os-version".to_string(),
                StepState::Failed("why".to_string()),
            ),
            ("disk-space".to_string(), StepState::WaitingForUser),
            ("model-parakeet".to_string(), StepState::Running),
        ];
        // Only a running step shows its progress.
        let progress = BTreeMap::from([
            ("os-version".to_string(), 0.5),
            ("model-parakeet".to_string(), 0.25),
        ]);
        let steps = view(&states, &progress, Some(0.9));
        assert_eq!(
            serde_json::to_value(SetupChanged {
                seq: 3,
                steps: &steps
            })
            .unwrap(),
            json!({"seq": 3, "steps": [
                {"id": "os-version", "state": "failed", "reason": "why", "needsUser": false, "progress": null},
                {"id": "disk-space", "state": "waitingForUser", "reason": null, "needsUser": false, "progress": null},
                {"id": "model-parakeet", "state": "running", "reason": null, "needsUser": false, "progress": 0.25},
            ]})
        );
        // Speech R12: the engine's done step carries the share of its set downloading in the background, and only it.
        let done = [
            ("os-version".to_string(), StepState::Done),
            ("model-parakeet".to_string(), StepState::Done),
        ];
        let shown: Vec<Option<f64>> = view(&done, &progress, Some(0.4))
            .iter()
            .map(|step| step.progress)
            .collect();
        assert_eq!(shown, [None, Some(0.4)]);
    }

    // spec: setup R16
    #[test]
    fn probe_verdict_names_the_failure() {
        let heard = |received| {
            Ok(Probe {
                device: "Headset".into(),
                received,
                peak: if received { 0.2 } else { 0.0 },
            })
        };
        let denied = Err(OpenError::Device(
            "Access is denied. (0x80070005)".to_string(),
        ));
        assert_eq!(
            probe_reason(Source::Microphone, &denied),
            Some(s::setup_fail_mic("Access is denied. (0x80070005)"))
        );
        assert_eq!(
            probe_reason(Source::Microphone, &Err(OpenError::NoDevice)),
            Some(s::setup_fail_mic(&s::audio_cause_no_device()))
        );
        #[cfg(target_os = "linux")]
        {
            assert_eq!(
                probe_reason(Source::Microphone, &Err(OpenError::AccessDenied)),
                Some(s::setup_fail_mic(&s::audio_cause_denied()))
            );
            assert_eq!(
                probe_reason(Source::System, &Err(OpenError::Server)),
                Some(s::setup_fail_system_audio(&s::audio_cause_server()))
            );
        }
        assert_eq!(
            probe_reason(Source::System, &Err(OpenError::NoAnswer(5000))),
            Some(s::setup_fail_system_audio(&s::audio_cause_no_answer(
                "5000"
            )))
        );
        let seconds = delia_audio::config().probe_seconds.to_string();
        assert_eq!(
            probe_reason(Source::Microphone, &heard(false)),
            Some(s::setup_fail_mic_silent(&seconds))
        );
        assert_eq!(probe_reason(Source::Microphone, &heard(true)), None);
        // Packets of exact digital silence: a microphone muted by its switch or its driver.
        let muted = Ok(Probe {
            device: "Microphone".to_string(),
            received: true,
            peak: 0.0,
        });
        assert_eq!(
            probe_reason(Source::Microphone, &muted),
            Some(s::setup_fail_mic_muted())
        );
        assert_eq!(probe_reason(Source::System, &muted), None);
        assert_eq!(
            probe_reason(Source::System, &denied),
            Some(s::setup_fail_system_audio("Access is denied. (0x80070005)"))
        );
        // A loopback with nothing playing sends nothing: opening is enough.
        assert_eq!(probe_reason(Source::System, &heard(false)), None);
        assert_eq!(probe_reason(Source::System, &heard(true)), None);
    }

    // spec: setup R16 R20
    #[test]
    fn a_microphone_turned_off_fails_its_test_with_the_cards_text_without_opening_it() {
        assert_eq!(
            test_microphone(true, || panic!("the device was opened")),
            Err(s::permissions_mic_denied())
        );
        let heard = || {
            Ok(Probe {
                device: "Headset".into(),
                received: true,
                peak: 0.2,
            })
        };
        assert_eq!(test_microphone(false, heard), Ok(()));
        // With access on, Windows' own refusal still speaks.
        let refused = || Err(OpenError::Device("Access is denied. (0x80070005)".into()));
        assert_eq!(
            test_microphone(false, refused),
            Err(s::setup_fail_mic("Access is denied. (0x80070005)"))
        );
    }

    // spec: setup R7 R15
    #[test]
    fn a_saved_state_from_an_earlier_version_with_more_model_steps_is_complete_without_them() {
        // The file of a version that also downloaded GigaAM, as `setup-state.json` keeps it.
        for gigaam in [StepState::Done, StepState::Skipped] {
            let mut saved: BTreeMap<String, StepState> = STEPS
                .iter()
                .map(|&(id, ..)| (id.to_string(), StepState::Done))
                .collect();
            saved.insert("model-gigaam".to_string(), gigaam.clone());
            let runner = SetupRunner::new(defs(), CONFIG.max_parallel, &saved).unwrap();
            assert!(runner.is_complete(), "{gigaam:?}");
            assert!(
                runner.states().iter().all(|(id, _)| id != "model-gigaam"),
                "a step this version does not define is not shown, nor saved again"
            );
            assert!(steps_to_rerun(&saved, |_| true).is_empty());
            assert!(
                steps_to_rerun(&saved, |_| false)
                    .iter()
                    .all(|id| id != "model-gigaam")
            );
        }
    }

    // spec: setup R17
    #[test]
    fn the_set_a_note_needs_downloads_next_and_the_rest_in_definition_order() {
        let parakeet = delia_speech::model_set();
        let diarizer = delia_speech::diarizer_set();
        assert_eq!(
            next_download(&[parakeet, diarizer], &[]),
            Some(diarizer),
            "definition order: the small diarizer first"
        );
        assert_eq!(next_download(&[parakeet], &[]), Some(parakeet));
        let chinese = delia_speech::chinese_set();
        assert_eq!(next_download(&[chinese, parakeet], &[]), Some(parakeet));
        assert_eq!(
            next_download(&[chinese], &[]),
            Some(chinese),
            "has a turn too"
        );
        assert_eq!(
            next_download(&[parakeet, diarizer], &[parakeet]),
            Some(parakeet),
            "the set a note needs first"
        );
        assert_eq!(
            next_download(&[diarizer], &[parakeet]),
            Some(diarizer),
            "a set that is not queued changes nothing"
        );
        assert_eq!(next_download(&[], &[parakeet]), None);
    }

    // spec: setup R17
    #[test]
    fn downloads_take_turns_and_the_waiting_notes_engine_goes_first() {
        let parakeet = delia_speech::model_set();
        let diarizer = delia_speech::diarizer_set();
        let queue = Arc::new(DownloadQueue::default());
        let order = Arc::new(Mutex::new(Vec::new()));
        // Another download, one a note asked for earlier, holds the turn meanwhile.
        queue.prefer("another-set");
        queue.enqueue("another-set");
        let busy = queue.take_turn("another-set");
        let mut threads = Vec::new();
        for set in [diarizer, parakeet] {
            queue.enqueue(set);
            let (queue_, order_) = (Arc::clone(&queue), Arc::clone(&order));
            threads.push(std::thread::spawn(move || {
                let _turn = queue_.take_turn(set);
                order_.lock().unwrap().push(set);
            }));
        }
        // A note waits for the engine, queued after the diarizer.
        queue.prefer(parakeet);
        drop(busy);
        for thread in threads {
            thread.join().unwrap();
        }
        assert_eq!(*order.lock().unwrap(), [parakeet, diarizer]);
        assert!(!queue.lock().busy, "the last turn ended");
    }

    // spec: setup R17
    #[test]
    fn a_worker_that_asks_first_still_waits_for_the_set_a_note_needs() {
        let parakeet = delia_speech::model_set();
        let diarizer = delia_speech::diarizer_set();
        let queue = Arc::new(DownloadQueue::default());
        let order = Arc::new(Mutex::new(Vec::new()));
        // A note waits for the engine, and setup starts both steps at once, as at launch.
        queue.prefer(parakeet);
        queue.enqueue(diarizer);
        queue.enqueue(parakeet);
        let (queue_, order_) = (Arc::clone(&queue), Arc::clone(&order));
        let diarizer_worker = std::thread::spawn(move || {
            let _turn = queue_.take_turn(diarizer);
            order_.lock().unwrap().push(diarizer);
        });
        // The diarizer's worker asks first; the idle queue still keeps the turn for the engine.
        std::thread::sleep(std::time::Duration::from_millis(100));
        let parakeet_turn = queue.take_turn(parakeet);
        order.lock().unwrap().push(parakeet);
        drop(parakeet_turn);
        diarizer_worker.join().unwrap();
        assert_eq!(*order.lock().unwrap(), [parakeet, diarizer]);
    }

    // spec: setup R17
    #[test]
    fn a_set_whose_worker_never_started_leaves_the_queue() {
        let parakeet = delia_speech::model_set();
        let diarizer = delia_speech::diarizer_set();
        let queue = Arc::new(DownloadQueue::default());
        queue.prefer(parakeet);
        queue.enqueue(diarizer);
        queue.enqueue(parakeet);
        let (started, turn) = std::sync::mpsc::channel();
        let queue_ = Arc::clone(&queue);
        std::thread::spawn(move || {
            let _turn = queue_.take_turn(diarizer);
            started.send(()).unwrap();
        });
        // Windows could not start the engine's worker, so its step fails and its set leaves the queue.
        queue.dequeue(parakeet);
        assert!(
            turn.recv_timeout(std::time::Duration::from_secs(5)).is_ok(),
            "the diarizer still waits for a set nobody downloads"
        );
    }

    // spec: setup R17, speech R12
    #[test]
    fn two_workers_for_one_set_each_get_a_turn() {
        // The engine's set downloading in the background, and its step run again while it waits for its turn.
        let set = delia_speech::model_set();
        let queue = Arc::new(DownloadQueue::default());
        queue.enqueue(set);
        queue.enqueue(set);
        let (done, finished) = std::sync::mpsc::channel();
        for _ in 0..2 {
            let (queue, done) = (Arc::clone(&queue), done.clone());
            std::thread::spawn(move || {
                let _turn = queue.take_turn(set);
                done.send(()).unwrap();
            });
        }
        for _ in 0..2 {
            assert!(
                finished
                    .recv_timeout(std::time::Duration::from_secs(5))
                    .is_ok(),
                "a worker waits for a turn that never comes"
            );
        }
    }

    // spec: setup R15
    #[test]
    fn steps_to_rerun_lists_done_model_steps_whose_set_is_missing() {
        let saved = |model: StepState| {
            BTreeMap::from([
                ("os-version".to_string(), StepState::Done),
                ("disk-space".to_string(), StepState::Done),
                ("model-parakeet".to_string(), model),
            ])
        };
        let parakeet = |set: &str| set == delia_speech::model_set();
        // Neither the engine's set nor one it replaces (speech R12).
        let engine =
            |set: &str| parakeet(set) || (earlier_sets(set) && set != delia_speech::diarizer_set());
        assert_eq!(
            steps_to_rerun(&saved(StepState::Done), |set| !engine(set)),
            ["model-parakeet"]
        );
        assert!(steps_to_rerun(&saved(StepState::Done), parakeet).is_empty());
        assert!(steps_to_rerun(&saved(StepState::Skipped), |_| false).is_empty());
        assert!(steps_to_rerun(&BTreeMap::new(), |_| false).is_empty());
    }

    /// The state an earlier version saved: every step done.
    pub(crate) fn saved_complete() -> BTreeMap<String, StepState> {
        STEPS
            .iter()
            .map(|&(id, ..)| (id.to_string(), StepState::Done))
            .collect()
    }

    /// What that version left installed: the diarizer and the set the engine's set replaces.
    pub(crate) fn earlier_sets(set: &str) -> bool {
        set == delia_speech::diarizer_set()
            || delia_speech::replaced_sets().iter().any(|r| r == set)
    }

    // spec: setup R15, speech R12
    #[test]
    fn an_update_that_changes_the_engines_set_keeps_setup_complete() {
        let saved = saved_complete();
        assert!(steps_to_rerun(&saved, earlier_sets).is_empty());
        assert!(launch_runner(&saved, earlier_sets).unwrap().is_complete());
        // With no set of the engine's at all, its step downloads in setup, as on a fresh install.
        let diarizer_only = |set: &str| set == delia_speech::diarizer_set();
        assert_eq!(steps_to_rerun(&saved, diarizer_only), ["model-parakeet"]);
        assert!(!launch_runner(&saved, diarizer_only).unwrap().is_complete());
    }

    // spec: speech R12 recording R45
    #[test]
    fn only_a_speech_download_a_call_held_or_stopped_starts_again_at_its_end() {
        use std::sync::atomic::Ordering;
        let root = std::env::temp_dir().join(format!("delia-setup-call-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&root);
        std::fs::create_dir_all(&root).unwrap();
        let setup = Setup::new(delia_store::DataDir::at(root.clone()).unwrap()).unwrap();
        assert!(
            !setup.resumes_after_call(),
            "none ran, or one failed: the next launch tries again"
        );
        setup.call_started();
        assert!(!setup.resumes_after_call(), "nothing in flight to stop");
        *setup.update() = Some(0.5);
        setup.call_started();
        assert!(
            setup.update_stop.load(Ordering::SeqCst),
            "told to stop, also while it checks a .part"
        );
        assert!(
            !setup.resumes_after_call(),
            "still in flight: its own end looks again"
        );
        *setup.update() = None;
        assert!(setup.resumes_after_call());
        assert!(!setup.resumes_after_call(), "once");
        drop(setup);
        let _ = std::fs::remove_dir_all(&root);
    }

    // spec: speech R12 R14 recording R45
    #[test]
    fn the_speech_sets_download_by_themselves_only_once_setup_is_complete_with_room_unmetered() {
        // spec: summary R30's connection rule: only a connection Windows says is not metered.
        let done = Some(&StepState::Done);
        let room = Some(CONFIG.min_free_disk_bytes);
        let free = || Some(false);
        let engine = Some(delia_speech::model_set());
        let chinese = Some(delia_speech::chinese_set());
        assert_eq!(
            wanted_set(true, done, earlier_sets, room, false, free),
            engine
        );
        let first = |set: &str| Some(set) != chinese;
        assert_eq!(
            wanted_set(true, done, first, room, false, free),
            chinese,
            "the engine's set is in place: next, the one that reads Chinese"
        );
        assert!(
            wanted_set(true, done, |_: &str| false, room, false, free).is_none(),
            "no engine at all: setup downloads it"
        );
        assert!(
            wanted_set(true, done, earlier_sets, room, true, free).is_none(),
            "a call is on"
        );
        let all = |_: &str| true;
        assert!(
            wanted_set(true, done, all, room, false, free).is_none(),
            "all in place already"
        );
        assert!(
            wanted_set(
                true,
                Some(&StepState::Running),
                earlier_sets,
                room,
                false,
                free
            )
            .is_none(),
            "setup downloads it"
        );
        assert!(
            wanted_set(
                true,
                Some(&StepState::Skipped),
                earlier_sets,
                room,
                false,
                free
            )
            .is_none()
        );
        assert!(wanted_set(true, None, earlier_sets, room, false, free).is_none());
        assert!(
            wanted_set(
                true,
                done,
                earlier_sets,
                Some(CONFIG.min_free_disk_bytes - 1),
                false,
                free
            )
            .is_none(),
            "less free space than setup's disk-space step asks"
        );
        assert!(
            wanted_set(true, done, earlier_sets, None, false, free).is_none(),
            "free space Windows does not tell"
        );
        assert!(
            wanted_set(true, done, earlier_sets, room, false, || Some(true)).is_none(),
            "a metered connection"
        );
        assert!(
            wanted_set(true, done, earlier_sets, room, false, || None).is_none(),
            "a cost Windows does not tell, or no connection"
        );
        assert!(
            wanted_set(false, done, earlier_sets, room, false, free).is_none(),
            "setup is not complete, as with a check that failed"
        );
    }
}

#[cfg(test)]
mod assistant_setup_tests {
    use super::*;

    #[test]
    fn optional_invitation_survives_new_setup_restart_and_old_completed_installation_stays_complete()
     {
        let mut saved: BTreeMap<String, StepState> = STEPS
            .iter()
            .filter(|&&(id, ..)| id != AI_ASSISTANTS)
            .map(|&(id, ..)| (id.to_string(), StepState::Done))
            .collect();
        let old = launch_runner(&saved, |_| true).unwrap();
        assert!(old.is_complete());
        assert!(
            old.states()
                .iter()
                .any(|(id, state)| { id == AI_ASSISTANTS && *state == StepState::Skipped })
        );
        saved.insert(ASSISTANTS_INTRODUCED.to_string(), StepState::Done);
        let mut new = launch_runner(&saved, |_| true).unwrap();
        assert!(technical_complete(&new.states()));
        assert!(!new.is_complete());
        new.handle(SetupEvent::Start);
        assert!(
            new.states()
                .iter()
                .any(|(id, state)| { id == AI_ASSISTANTS && *state == StepState::WaitingForUser })
        );
        new.handle(SetupEvent::UserSkipped(AI_ASSISTANTS.to_string()));
        assert!(new.is_complete());
        let mut new = launch_runner(&saved, |_| true).unwrap();
        new.handle(SetupEvent::Start);
        new.handle(SetupEvent::UserCompleted(AI_ASSISTANTS.to_string()));
        assert!(new.is_complete());
        let mut fresh = launch_runner(&BTreeMap::new(), |_| false).unwrap();
        fresh.handle(SetupEvent::Start);
        assert!(!technical_complete(&fresh.states()));
        assert!(
            fresh
                .states()
                .iter()
                .any(|(id, state)| { id == AI_ASSISTANTS && *state == StepState::WaitingForUser })
        );
    }
}

#[cfg(test)]
mod first_run_storage_tests {
    use super::*;

    #[test]
    fn review_and_skip_are_saved_and_reloaded_without_changing_technical_readiness() {
        let root =
            std::env::temp_dir().join(format!("delia-first-run-assistants-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&root);
        let dir = DataDir::at(root.clone()).unwrap();
        let settings = delia_store::settings::load_settings(&dir);
        assert!(!settings.mcp_server);
        let settings_path = dir.root().join("settings.json");
        let access_before = std::fs::read(&settings_path).unwrap();
        let mut saved: BTreeMap<String, StepState> = STEPS
            .iter()
            .filter(|&&(id, ..)| id != AI_ASSISTANTS)
            .map(|&(id, ..)| (id.to_string(), StepState::Done))
            .collect();
        saved.insert(ASSISTANTS_INTRODUCED.to_string(), StepState::Done);
        let mut runner = launch_runner(&saved, |_| true).unwrap();
        runner.handle(SetupEvent::Start);
        let mut states = runner.states();
        states.push((ASSISTANTS_INTRODUCED.to_string(), StepState::Done));
        save_setup_state(&dir, &states).unwrap();
        let loaded = load_setup_state(&dir).unwrap();
        assert!(!launch_runner(&loaded, |_| true).unwrap().is_complete());
        assert!(technical_complete(&states));
        for (event, expected) in [
            (
                SetupEvent::UserSkipped(AI_ASSISTANTS.to_string()),
                StepState::Skipped,
            ),
            (
                SetupEvent::UserCompleted(AI_ASSISTANTS.to_string()),
                StepState::Done,
            ),
        ] {
            let mut runner = launch_runner(&loaded, |_| true).unwrap();
            runner.handle(SetupEvent::Start);
            runner.handle(event);
            let mut states = runner.states();
            states.push((ASSISTANTS_INTRODUCED.to_string(), StepState::Done));
            save_setup_state(&dir, &states).unwrap();
            let reloaded = load_setup_state(&dir).unwrap();
            assert_eq!(reloaded[AI_ASSISTANTS], expected);
            assert!(technical_complete(&states));
            assert!(launch_runner(&reloaded, |_| true).unwrap().is_complete());
            assert_eq!(std::fs::read(&settings_path).unwrap(), access_before);
            assert!(!delia_store::settings::mcp_server_on(dir.root()));
        }
        let _ = std::fs::remove_dir_all(root);
    }

    #[test]
    fn source_changed_during_a_probe_requires_one_new_probe_before_readiness() {
        let mut runner = launch_runner(&BTreeMap::new(), |_| false).unwrap();
        runner.handle(SetupEvent::Start);
        let pending = AtomicBool::new(true);
        assert!(recheck_microphone_step(&mut runner, &pending).is_empty());
        assert!(pending.load(Ordering::SeqCst));
        runner.handle(SetupEvent::Finished("mic-test".into()));
        recheck_microphone_step(&mut runner, &pending);
        assert!(!pending.load(Ordering::SeqCst));
        let state = runner
            .states()
            .into_iter()
            .find(|(id, _)| id == "mic-test")
            .unwrap()
            .1;
        assert!(matches!(state, StepState::Pending | StepState::Running));
        assert!(recheck_microphone_step(&mut runner, &pending).is_empty());
    }
}
