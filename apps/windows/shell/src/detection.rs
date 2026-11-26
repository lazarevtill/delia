// Spec: docs/specs/detection.md
//! Meeting detection (R1 to R7): while `detectMeetings` is on, a thread of its own waits on the capture sessions'
//! watch, the recorder's changes and the detector's next moment, and nothing else. It offers a meeting in the pill,
//! starts a recording with no question for a native app when `recordMeetings` is on, and stops the recordings it
//! started, or that a call corroborates, when their app's episode ends, cut back to when the app let go of the
//! microphone.

use crate::notes::{self, NotesState};
use crate::strings::s;
use delia_audio::{SessionWatch, Waker};
use delia_core::detection::{Action, Detector, MeetingApp, Rules, Running, holding};
use delia_core::log::log;
use delia_notes::{ActionError, RecorderStatus};
use delia_store::settings::save_settings;
use serde::Deserialize;
use std::sync::atomic::{AtomicU64, Ordering};
use std::sync::mpsc::{Receiver, RecvTimeoutError, Sender, channel};
use std::sync::{Arc, Mutex, OnceLock};
use std::time::{Duration, Instant};
use tauri::{AppHandle, Manager};

/// `shared/config/detection.json`.
#[derive(Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
struct Config {
    sustain_seconds: u64,
    grace_seconds: u64,
    stop_margin_seconds: u64,
    call_min_seconds: u64,
    prompt_seconds: u32,
    apps: Vec<App>,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct App {
    name: String,
    /// Empty for an app only the Mac has, as FaceTime.
    windows: Vec<String>,
    /// The Mac's bundle ids (R1), which Windows does not read.
    #[serde(rename = "mac")]
    _mac: Vec<String>,
    browser: bool,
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
    let config = config();
    Rules {
        sustain_ms: config.sustain_seconds * 1000,
        grace_ms: config.grace_seconds * 1000,
        margin_ms: config.stop_margin_seconds * 1000,
        call_min_ms: config.call_min_seconds * 1000,
        apps: config
            .apps
            .iter()
            .map(|app| MeetingApp {
                name: app.name.clone(),
                windows: app.windows.clone(),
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

/// What wakes the runner.
enum Wake {
    /// The capture sessions may have changed.
    Sessions,
    /// The recorder started, paused, resumed or stopped, or `recordMeetings` changed.
    Changed,
    /// R5: the recording of this note belongs to this app.
    Owns { app: String, note: String },
    /// Detection was turned off.
    Quit,
}

/// The running detection's channel, while it runs.
static RUNNER: Mutex<Option<Sender<Wake>>> = Mutex::new(None);

/// The runner of now: each start and each stop takes the next number, so what an older runner decided is not done
/// (R6).
static GENERATION: AtomicU64 = AtomicU64::new(0);

/// Held by each effect of a runner, a prompt, a start or a stop, from its check of the generation until it is done,
/// and by turning detection or `recordMeetings` off: the off waits for an effect past its check, and an effect after
/// it is not done.
static EFFECTS: Mutex<()> = Mutex::new(());

/// The fence of runner `generation`'s effects: held while it is the running one, `None` once detection was turned
/// off or started again since.
fn current(generation: u64) -> Option<std::sync::MutexGuard<'static, ()>> {
    let effects = EFFECTS.lock().unwrap();
    (GENERATION.load(Ordering::SeqCst) == generation).then_some(effects)
}

/// The recorder's newest report: its recording, whether it is paused or was ever paused, and its live lines of the
/// computer's sound (R5).
static RECORDING: Mutex<RecorderStatus> = Mutex::new(RecorderStatus {
    recording: None,
    elapsed_ms: 0,
    paused: false,
    paused_once: false,
    others_lines: 0,
    sources: Vec::new(),
});

fn wake(wake: Wake) {
    if let Some(runner) = RUNNER.lock().unwrap().as_ref() {
        let _ = runner.send(wake);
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
        .detect_meetings;
    let effects = EFFECTS.lock().unwrap();
    let mut runner = RUNNER.lock().unwrap();
    match (on, runner.is_some()) {
        (true, false) => {
            let (sender, receiver) = channel();
            let handle = app.clone();
            let waker = sender.clone();
            let generation = GENERATION.fetch_add(1, Ordering::SeqCst) + 1;
            match std::thread::Builder::new()
                .name("meeting detection".into())
                .spawn(move || run(&handle, &receiver, waker, generation))
            {
                Ok(_) => *runner = Some(sender),
                Err(e) => log("meeting detection could not start", &[("error", &e)]),
            }
        }
        (false, true) => {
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
    drop(recording);
    if changed {
        wake(Wake::Changed);
    }
}

/// R5: the prompt's Record, off the main thread, as the tray's Record runs. The recording belongs to the runner of the
/// click, which showed the prompt.
pub(crate) fn record_prompted(app: &AppHandle, meeting: String) {
    let handle = app.clone();
    let generation = GENERATION.load(Ordering::SeqCst);
    tauri::async_runtime::spawn_blocking(move || record(&handle, &meeting, generation, false));
}

/// R4: the automatic start of runner `generation`, off the main thread.
fn record_automatically(app: &AppHandle, meeting: String, generation: u64) {
    let handle = app.clone();
    tauri::async_runtime::spawn_blocking(move || record(&handle, &meeting, generation, true));
}

/// R5: a recording of `meeting` in a note named after it, which then belongs to it while runner `generation` is the
/// running one; one refused says why. An automatic start records only while its runner is the running one and
/// `recordMeetings` is on, checked and started inside its runner's fence (R6).
fn record(app: &AppHandle, meeting: &str, generation: u64, automatic: bool) {
    let state = app.state::<NotesState>();
    let fence = if automatic {
        match current(generation) {
            Some(fence) => Some(fence),
            None => return,
        }
    } else {
        None
    };
    {
        let settings = state.settings.lock().unwrap();
        if fence.is_some() && !(settings.detect_meetings && settings.record_meetings) {
            return;
        }
    }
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
        Err(text) => crate::error_dialog(&text),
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
    let mut read = true;
    loop {
        if read {
            read = false;
            processes = match watch.holding() {
                Ok(processes) => processes,
                Err(e) => return refused(&e, generation),
            };
        }
        let now = started.elapsed().as_millis() as u64;
        let recording = RECORDING.lock().unwrap().clone();
        let automatic = app
            .state::<NotesState>()
            .settings
            .lock()
            .unwrap()
            .record_meetings;
        let apps = holding(&rules, &processes);
        let action = detector.step(
            &rules,
            now,
            &apps,
            recording.recording.as_deref().map(|note| Running {
                note,
                paused: recording.paused,
                paused_once: recording.paused_once,
                others_lines: recording.others_lines,
            }),
            automatic,
        );
        match action {
            Some(Action::Prompt(meeting)) => {
                // Inside the fence, so a prompt never comes after the off that takes prompts away.
                let Some(_fence) = current(generation) else {
                    return;
                };
                crate::island::prompt(app, Some(crate::island::Offer::Meeting(meeting)));
            }
            Some(Action::Start(meeting)) => record_automatically(app, meeting, generation),
            // The detector's clock and the recorder's timeline are both QueryPerformanceCounter (recording R13).
            Some(Action::Stop { note, at }) => {
                stop(app, note, started + Duration::from_millis(at), generation);
            }
            None => {}
        }
        let first = match detector.next(&rules) {
            Some(next) => receiver.recv_timeout(Duration::from_millis(next.saturating_sub(now))),
            None => receiver.recv().map_err(|_| RecvTimeoutError::Disconnected),
        };
        // A burst of notifications is one read.
        for wake in
            std::iter::once(first).chain(std::iter::from_fn(|| receiver.try_recv().ok().map(Ok)))
        {
            match wake {
                Ok(Wake::Sessions) => read = true,
                Ok(Wake::Owns { app, note }) => detector.own(&app, &note),
                Ok(Wake::Changed) | Err(RecvTimeoutError::Timeout) => {}
                Ok(Wake::Quit) | Err(RecvTimeoutError::Disconnected) => return,
            }
        }
    }
}

/// The watch Windows refused to runner `generation`: logged, and detection rests until the next launch or the next
/// time it is turned on. A runner turned off or started again meanwhile leaves the registration of the newer one.
fn refused(error: &windows::core::Error, generation: u64) {
    log(
        "meeting detection could not watch the microphone",
        &[("hresult", &(error.code().0 as u32))],
    );
    if let Some(_fence) = current(generation) {
        RUNNER.lock().unwrap().take();
    }
}

/// R5: the owned recording ends with its meeting, as Stop does, cut back to `at`, only while it is that note's and not
/// paused, and only while runner `generation` is the running one, checked as it stops (R6).
fn stop(app: &AppHandle, note: String, at: Instant, generation: u64) {
    let handle = app.clone();
    tauri::async_runtime::spawn_blocking(move || {
        let Some(_fence) = current(generation) else {
            return;
        };
        match handle
            .state::<NotesState>()
            .notes
            .stop_running_at(&note, at)
        {
            Ok(true) => stopped(&handle, &note),
            Ok(false) | Err(ActionError::NotRecording) => {}
            Err(e) => crate::error_dialog(&notes::action_error(e)),
        }
    });
}

/// Note R25: a recording that stopped by itself says so on the pill, as a prompt shows, or, with the pill off, in a
/// Windows notification.
fn stopped(app: &AppHandle, note: &str) {
    let state = app.state::<NotesState>();
    let Some(line) = notes::stopped_line(&state.notes, note) else {
        return;
    };
    if state.settings.lock().unwrap().show_pill {
        let note = note.to_string();
        crate::island::prompt(app, Some(crate::island::Offer::Stopped { note, line }));
    } else {
        crate::toast::stopped(app, note, &line);
    }
}

/// The Settings switches (R6).
#[derive(serde::Serialize)]
#[serde(rename_all = "camelCase")]
pub struct Switches {
    detect: bool,
    record: bool,
}

/// Whether meetings are detected, and recorded with no question.
#[tauri::command(async)]
pub fn detection_get(state: tauri::State<NotesState>) -> Switches {
    let settings = state.settings.lock().unwrap();
    Switches {
        detect: settings.detect_meetings,
        record: settings.record_meetings,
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
    save(&state, |settings| settings.detect_meetings = on)?;
    follow(&app);
    Ok(())
}

/// "Record meetings automatically": saved first and only then taken; the next offer reads it.
#[tauri::command(async)]
pub fn record_meetings_set(state: tauri::State<NotesState>, on: bool) -> Result<(), String> {
    save(&state, |settings| settings.record_meetings = on)?;
    // An automatic start past its check finishes first; the next one reads the switch.
    drop(EFFECTS.lock().unwrap());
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
    *settings = changed;
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::{GENERATION, RUNNER, config, current, prompt_ms, refused, rules};
    use std::sync::atomic::Ordering;
    use std::sync::mpsc::channel;

    // spec: detection R6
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
        // The first runner's watch fails late: the newer runner keeps its registration.
        refused(&windows::core::Error::empty(), first);
        assert!(RUNNER.lock().unwrap().is_some());
        // The newer runner's own failure clears it.
        refused(&windows::core::Error::empty(), newer);
        assert!(RUNNER.lock().unwrap().is_none());
    }

    // spec: detection R1 R4
    #[test]
    fn the_shared_config_names_native_apps_and_browsers_with_their_executables() {
        let config = config();
        assert!(config.sustain_seconds > 0 && config.sustain_seconds < config.grace_seconds);
        // R5: the cut lies before the stop, which comes `graceSeconds` after the let-go.
        assert!(config.stop_margin_seconds < config.grace_seconds);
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
}
