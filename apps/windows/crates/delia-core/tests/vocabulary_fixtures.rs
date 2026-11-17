// Spec: docs/specs/vocabulary.md
// Replays shared/fixtures/vocabulary/replace.json through the user's vocabulary on a transcript line (R2).

use delia_core::vocabulary::replaced;
use serde_json::Value;

// spec: vocabulary R2
#[test]
fn each_word_as_heard_is_written_as_the_user_writes_it() {
    let fixture: Value = serde_json::from_str(include_str!(
        "../../../../../shared/fixtures/vocabulary/replace.json"
    ))
    .unwrap();
    for case in fixture["cases"].as_array().unwrap() {
        let entries: Vec<(String, String)> = case["entries"]
            .as_array()
            .unwrap()
            .iter()
            .map(|e| {
                (
                    e[0].as_str().unwrap().to_string(),
                    e[1].as_str().unwrap().to_string(),
                )
            })
            .collect();
        assert_eq!(
            replaced(case["text"].as_str().unwrap(), &entries),
            case["expected"].as_str().unwrap(),
            "{}",
            case["name"]
        );
    }
}
