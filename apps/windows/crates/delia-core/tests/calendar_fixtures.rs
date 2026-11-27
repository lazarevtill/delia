// Spec: docs/specs/calendar.md
// Replays shared/fixtures/calendar/ and calendar-overlap/ through the calendar rules.

use delia_core::calendar::{
    Call, Event, choose, heads_up, heads_up_together, next_heads_up, parse_time, spend_heads_up,
    taken, titled,
};
use serde_json::Value;

fn fixture(text: &str) -> Value {
    serde_json::from_str(text).unwrap()
}

fn strings(value: &Value) -> Vec<String> {
    value
        .as_array()
        .unwrap()
        .iter()
        .map(|s| s.as_str().unwrap().to_string())
        .collect()
}

fn events(value: &Value) -> Vec<Event> {
    value
        .as_array()
        .unwrap()
        .iter()
        .map(|e| Event {
            id: e["id"].as_str().unwrap().to_string(),
            title: e["title"].as_str().unwrap().to_string(),
            start_ms: e["startMs"].as_i64().unwrap(),
            end_ms: e["endMs"].as_i64().unwrap(),
            conference: e["conference"].as_bool().unwrap(),
            attendees: Vec::new(),
            agenda: String::new(),
            // The fixtures of shared/fixtures/calendar/ name no link.
            links: e.get("links").map(strings).unwrap_or_default(),
        })
        .collect()
}

// spec: calendar R1
#[test]
fn time_fixtures_match() {
    let fixture = fixture(include_str!(
        "../../../../../shared/fixtures/calendar/time.json"
    ));
    for case in fixture["cases"].as_array().unwrap() {
        let text = case["text"].as_str().unwrap();
        assert_eq!(parse_time(text), case["ms"].as_i64(), "{text:?}");
    }
}

// spec: calendar R2
#[test]
fn choice_fixtures_match() {
    let fixture = fixture(include_str!(
        "../../../../../shared/fixtures/calendar/rules.json"
    ));
    for case in fixture["choice"].as_array().unwrap() {
        let name = case["name"].as_str().unwrap();
        let events = events(&case["events"]);
        let lead = case["leadMinutes"].as_i64().unwrap() * 60_000;
        let chosen = choose(
            &events,
            case["nowMs"].as_i64().unwrap(),
            lead,
            &Call::default(),
        )
        .map(|e| e.id.as_str());
        assert_eq!(chosen, case["chosen"].as_str(), "{name}");
    }
}

// spec: calendar R10
#[test]
fn recording_fixtures_match() {
    let fixture = fixture(include_str!(
        "../../../../../shared/fixtures/calendar/recording.json"
    ));
    let events = events(&fixture["events"]);
    let lead = fixture["leadMinutes"].as_i64().unwrap() * 60_000;
    for case in fixture["cases"].as_array().unwrap() {
        let name = case["name"].as_str().unwrap();
        let now = case["nowMs"].as_i64().unwrap();
        let got = taken(&events, case["named"].as_str(), now, lead, &Call::default())
            .map(|e| e.id.as_str());
        assert_eq!(got, case["taken"].as_str(), "{name}");
    }
}

// spec: calendar R2 R10
#[test]
fn overlap_choice_fixtures_match() {
    let fixture = fixture(include_str!(
        "../../../../../shared/fixtures/calendar-overlap/choice.json"
    ));
    let lead = fixture["leadMinutes"].as_i64().unwrap() * 60_000;
    let overrun = fixture["overrunMinutes"].as_i64().unwrap() * 60_000;
    for case in fixture["cases"].as_array().unwrap() {
        let name = case["name"].as_str().unwrap();
        let events = events(&fixture["events"][case["events"].as_str().unwrap()]);
        let (hosts, titles) = (strings(&case["hosts"]), strings(&case["titles"]));
        let call = Call {
            hosts: &hosts,
            titles: &titles,
            overrun_ms: overrun,
        };
        let now = case["nowMs"].as_i64().unwrap();
        let got = taken(&events, case["named"].as_str(), now, lead, &call).map(|e| e.id.as_str());
        assert_eq!(got, case["taken"].as_str(), "{name}");
    }
}

// spec: calendar R12
#[test]
fn overlap_heads_up_fixtures_match() {
    let fixture = fixture(include_str!(
        "../../../../../shared/fixtures/calendar-overlap/heads-up.json"
    ));
    let events = events(&fixture["events"]);
    let ahead = fixture["headsUpMinutes"].as_i64().unwrap() * 60_000;
    for case in fixture["cases"].as_array().unwrap() {
        let name = case["name"].as_str().unwrap();
        let mut warned = strings(&case["warned"]);
        let named: Vec<String> =
            heads_up_together(&events, case["nowMs"].as_i64().unwrap(), ahead, &mut warned)
                .iter()
                .map(|e| e.id.clone())
                .collect();
        assert_eq!(named, strings(&case["named"]), "{name}");
        assert_eq!(warned, strings(&case["warnedAfter"]), "{name}");
    }
}

// spec: calendar R3
#[test]
fn heads_up_fixtures_match() {
    let fixture = fixture(include_str!(
        "../../../../../shared/fixtures/calendar/rules.json"
    ));
    for case in fixture["headsUp"].as_array().unwrap() {
        let name = case["name"].as_str().unwrap();
        let events = events(&case["events"]);
        let warned: Vec<String> = case["warned"]
            .as_array()
            .unwrap()
            .iter()
            .map(|w| w.as_str().unwrap().to_string())
            .collect();
        let ahead = case["headsUpMinutes"].as_i64().unwrap() * 60_000;
        let due: Vec<&str> = heads_up(&events, case["nowMs"].as_i64().unwrap(), ahead, &warned)
            .iter()
            .map(|e| e.id.as_str())
            .collect();
        let expected: Vec<&str> = case["due"]
            .as_array()
            .unwrap()
            .iter()
            .map(|d| d.as_str().unwrap())
            .collect();
        assert_eq!(due, expected, "{name}");
    }
}

// spec: calendar R4
#[test]
fn title_fixtures_match() {
    let fixture = fixture(include_str!(
        "../../../../../shared/fixtures/calendar/rules.json"
    ));
    for case in fixture["titles"].as_array().unwrap() {
        let name = case["name"].as_str().unwrap();
        let title = titled(
            case["current"].as_str().unwrap(),
            case["given"].as_str().unwrap(),
            case["event"].as_str().unwrap(),
        );
        assert_eq!(title, case["title"].as_str(), "{name}");
    }
}

// spec: calendar R12
#[test]
fn heads_up_offer_fixtures_match() {
    let fixture = fixture(include_str!(
        "../../../../../shared/fixtures/calendar/heads-up.json"
    ));
    let events = events(&fixture["events"]);
    let ahead = fixture["headsUpMinutes"].as_i64().unwrap() * 60_000;
    let ids = |v: &Value| -> Vec<String> {
        v.as_array()
            .unwrap()
            .iter()
            .map(|id| id.as_str().unwrap().to_string())
            .collect()
    };
    for case in fixture["cases"].as_array().unwrap() {
        let name = case["name"].as_str().unwrap();
        let now = case["nowMs"].as_i64().unwrap();
        let mut warned = ids(&case["warned"]);
        let offered = spend_heads_up(&events, now, ahead, &mut warned).map(|e| e.id.clone());
        assert_eq!(offered.as_deref(), case["offered"].as_str(), "{name}");
        assert_eq!(warned, ids(&case["warnedAfter"]), "{name}");
        assert_eq!(
            next_heads_up(&events, now, ahead, &warned),
            case["next"].as_i64(),
            "{name}"
        );
    }
}
