//! Replays `shared/fixtures/summary-halves/halves.json` (docs/specs/summary.md, section Fixtures).
// spec: summary R3

use delia_core::summary::halves;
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
    lines: Vec<String>,
    expected: Option<(Vec<String>, Vec<String>)>,
}

#[test]
fn a_cut_part_is_halved_as_the_fixtures_say() {
    let fixture: Fixture = serde_json::from_str(include_str!(
        "../../../../../shared/fixtures/summary-halves/halves.json"
    ))
    .unwrap();
    for case in fixture.cases {
        assert_eq!(halves(&case.lines), case.expected, "{}", case.name);
    }
}
