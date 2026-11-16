//! Replays `shared/fixtures/detection/detector.json` (docs/specs/detection.md, section Fixtures).
// spec: detection R1 R2 R3 R4 R5

use delia_core::detection::{Action, Detector, MeetingApp, Rules, holding};
use serde::Deserialize;
use serde::de::IgnoredAny;

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct Fixture {
    #[serde(rename = "rules")]
    _rules: IgnoredAny,
    config: Config,
    names: Vec<Names>,
    cases: Vec<Case>,
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
struct Config {
    sustain_seconds: u64,
    grace_seconds: u64,
    apps: Vec<App>,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct App {
    name: String,
    windows: Vec<String>,
    browser: bool,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct Names {
    name: String,
    processes: Vec<String>,
    holding: Vec<String>,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct Case {
    name: String,
    automatic: bool,
    steps: Vec<Step>,
}

/// A step of the detector, or a recording given to an app.
#[derive(Deserialize)]
#[serde(untagged, deny_unknown_fields)]
enum Step {
    Owns {
        #[serde(rename = "at")]
        _at: u64,
        owns: Owner,
    },
    Step {
        at: u64,
        holding: Vec<String>,
        #[serde(default)]
        recording: Option<Recording>,
        action: Option<String>,
        next: Option<u64>,
    },
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct Owner {
    app: String,
    note: String,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct Recording {
    note: String,
    paused: bool,
}

fn fixture() -> Fixture {
    serde_json::from_str(include_str!(
        "../../../../../shared/fixtures/detection/detector.json"
    ))
    .expect("detector.json")
}

fn rules(config: &Config) -> Rules {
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

fn spelled(action: Option<Action>) -> Option<String> {
    action.map(|action| match action {
        Action::Prompt(app) => format!("prompt {app}"),
        Action::Start(app) => format!("start {app}"),
        Action::Stop(note) => format!("stop {note}"),
    })
}

#[test]
fn the_apps_holding_the_microphone_come_in_the_files_order() {
    let fixture = fixture();
    let rules = rules(&fixture.config);
    assert!(!fixture.names.is_empty());
    for case in &fixture.names {
        assert_eq!(
            holding(&rules, &case.processes),
            case.holding,
            "{}",
            case.name
        );
    }
}

#[test]
fn the_detector_offers_starts_and_stops_as_each_case_says() {
    let fixture = fixture();
    let rules = rules(&fixture.config);
    assert!(!fixture.cases.is_empty());
    for case in &fixture.cases {
        let mut detector = Detector::default();
        for (index, step) in case.steps.iter().enumerate() {
            match step {
                Step::Owns { owns, .. } => detector.own(&owns.app, &owns.note),
                Step::Step {
                    at,
                    holding,
                    recording,
                    action,
                    next,
                } => {
                    let holding: Vec<&str> = holding.iter().map(String::as_str).collect();
                    let recording = recording
                        .as_ref()
                        .map(|recording| (recording.note.as_str(), recording.paused));
                    let found = detector.step(&rules, *at, &holding, recording, case.automatic);
                    assert_eq!(
                        spelled(found),
                        *action,
                        "{}: step {index} at {at}: action",
                        case.name
                    );
                    assert_eq!(
                        detector.next(&rules),
                        *next,
                        "{}: step {index} at {at}: next",
                        case.name
                    );
                }
            }
        }
    }
}
