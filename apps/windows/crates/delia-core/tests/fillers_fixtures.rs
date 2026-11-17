// Spec: docs/specs/fillers.md
// Replays shared/fixtures/fillers/fillers.json through the filler words' removal (R1).

use delia_core::fillers::without_fillers;
use serde_json::Value;

// spec: fillers R1
#[test]
fn a_line_loses_its_filler_words_and_keeps_its_sentence() {
    let fixture: Value = serde_json::from_str(include_str!(
        "../../../../../shared/fixtures/fillers/fillers.json"
    ))
    .unwrap();
    let words: Vec<String> = fixture["words"]
        .as_array()
        .unwrap()
        .iter()
        .map(|w| w.as_str().unwrap().to_string())
        .collect();
    for case in fixture["cases"].as_array().unwrap() {
        assert_eq!(
            without_fillers(case["text"].as_str().unwrap(), &words),
            case["expected"].as_str().unwrap(),
            "{}",
            case["name"]
        );
    }
}
