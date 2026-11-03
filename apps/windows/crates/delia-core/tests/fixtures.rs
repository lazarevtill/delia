//! Replays every shared fixture in `shared/fixtures/setup/` (docs/specs/setup.md, section Fixtures).
// spec: setup R1 R2 R3 R4 R5 R6 R7 R8 R9 R10 R11 R15

use std::collections::BTreeMap;
use std::path::PathBuf;

use delia_core::setup::{SetupEffect, SetupEvent, SetupRunner, StepDef, StepState};
use delia_core::version::version_at_least;
use serde::Deserialize;
use serde::de::IgnoredAny;

#[derive(Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
struct RunnerFixture {
    #[serde(rename = "rules")]
    _rules: IgnoredAny,
    max_parallel: usize,
    steps: Vec<Step>,
    saved: Option<BTreeMap<String, String>>,
    expect_error: bool,
    trace: Vec<Entry>,
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
struct Step {
    id: String,
    needs_user: bool,
    depends_on: Vec<String>,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct Entry {
    event: Event,
    effects: Vec<Effect>,
    states: BTreeMap<String, String>,
    complete: Option<bool>,
    reasons: Option<BTreeMap<String, String>>,
}

/// `Start` is a struct variant because serde ignores extra keys on a unit variant of a tagged enum.
#[derive(Deserialize)]
#[serde(tag = "type", rename_all = "camelCase", deny_unknown_fields)]
enum Event {
    Start {},
    Finished { id: String },
    Failed { id: String, reason: String },
    UserCompleted { id: String },
    UserSkipped { id: String },
    Retry { id: String },
    Rerun { id: String },
}

#[derive(Deserialize)]
#[serde(tag = "type", rename_all = "camelCase", deny_unknown_fields)]
enum Effect {
    StartStep { id: String },
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct Versions {
    #[serde(rename = "rules")]
    _rules: IgnoredAny,
    cases: Vec<Case>,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct Case {
    actual: String,
    min: String,
    /// Required, and `null` when the two cannot be compared.
    #[serde(deserialize_with = "Option::deserialize")]
    result: Option<bool>,
}

fn state(name: &str) -> StepState {
    match name {
        "pending" => StepState::Pending,
        "running" => StepState::Running,
        "waitingForUser" => StepState::WaitingForUser,
        "done" => StepState::Done,
        "failed" => StepState::Failed(String::new()),
        "skipped" => StepState::Skipped,
        other => panic!("unknown state name {other:?}"),
    }
}

fn name(state: &StepState) -> &'static str {
    match state {
        StepState::Pending => "pending",
        StepState::Running => "running",
        StepState::WaitingForUser => "waitingForUser",
        StepState::Done => "done",
        StepState::Failed(_) => "failed",
        StepState::Skipped => "skipped",
    }
}

fn event(event: Event) -> SetupEvent {
    match event {
        Event::Start {} => SetupEvent::Start,
        Event::Finished { id } => SetupEvent::Finished(id),
        Event::Failed { id, reason } => SetupEvent::Failed(id, reason),
        Event::UserCompleted { id } => SetupEvent::UserCompleted(id),
        Event::UserSkipped { id } => SetupEvent::UserSkipped(id),
        Event::Retry { id } => SetupEvent::Retry(id),
        Event::Rerun { id } => SetupEvent::Rerun(id),
    }
}

fn replay(file: &str, text: &str) {
    let fixture: RunnerFixture =
        serde_json::from_str(text).unwrap_or_else(|e| panic!("{file}: {e}"));
    let ids: Vec<String> = fixture.steps.iter().map(|s| s.id.clone()).collect();
    let steps = fixture
        .steps
        .into_iter()
        .map(|s| StepDef {
            id: s.id,
            needs_user: s.needs_user,
            depends_on: s.depends_on,
        })
        .collect();
    let saved: BTreeMap<String, StepState> = fixture
        .saved
        .unwrap_or_default()
        .iter()
        .map(|(id, s)| (id.clone(), state(s)))
        .collect();
    let created = SetupRunner::new(steps, fixture.max_parallel, &saved);
    if fixture.expect_error {
        assert!(created.is_err(), "{file}: creating the runner must fail");
        assert!(
            fixture.trace.is_empty(),
            "{file}: an expectError fixture has an empty trace"
        );
        return;
    }
    assert!(
        !fixture.trace.is_empty(),
        "{file}: a runner fixture has at least one trace entry"
    );
    let mut runner = created.unwrap_or_else(|e| panic!("{file}: {e}"));
    let order: Vec<String> = runner.states().into_iter().map(|(id, _)| id).collect();
    assert_eq!(order, ids, "{file}: states() is in definition order");
    for (i, entry) in fixture.trace.into_iter().enumerate() {
        let at = format!("{file}, trace entry {i}");
        let expected: Vec<SetupEffect> = entry
            .effects
            .into_iter()
            .map(|Effect::StartStep { id }| SetupEffect::StartStep(id))
            .collect();
        assert_eq!(runner.handle(event(entry.event)), expected, "{at}: effects");
        let states = runner.states();
        let names: BTreeMap<String, String> = states
            .iter()
            .map(|(id, s)| (id.clone(), name(s).to_string()))
            .collect();
        assert_eq!(names, entry.states, "{at}: states");
        if let Some(reasons) = entry.reasons {
            let actual: BTreeMap<String, String> = states
                .into_iter()
                .filter_map(|(id, s)| match s {
                    StepState::Failed(reason) => Some((id, reason)),
                    _ => None,
                })
                .collect();
            assert_eq!(actual, reasons, "{at}: reasons");
        }
        if let Some(complete) = entry.complete {
            assert_eq!(runner.is_complete(), complete, "{at}: complete");
        }
    }
}

fn versions(text: &str) {
    let versions: Versions = serde_json::from_str(text).expect("versions.json");
    for case in versions.cases {
        assert_eq!(
            version_at_least(&case.actual, &case.min),
            case.result,
            "versions.json: {:?} vs {:?}",
            case.actual,
            case.min
        );
    }
}

#[test]
fn every_setup_fixture() {
    let dir = PathBuf::from(env!("CARGO_MANIFEST_DIR")).join("../../../../shared/fixtures/setup");
    let mut count = 0;
    let mut saw_versions = false;
    for path in std::fs::read_dir(&dir).unwrap_or_else(|e| panic!("{}: {e}", dir.display())) {
        let path = path.unwrap().path();
        let file = path.file_name().unwrap().to_string_lossy().into_owned();
        let text = std::fs::read_to_string(&path).unwrap_or_else(|e| panic!("{file}: {e}"));
        if file == "versions.json" {
            versions(&text);
            saw_versions = true;
        } else {
            replay(&file, &text);
        }
        count += 1;
    }
    assert!(count > 0, "no fixture in {}", dir.display());
    assert!(saw_versions, "no versions.json in {}", dir.display());
}

#[test]
fn the_fixture_format_rejects_what_it_does_not_define() {
    for text in [
        r#"{"type": "start", "id": "a"}"#,
        r#"{"type": "finished", "id": "a", "reason": "x"}"#,
    ] {
        assert!(serde_json::from_str::<Event>(text).is_err(), "event {text}");
    }
    let effect = r#"{"type": "startStep", "id": "a", "x": 1}"#;
    assert!(
        serde_json::from_str::<Effect>(effect).is_err(),
        "effect {effect}"
    );
    let case = r#"{"actual": "1", "min": "1"}"#;
    assert!(
        serde_json::from_str::<Case>(case).is_err(),
        "a case needs result"
    );
    assert!(serde_json::from_str::<Case>(r#"{"actual": "", "min": "1", "result": null}"#).is_ok());
    let empty = r#"{"rules": [], "maxParallel": 1, "steps": [], "saved": null, "expectError": false, "trace": []}"#;
    let panic = std::panic::catch_unwind(|| replay("empty.json", empty)).unwrap_err();
    let message = panic.downcast_ref::<String>().map(String::as_str);
    assert!(
        message.is_some_and(|m| m.contains("at least one trace entry")),
        "a runner fixture needs a trace, but the replay said {message:?}"
    );
}
