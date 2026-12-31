// Spec: docs/specs/ask.md
// Replays shared/fixtures/ask/request.json through the request a question across the calls makes.

use delia_core::ask::{AskLabels, Asked, Call, ask, ask_one};
use delia_core::summary::Line;
use serde_json::Value;

// spec: ask R1 R2 R6
#[test]
fn every_question_builds_what_the_fixture_expects() {
    let fixture: Value = serde_json::from_str(include_str!(
        "../../../../../shared/fixtures/ask/request.json"
    ))
    .unwrap();
    let l = &fixture["labels"];
    let label = |key: &str| l[key].as_str().unwrap();
    let labels = AskLabels {
        question: label("question"),
        call: label("call"),
        minutes: label("minutes"),
        people: label("people"),
        agenda: label("agenda"),
        my_notes: label("myNotes"),
        summary: label("summary"),
        transcript: label("transcript"),
    };
    for case in fixture["cases"].as_array().unwrap() {
        let name = case["name"].as_str().unwrap();
        let people: Vec<Vec<String>> = case["calls"]
            .as_array()
            .unwrap()
            .iter()
            .map(|c| {
                c["people"]
                    .as_array()
                    .unwrap()
                    .iter()
                    .map(|p| p.as_str().unwrap().to_string())
                    .collect()
            })
            .collect();
        let calls: Vec<Call> = case["calls"]
            .as_array()
            .unwrap()
            .iter()
            .zip(&people)
            .map(|(c, people)| Call {
                title: c["title"].as_str().unwrap(),
                start: c["start"].as_str().unwrap(),
                minutes: c["minutes"].as_i64().unwrap().into(),
                people,
                agenda: c["agenda"].as_str(),
                my_notes: c["myNotes"].as_str().unwrap(),
                summary: c["summary"].as_str(),
                lines: c["lines"]
                    .as_array()
                    .unwrap()
                    .iter()
                    .map(|line| Line {
                        speaker: line["speaker"].as_str().unwrap(),
                        start_ms: line["startMs"].as_u64().unwrap(),
                        text: line["text"].as_str().unwrap(),
                    })
                    .collect(),
            })
            .collect();
        let (question, max) = (
            case["question"].as_str().unwrap(),
            case["maxChars"].as_u64().unwrap() as usize,
        );
        let got = if case["one"] == true {
            ask_one(&labels, question, &calls[0], max)
        } else {
            ask(&labels, question, &calls, max)
        };
        let expected = &case["expected"];
        match expected["error"].as_str() {
            Some("tooLong") => assert_eq!(got, None, "{name}"),
            _ => assert_eq!(
                got,
                Some(Asked {
                    user: expected["user"].as_str().unwrap().to_string(),
                    taken: expected["taken"].as_u64().unwrap() as usize,
                    left: expected["left"].as_u64().unwrap() as usize,
                    without_transcript: expected["withoutTranscript"].as_bool().unwrap_or(false),
                }),
                "{name}"
            ),
        }
    }
}

// spec: ask R5
#[test]
fn every_brief_question_and_shared_person_matches_the_fixture() {
    use delia_core::ask::{BriefLabels, brief_question, shares_people};
    let fixture: Value = serde_json::from_str(include_str!(
        "../../../../../shared/fixtures/ask/brief.json"
    ))
    .unwrap();
    let l = &fixture["labels"];
    let label = |key: &str| l[key].as_str().unwrap();
    let labels = BriefLabels {
        brief: label("brief"),
        meeting: label("meeting"),
        people: label("people"),
        agenda: label("agenda"),
    };
    let names = |v: &Value| -> Vec<String> {
        v.as_array()
            .unwrap()
            .iter()
            .map(|n| n.as_str().unwrap().to_string())
            .collect()
    };
    for case in fixture["questions"].as_array().unwrap() {
        let question = brief_question(
            &labels,
            case["title"].as_str().unwrap(),
            &names(&case["people"]),
            case["agenda"].as_str().unwrap(),
        );
        assert_eq!(
            question,
            case["question"].as_str().unwrap(),
            "{}",
            case["name"]
        );
    }
    for case in fixture["people"].as_array().unwrap() {
        assert_eq!(
            shares_people(&names(&case["event"]), &names(&case["call"])),
            case["shared"].as_bool().unwrap(),
            "{}",
            case["name"]
        );
    }
}
