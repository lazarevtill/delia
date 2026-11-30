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
    reached: Option<Reached>,
    #[serde(default)]
    spoke: Option<u64>,
    quiet: u64,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct Reached {
    track: usize,
    examined: u64,
    broken: u64,
}

#[test]
fn the_quiet_counts_only_audio_the_live_transcript_examined_and_found_empty() {
    let fixture: Fixture = serde_json::from_str(include_str!(
        "../../../../../shared/fixtures/quiet/clock.json"
    ))
    .expect("quiet/clock.json");
    assert!(!fixture.cases.is_empty());
    for case in &fixture.cases {
        let mut clock = QuietClock::default();
        assert_eq!(clock.quiet_ms(), 0, "{}: nothing examined", case.name);
        for (index, step) in case.steps.iter().enumerate() {
            if let Some(reached) = &step.reached {
                clock.reached(reached.track, reached.examined, reached.broken);
            }
            if let Some(until) = step.spoke {
                clock.spoke(until);
            }
            assert_eq!(clock.quiet_ms(), step.quiet, "{}: step {index}", case.name);
        }
    }
}
