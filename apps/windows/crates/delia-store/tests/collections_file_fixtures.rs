// Spec: docs/specs/collections.md
// Replays shared/fixtures/collections/changes.json through the collections file: its changes (R1 to R3, R5) and which
// files this version reads (R1).

use delia_store::collections_file::{Change, Collections, Limits};
use serde_json::Value;

fn fixture() -> Value {
    serde_json::from_str(include_str!(
        "../../../../../shared/fixtures/collections/changes.json"
    ))
    .unwrap()
}

fn limits(fixture: &Value) -> Limits {
    serde_json::from_value(fixture["limits"].clone()).unwrap()
}

// spec: collections R1 R2 R3 R5
#[test]
fn each_change_gives_the_collections_after_it_or_says_why_not() {
    let fixture = fixture();
    let limits = limits(&fixture);
    for case in fixture["cases"].as_array().unwrap() {
        let before: Collections = serde_json::from_value(case["before"].clone()).unwrap();
        let change: Change = serde_json::from_value(case["change"].clone()).unwrap();
        let got = before.changed(&change, limits);
        match case["expected"].get("error") {
            Some(code) => assert_eq!(
                got.map(|_| ()).unwrap_err().code(),
                code,
                "{}",
                case["name"]
            ),
            None => {
                let after: Collections =
                    serde_json::from_value(case["expected"]["after"].clone()).unwrap();
                assert_eq!(got.unwrap(), after, "{}", case["name"]);
            }
        }
    }
}

// spec: collections R1
#[test]
fn only_a_valid_file_of_this_version_is_read() {
    let fixture = fixture();
    let limits = limits(&fixture);
    for file in fixture["files"].as_array().unwrap() {
        let bytes = file["bytes"].as_str().unwrap().as_bytes();
        assert_eq!(
            Collections::parse(bytes, limits).is_some(),
            file["valid"].as_bool().unwrap(),
            "{}",
            file["name"]
        );
    }
}
