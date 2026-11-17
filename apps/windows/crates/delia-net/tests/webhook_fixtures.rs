// Spec: docs/specs/webhook.md
// Replays shared/fixtures/webhook/webhook.json through the webhook's address (R1) and its body (R2).

use delia_net::webhook::{Call, CallLine, Format, payload, webhook_host, webhook_url};
use serde_json::Value;

fn fixture() -> Value {
    serde_json::from_str(include_str!(
        "../../../../../shared/fixtures/webhook/webhook.json"
    ))
    .unwrap()
}

// spec: webhook R1
#[test]
fn an_address_is_taken_as_typed_or_refused_with_why() {
    for case in fixture()["urls"].as_array().unwrap() {
        let text = case["text"].as_str().unwrap();
        let expected = &case["expected"];
        match expected.get("url") {
            Some(url) => {
                assert_eq!(webhook_url(text).as_deref().ok(), url.as_str(), "{text}");
                assert_eq!(
                    webhook_host(text).as_deref(),
                    expected["host"].as_str(),
                    "{text}"
                );
            }
            None => assert_eq!(
                webhook_url(text).map_err(|e| e.code()),
                Err(expected["error"].as_str().unwrap()),
                "{text}"
            ),
        }
    }
}

// spec: webhook R2
#[test]
fn a_call_goes_as_json_or_as_a_slack_message() {
    let fixture = fixture();
    let label = fixture["minutesLabel"].as_str().unwrap();
    for case in fixture["payloads"].as_array().unwrap() {
        let c = &case["call"];
        let people: Vec<String> = c["people"]
            .as_array()
            .unwrap()
            .iter()
            .map(|p| p.as_str().unwrap().to_string())
            .collect();
        let call = Call {
            title: c["title"].as_str().unwrap(),
            start: c["start"].as_str().unwrap(),
            start_ms: c["startMs"].as_i64().unwrap(),
            minutes: c["minutes"].as_u64().unwrap(),
            people: &people,
            agenda: c["agenda"].as_str(),
            my_notes: c["myNotes"].as_str().unwrap(),
            summary: c["summary"].as_str(),
            lines: c["lines"]
                .as_array()
                .unwrap()
                .iter()
                .map(|l| CallLine {
                    speaker: l["speaker"].as_str().unwrap(),
                    start: l["start"].as_str().unwrap().to_string(),
                    start_ms: l["startMs"].as_u64().unwrap(),
                    text: l["text"].as_str().unwrap(),
                })
                .collect(),
        };
        let format = Format::parse(case["format"].as_str().unwrap()).unwrap();
        let slack = case["slackChars"].as_u64().unwrap() as usize;
        assert_eq!(
            payload(&call, format, label, slack),
            case["expected"],
            "{}",
            case["name"]
        );
    }
}
