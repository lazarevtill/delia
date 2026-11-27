//! Replays `shared/fixtures/detection/detector.json` and `shared/fixtures/auto-stop/detector.json`
//! (docs/specs/detection.md, section Fixtures).
// spec: detection R1 R2 R3 R4 R5

use delia_core::detection::{Action, Detector, MeetingApp, Rules, Running, cut_at, holding};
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
    /// R5: where a stop at a call's end cuts its recording.
    #[serde(default)]
    cuts: Vec<Cut>,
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
    min_kept_seconds: u64,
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

/// R5: a let-go and a stop, in ms from the recording's origin, and the instant the recording is cut back to, or none.
#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct Cut {
    name: String,
    left: i64,
    now: u64,
    cut: Option<u64>,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct Case {
    name: String,
    automatic: bool,
    steps: Vec<Line>,
}

/// A line of a case: a step of the detector, a recording given to an app, or a stop its recording refused.
#[derive(Deserialize)]
#[serde(untagged, deny_unknown_fields)]
enum Line {
    Owns {
        #[serde(rename = "at")]
        _at: u64,
        owns: Owner,
    },
    Refused {
        #[serde(rename = "at")]
        _at: u64,
        refused: String,
    },
    Step {
        at: u64,
        holding: Vec<String>,
        #[serde(default)]
        recording: Option<Recording>,
        action: Option<String>,
        /// R5: a stop's let-go, and whether no one started its recording this way.
        #[serde(default)]
        left: Option<u64>,
        #[serde(default)]
        inferred: Option<bool>,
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
        floor_ms: config.min_kept_seconds * 1000,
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
    replay(&fixture(), false);
}

// spec: detection R3 R5
#[test]
fn a_call_ends_its_recording_cut_back_to_its_apps_let_go() {
    replay(&auto_stop(), true);
}

// spec: detection R5
#[test]
fn a_cut_keeps_the_recording_whole_when_the_let_go_is_before_it_or_too_early_in_it() {
    let fixture = auto_stop();
    let rules = rules(&fixture.config);
    assert!(!fixture.cuts.is_empty());
    for case in &fixture.cuts {
        assert_eq!(
            cut_at(case.left, case.now, &rules),
            case.cut,
            "{}",
            case.name
        );
    }
}

/// Each case's steps; with `pinned`, every stop names its let-go and whether it was inferred.
fn replay(fixture: &Fixture, pinned: bool) {
    let rules = rules(&fixture.config);
    assert!(!fixture.cases.is_empty());
    for case in &fixture.cases {
        let mut detector = Detector::default();
        for (index, step) in case.steps.iter().enumerate() {
            match step {
                Line::Owns { owns, .. } => detector.own(&owns.app, &owns.note),
                Line::Refused { refused, .. } => detector.refused(refused),
                Line::Step {
                    at,
                    holding,
                    recording,
                    action,
                    left,
                    inferred,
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
                    let place = format!("{}: step {index} at {at}", case.name);
                    assert_eq!(spelled(&found), *action, "{place}: action");
                    match &found {
                        Some(Action::Stop {
                            left: found_left,
                            inferred: found_inferred,
                            ..
                        }) if pinned => {
                            assert_eq!(Some(*found_left), *left, "{place}: let-go");
                            assert_eq!(Some(*found_inferred), *inferred, "{place}: inferred");
                        }
                        _ => assert!(
                            left.is_none() && inferred.is_none(),
                            "{place}: a let-go for no stop"
                        ),
                    }
                    assert_eq!(detector.next(&rules), *next, "{place}: next");
                }
            }
        }
    }
}

// spec: recording R45 detection R2
#[test]
fn a_call_is_on_while_an_episode_is_open_so_a_short_let_go_keeps_it() {
    let rules = rules(&fixture().config);
    let mut detector = Detector::default();
    let step = |detector: &mut Detector, now: u64, holding: &[&str]| {
        detector.step(&rules, now, holding, None, false);
        detector.in_call()
    };
    assert!(!detector.in_call(), "no episode yet");
    assert!(step(&mut detector, 0, &["Zoom"]));
    // A mute or a change of device lets go for less than `graceSeconds`: one call.
    assert!(step(&mut detector, 10_000, &[]));
    assert!(step(&mut detector, 10_000 + rules.grace_ms - 1, &[]));
    assert!(step(&mut detector, 10_000 + rules.grace_ms - 1, &["Zoom"]));
    // Let go for `graceSeconds`, at the detector's next moment: the call ended.
    assert!(step(&mut detector, 20_000, &[]));
    assert_eq!(detector.next(&rules), Some(20_000 + rules.grace_ms));
    assert!(!step(&mut detector, 20_000 + rules.grace_ms, &[]));
}
