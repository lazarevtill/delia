//! Replays `shared/fixtures/quiet/clock.json` (docs/specs/recording.md, section Fixtures).
// spec: recording R34

use delia_core::quiet::QuietClock;
use serde::Deserialize;
use serde::de::IgnoredAny;

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct Fixture {
    #[serde(rename = "rules")]
    _rules: IgnoredAny,
    cases: Vec<Case>,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct Case {
    name: String,
    steps: Vec<Step>,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct Step {
    #[serde(default)]
    spoke: Option<u64>,
    #[serde(default)]
    restart: Option<u64>,
    now: u64,
    quiet: u64,
}

#[test]
fn the_quiet_counts_from_the_last_speech_or_the_last_moment_it_could_not_be_vouched_for() {
    let fixture: Fixture = serde_json::from_str(include_str!(
        "../../../../../shared/fixtures/quiet/clock.json"
    ))
    .expect("quiet/clock.json");
    assert!(!fixture.cases.is_empty());
    for case in &fixture.cases {
        let mut clock = QuietClock::default();
        for (index, step) in case.steps.iter().enumerate() {
            if let Some(until) = step.spoke {
                clock.spoke(until);
            }
            if let Some(at) = step.restart {
                clock.restart(at);
            }
            assert_eq!(
                clock.quiet_ms(step.now),
                step.quiet,
                "{}: step {index}",
                case.name
            );
        }
    }
}
