// Spec: docs/specs/vocabulary.md
// Replays shared/fixtures/vocabulary/entries.json through the check of the entries the user saves (R1).

use delia_store::vocabulary_file::{Entry, Limits, checked};
use serde_json::Value;

// spec: vocabulary R1
#[test]
fn the_entries_saved_are_trimmed_or_refused_with_why() {
    let fixture: Value = serde_json::from_str(include_str!(
        "../../../../../shared/fixtures/vocabulary/entries.json"
    ))
    .unwrap();
    let limits: Limits = serde_json::from_value(fixture["limits"].clone()).unwrap();
    for case in fixture["cases"].as_array().unwrap() {
        let entries: Vec<Entry> = serde_json::from_value(case["entries"].clone()).unwrap();
        let got = checked(&entries, limits);
        match case["expected"].get("error") {
            Some(code) => assert_eq!(got.unwrap_err().code(), code, "{}", case["name"]),
            None => assert_eq!(
                got.unwrap(),
                serde_json::from_value::<Vec<Entry>>(case["expected"]["entries"].clone()).unwrap(),
                "{}",
                case["name"]
            ),
        }
    }
}
