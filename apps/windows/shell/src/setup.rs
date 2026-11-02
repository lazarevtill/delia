//! The guided setup's executor (docs/specs/setup.md, design 7.11): the step list, what each step does and the
//! Tauri commands. `delia_core::setup::SetupRunner` decides which step starts; this file runs it and reports back.

use crate::strings::s;
use delia_core::setup::{SetupEffect, SetupEvent, SetupRunner, StepDef, StepState, enough_disk};
use delia_core::version::version_at_least;
use delia_store::{DataDir, free_bytes, load_setup_state, save_setup_state};
use serde::{Deserialize, Serialize};
use std::panic::{self, AssertUnwindSafe};
use std::path::Path;
use std::sync::atomic::{AtomicU64, Ordering};
use std::sync::{LazyLock, Mutex, MutexGuard, PoisonError};
use tauri::{AppHandle, Emitter, Manager};
use windows_sys::Wdk::System::SystemServices::RtlGetVersion;
use windows_sys::Win32::System::SystemInformation::OSVERSIONINFOW;

/// Every setup step in definition order: its id, whether it needs the user, and the steps it depends on.
/// A new step goes here and into `run_step`.
const STEPS: &[(&str, bool, &[&str])] = &[("os-version", false, &[]), ("disk-space", false, &[])];

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct Config {
    max_parallel: usize,
    min_free_disk_bytes: u64,
    min_versions: MinVersions,
}

#[derive(Deserialize)]
struct MinVersions {
    windows: String,
}

static CONFIG: LazyLock<Config> = LazyLock::new(|| {
    serde_json::from_str(include_str!("../../../../shared/config/setup.json"))
        .expect("shared/config/setup.json is valid; a test parses it")
});

/// One step as the UI shows it; `state` is a fixture state name.
#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
pub struct StepView {
    id: String,
    state: String,
    reason: Option<String>,
    needs_user: bool,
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
    /// The number of the last `setup-changed` event. It only grows while `runner` is locked, so the numbers
    /// follow the order of the changes.
    sent: AtomicU64,
    dir: DataDir,
}

impl Setup {
    /// The runner over the saved state (R7); it fails only on an invalid step list (R10).
    pub fn new(dir: DataDir) -> Result<Setup, String> {
        let runner = SetupRunner::new(defs(), CONFIG.max_parallel, &load_setup_state(&dir))?;
        Ok(Setup {
            runner: Mutex::new(runner),
            sent: AtomicU64::new(0),
            dir,
        })
    }

    pub fn is_complete(&self) -> bool {
        self.lock().is_complete()
    }

    fn view(&self) -> Vec<StepView> {
        view(&self.lock().states())
    }

    /// Applies one event, saves the state, sends `setup-changed`, and starts each step the runner asks for
    /// on its own thread, which reports back with `Finished` or `Failed`, also when the step panics.
    pub fn apply(&self, app: &AppHandle, event: SetupEvent) -> Vec<StepView> {
        let mut runner = self.lock();
        let effects = runner.handle(event);
        let states = runner.states();
        if let Err(e) = save_setup_state(&self.dir, &states) {
            eprintln!("could not save the setup state: {e}");
        }
        let view = view(&states);
        let seq = self.sent.fetch_add(1, Ordering::Relaxed) + 1;
        if let Err(e) = app.emit("setup-changed", SetupChanged { seq, steps: &view }) {
            eprintln!("could not send setup-changed: {e}");
        }
        for SetupEffect::StartStep(id) in effects {
            let app = app.clone();
            std::thread::spawn(move || {
                let setup = app.state::<Setup>();
                let event = run_caught(id, |id| run_step(id, setup.dir.root()));
                setup.apply(&app, event);
            });
        }
        view
    }

    /// The runner changes state only inside `handle`, which cannot panic halfway, so even a poisoned lock holds
    /// a consistent runner; setup keeps working instead of the app crashing.
    fn lock(&self) -> MutexGuard<'_, SetupRunner> {
        self.runner.lock().unwrap_or_else(PoisonError::into_inner)
    }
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
fn view(states: &[(String, StepState)]) -> Vec<StepView> {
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
        })
        .collect()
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

/// Runs one automatic step; the error is the reason the step shows.
fn run_step(id: &str, data_dir: &Path) -> Result<(), String> {
    match id {
        "os-version" => check_os(&windows_version()?, &CONFIG.min_versions.windows),
        "disk-space" => check_disk(
            free_bytes(data_dir).map_err(|e| e.to_string())?,
            CONFIG.min_free_disk_bytes,
        ),
        _ => unreachable!("{id} is not in STEPS"),
    }
}

/// `10.0.<build>`. `RtlGetVersion`, unlike `GetVersionEx`, reports the real version whatever the app manifest says.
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

/// Decimal gigabytes to one decimal, rounded down, so a shortfall never reads as enough.
fn gb(bytes: u64) -> String {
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

#[cfg(test)]
mod tests {
    use super::{
        CONFIG, SetupChanged, check_disk, check_os, defs, gb, run_caught, run_step, view,
        windows_version,
    };
    use crate::strings::s;
    use delia_core::setup::{SetupEffect, SetupEvent, SetupRunner, StepDef, StepState};
    use serde_json::json;
    use std::collections::BTreeMap;

    // spec: setup R10
    #[test]
    fn the_step_list_and_the_setup_config_are_valid() {
        assert!(SetupRunner::new(defs(), CONFIG.max_parallel, &BTreeMap::new()).is_ok());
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
        assert!(windows_version().unwrap().starts_with("10.0."));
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
        assert!(run_step("disk-space", &missing).is_err());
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
        ];
        let steps = view(&states);
        assert_eq!(
            serde_json::to_value(SetupChanged {
                seq: 3,
                steps: &steps
            })
            .unwrap(),
            json!({"seq": 3, "steps": [
                {"id": "os-version", "state": "failed", "reason": "why", "needsUser": false},
                {"id": "disk-space", "state": "waitingForUser", "reason": null, "needsUser": false},
            ]})
        );
    }
}
