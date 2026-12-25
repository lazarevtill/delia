// Spec: docs/specs/note.md
// Replays shared/fixtures/losses/places.json through the places of a recording's losses (R29).

use delia_core::losses::places;
use delia_core::note::SourceKind;
use serde::Deserialize;

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct Fixture {
    join_ms: u64,
    min_ms: u64,
    cases: Vec<Case>,
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct Case {
    name: String,
    lost: Vec<(u64, u64)>,
    end_ms: u64,
    places: Vec<(u64, u64)>,
}

// spec: note R29
#[test]
fn the_places_fixture_joins_near_stretches_and_leaves_tiny_ones_out() {
    let fixture: Fixture = serde_json::from_str(include_str!(
        "../../../../../shared/fixtures/losses/places.json"
    ))
    .unwrap();
    assert!(!fixture.cases.is_empty());
    for case in fixture.cases {
        let got: Vec<(u64, u64)> = places(
            SourceKind::System,
            &case.lost,
            case.end_ms,
            fixture.join_ms,
            fixture.min_ms,
        )
        .iter()
        .map(|place| (place.start_ms, place.length_ms))
        .collect();
        assert_eq!(got, case.places, "{}", case.name);
    }
}
