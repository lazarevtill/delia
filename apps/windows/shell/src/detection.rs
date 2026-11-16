// Spec: docs/specs/detection.md
//! Meeting detection (R1 to R7): while `detectMeetings` is on, a thread of its own waits on the capture sessions'
//! watch, the recorder's changes and the detector's next moment, and nothing else. It offers a meeting in the pill,
//! starts a recording with no question for a native app when `recordMeetings` is on, and stops the recordings it
//! started when their app's episode ends.

use crate::notes::{self, NotesState};
use crate::strings::s;
use delia_audio::{SessionWatch, Waker};
use delia_core::detection::{Action, Detector, MeetingApp, Rules, holding};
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
    prompt_seconds: u32,
    apps: Vec<App>,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct App {
    name: String,
    windows: Vec<String>,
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

/// The runner of now: each start and each stop takes the next number, so an automatic start of an older runner is
/// refused (R6).
static GENERATION: AtomicU64 = AtomicU64::new(0);

/// Held by an automatic start from its check to its recording, and by turning detection or `recordMeetings` off, so
/// the off waits for a start already past its check and a start after it is refused.
static STARTING: Mutex<()> = Mutex::new(());

/// The recorder's newest recording and whether it is paused, as its reports say.
static RECORDING: Mutex<Option<(String, bool)>> = Mutex::new(None);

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
    let starting = STARTING.lock().unwrap();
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
            drop(starting);
            crate::island::prompt(app, None);
        }
        _ => {}
    }
}

/// A recorder report: a recording that started, paused, resumed or ended wakes the runner.
pub(crate) fn recorder(status: &RecorderStatus) {
    let now = status
        .recording
        .as_ref()
        .map(|note| (note.clone(), status.paused));
    let mut recording = RECORDING.lock().unwrap();
    if *recording != now {
        *recording = now;
        drop(recording);
        wake(Wake::Changed);
    }
}

/// R5: the prompt's Record, off the main thread, as the tray's Record runs.
pub(crate) fn record_prompted(app: &AppHandle, meeting: String) {
    let handle = app.clone();
    tauri::async_runtime::spawn_blocking(move || record(&handle, &meeting, None));
}

/// R4: the automatic start of runner `generation`, off the main thread.
fn record_automatically(app: &AppHandle, meeting: String, generation: u64) {
    let handle = app.clone();
    tauri::async_runtime::spawn_blocking(move || record(&handle, &meeting, Some(generation)));
}

/// R5: a recording of `meeting` in a note named after it, which then belongs to it; one refused says why. An
/// automatic start records only while its runner is the running one and `recordMeetings` is on, checked and started
/// under `STARTING` (R6).
fn record(app: &AppHandle, meeting: &str, automatic: Option<u64>) {
    let state = app.state::<NotesState>();
    let _starting = automatic.map(|_| STARTING.lock().unwrap());
    let (language, allowed) = {
        let settings = state.settings.lock().unwrap();
        let allowed = automatic.is_none_or(|generation| {
            generation == GENERATION.load(Ordering::SeqCst)
                && settings.detect_meetings
                && settings.record_meetings
        });
        (settings.meeting_language, allowed)
    };
    if !allowed {
        return;
    }
    match notes::record_meeting(&state.notes, language, meeting) {
        Ok(note) => wake(Wake::Owns {
            app: meeting.to_string(),
            note,
        }),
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
        Err(e) => return refused(&e),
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
                Err(e) => return refused(&e),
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
            recording
                .as_ref()
                .map(|(note, paused)| (note.as_str(), *paused)),
            automatic,
        );
        match action {
            Some(Action::Prompt(meeting)) => crate::island::prompt(app, Some(meeting)),
            Some(Action::Start(meeting)) => record_automatically(app, meeting, generation),
            Some(Action::Stop(note)) => stop(app, note),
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

/// The watch Windows refused: logged, and detection rests until the next launch or the next time it is turned on.
fn refused(error: &windows::core::Error) {
    log(
        "meeting detection could not watch the microphone",
        &[("hresult", &(error.code().0 as u32))],
    );
    RUNNER.lock().unwrap().take();
}

/// R5: the owned recording ends with its meeting, as Stop does, only while it is that note's and not paused.
fn stop(app: &AppHandle, note: String) {
    let notes = Arc::clone(&app.state::<NotesState>().notes);
    tauri::async_runtime::spawn_blocking(move || match notes.stop_running(&note) {
        Ok(_) | Err(ActionError::NotRecording) => {}
        Err(e) => crate::error_dialog(&notes::action_error(e)),
    });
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
    drop(STARTING.lock().unwrap());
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
    use super::{config, prompt_ms, rules};

    // spec: detection R1 R4
    #[test]
    fn the_shared_config_names_native_apps_and_browsers_with_their_executables() {
        let config = config();
        assert!(config.sustain_seconds > 0 && config.sustain_seconds < config.grace_seconds);
        assert!(prompt_ms() > 0);
        let rules = rules();
        assert!(rules.apps.iter().any(|app| app.browser));
        assert!(rules.apps.iter().any(|app| !app.browser));
        for app in &rules.apps {
            assert!(!app.windows.is_empty(), "{}", app.name);
            for name in &app.windows {
                assert!(
                    !name.ends_with(".exe") && *name == name.to_lowercase(),
                    "{name}"
                );
            }
        }
    }
}
