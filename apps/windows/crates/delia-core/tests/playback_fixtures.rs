// Spec: docs/specs/playback.md
// Replays shared/fixtures/playback/ranges.json through the byte range of a request for a call's audio (R1).

use delia_core::playback::byte_range;
use serde_json::Value;

// spec: playback R1
#[test]
fn a_request_gets_the_bytes_its_range_asks_for_or_none() {
    let fixture: Value = serde_json::from_str(include_str!(
        "../../../../../shared/fixtures/playback/ranges.json"
    ))
    .unwrap();
    for case in fixture["cases"].as_array().unwrap() {
        let got = byte_range(
            case["header"].as_str(),
            case["total"].as_u64().unwrap(),
            case["maxPart"].as_u64().unwrap(),
        );
        let expected = case["expected"].as_object().map(|e| {
            (
                e["start"].as_u64().unwrap(),
                e["end"].as_u64().unwrap(),
                e["partial"].as_bool().unwrap(),
            )
        });
        assert_eq!(got, expected, "{}", case["name"]);
    }
}
