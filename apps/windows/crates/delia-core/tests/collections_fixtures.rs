// Spec: docs/specs/collections.md
// Replays shared/fixtures/collections/rules.json through the collection a note that becomes ready goes to (R3).

use delia_core::collections::{Rule, sort_into};
use serde_json::Value;

// spec: collections R3
#[test]
fn a_ready_note_goes_to_the_first_collection_with_a_rule_it_matches() {
    let fixture: Value = serde_json::from_str(include_str!(
        "../../../../../shared/fixtures/collections/rules.json"
    ))
    .unwrap();
    for case in fixture["cases"].as_array().unwrap() {
        let collections: Vec<(String, Vec<Rule>)> = case["collections"]
            .as_array()
            .unwrap()
            .iter()
            .map(|c| {
                let rules = c["rules"]
                    .as_array()
                    .unwrap()
                    .iter()
                    .map(|r| {
                        let text = r["text"].as_str().unwrap().to_string();
                        match r["kind"].as_str().unwrap() {
                            "title" => Rule::Title(text),
                            _ => Rule::Person(text),
                        }
                    })
                    .collect();
                (c["id"].as_str().unwrap().to_string(), rules)
            })
            .collect();
        let people: Vec<String> = case["people"]
            .as_array()
            .unwrap()
            .iter()
            .map(|p| p.as_str().unwrap().to_string())
            .collect();
        assert_eq!(
            sort_into(&collections, case["title"].as_str().unwrap(), &people),
            case["expected"].as_str(),
            "{}",
            case["name"]
        );
    }
}
