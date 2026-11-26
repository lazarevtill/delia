// Spec: docs/specs/ask.md
// Replays shared/fixtures/ask-sources/choose.json through the order a question across the calls offers them in (R7).

use delia_core::ask::{Call, Dates, Ranking};
use delia_core::summary::Line;
use serde_json::Value;

fn texts(value: &Value) -> Vec<String> {
    value
        .as_array()
        .unwrap()
        .iter()
        .map(|v| v.as_str().unwrap().to_string())
        .collect()
}

// spec: ask R7
#[test]
fn every_question_offers_the_calls_in_the_order_the_fixture_expects() {
    let fixture: Value = serde_json::from_str(include_str!(
        "../../../../../shared/fixtures/ask-sources/choose.json"
    ))
    .unwrap();
    let d = &fixture["dates"];
    let (today, yesterday, joiners) = (
        texts(&d["today"]),
        texts(&d["yesterday"]),
        texts(&d["joiners"]),
    );
    let months: Vec<Vec<String>> = d["months"].as_array().unwrap().iter().map(texts).collect();
    let dates = Dates {
        today: &today,
        yesterday: &yesterday,
        months: &months,
        joiners: &joiners,
    };
    for case in fixture["cases"].as_array().unwrap() {
        let name = case["name"].as_str().unwrap();
        let mut ranking = Ranking::new(
            case["question"].as_str().unwrap(),
            &dates,
            case["today"].as_str().unwrap(),
        );
        for c in case["calls"].as_array().unwrap() {
            let people = texts(&c["people"]);
            let call = Call {
                title: c["title"].as_str().unwrap(),
                start: c["start"].as_str().unwrap(),
                minutes: 1,
                people: &people,
                agenda: None,
                my_notes: c["myNotes"].as_str().unwrap(),
                summary: c["summary"].as_str(),
                lines: c["lines"]
                    .as_array()
                    .unwrap()
                    .iter()
                    .map(|line| Line {
                        speaker: line["speaker"].as_str().unwrap(),
                        start_ms: 0,
                        text: line["text"].as_str().unwrap(),
                    })
                    .collect(),
            };
            ranking.add(&call, c["collection"].as_str());
        }
        let expected: Vec<usize> = case["order"]
            .as_array()
            .unwrap()
            .iter()
            .map(|i| i.as_u64().unwrap() as usize)
            .collect();
        assert_eq!(ranking.order(), expected, "{name}");
    }
}
