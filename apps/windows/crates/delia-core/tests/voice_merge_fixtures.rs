//! Replays `shared/fixtures/voice-merge/` (docs/specs/voice-prints.md, section Fixtures).
// spec: voice-prints R10

use delia_core::transcript::Turn;
use delia_core::voice::merging_alike;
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
    min_similarity: f64,
    turns: Vec<FixtureTurn>,
    expected: Vec<String>,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct FixtureTurn {
    speaker: String,
    start: f64,
    end: f64,
    print: Option<Vec<f32>>,
}

#[test]
fn alike_persons_are_merged_as_the_fixtures_say() {
    let fixture: Fixture = serde_json::from_str(include_str!(
        "../../../../../shared/fixtures/voice-merge/merge-alike.json"
    ))
    .unwrap();
    for case in fixture.cases {
        let turns: Vec<Turn> = case
            .turns
            .into_iter()
            .map(|t| Turn {
                speaker: t.speaker,
                start: t.start,
                end: t.end,
                print: t.print,
            })
            .collect();
        let after = merging_alike(turns.clone(), case.min_similarity);
        let speakers: Vec<&str> = after.iter().map(|t| t.speaker.as_str()).collect();
        assert_eq!(speakers, case.expected, "{}", case.name);
        for (a, b) in after.iter().zip(&turns) {
            assert_eq!(
                (a.start, a.end, &a.print),
                (b.start, b.end, &b.print),
                "{}",
                case.name
            );
        }
    }
}
