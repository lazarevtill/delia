//! Replays `shared/fixtures/detection/detector.json` and `shared/fixtures/auto-stop/detector.json`
//! (docs/specs/detection.md, section Fixtures).
// spec: detection R1 R2 R3 R4 R5

use delia_core::detection::{Action, Detector, MeetingApp, Rules, Running, holding};
use serde::Deserialize;
use serde::de::IgnoredAny;

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct Fixture {
    #[serde(rename = "rules")]
    _rules: IgnoredAny,
    config: Config,
    #[serde(default)]
    names: Vec<Names>,
    cases: Vec<Case>,
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
struct Config {
    sustain_seconds: u64,
    grace_seconds: u64,
    /// R5's cut and a call that corroborates a recording, which `detection/detector.json` and the Mac's replay of it
    /// leave out.
    #[serde(default)]
    stop_margin_seconds: u64,
    #[serde(default)]
    call_min_seconds: u64,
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
        /// R5: where a stop cuts the note back to, when the case pins it.
        #[serde(default)]
        cut: Option<u64>,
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
#[serde(rename_all = "camelCase", deny_unknown_fields)]
struct Recording {
    note: String,
    paused: bool,
    #[serde(default)]
    paused_once: bool,
    #[serde(default)]
    others_lines: u64,
}

fn fixture() -> Fixture {
    serde_json::from_str(include_str!(
        "../../../../../shared/fixtures/detection/detector.json"
    ))
    .expect("detector.json")
}

fn auto_stop() -> Fixture {
    serde_json::from_str(include_str!(
        "../../../../../shared/fixtures/auto-stop/detector.json"
    ))
    .expect("auto-stop/detector.json")
}

fn rules(config: &Config) -> Rules {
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

fn spelled(action: &Option<Action>) -> Option<String> {
    action.as_ref().map(|action| match action {
        Action::Prompt(app) => format!("prompt {app}"),
        Action::Start(app) => format!("start {app}"),
        Action::Stop { note, .. } => format!("stop {note}"),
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
    replay(&fixture());
}

// spec: detection R5
#[test]
fn a_call_ends_its_recording_cut_back_to_its_apps_let_go() {
    replay(&auto_stop());
}

fn replay(fixture: &Fixture) {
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
                    cut,
                    next,
                } => {
                    let holding: Vec<&str> = holding.iter().map(String::as_str).collect();
                    let recording = recording.as_ref().map(|recording| Running {
                        note: &recording.note,
                        paused: recording.paused,
                        paused_once: recording.paused_once,
                        others_lines: recording.others_lines,
                    });
                    let found = detector.step(&rules, *at, &holding, recording, case.automatic);
                    assert_eq!(
                        spelled(&found),
                        *action,
                        "{}: step {index} at {at}: action",
                        case.name
                    );
                    if cut.is_some() {
                        let found = match found {
                            Some(Action::Stop { at, .. }) => Some(at),
                            _ => None,
                        };
                        assert_eq!(found, *cut, "{}: step {index} at {at}: cut", case.name);
                    }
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
