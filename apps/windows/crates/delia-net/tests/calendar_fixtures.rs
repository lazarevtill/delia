// Spec: docs/specs/calendar.md
// Replays shared/fixtures/calendar/events.json through the reading of a Google Calendar answer.

use delia_core::calendar::EventLimits;
use delia_net::calendar::events;
use serde_json::Value;

// spec: calendar R1
#[test]
fn events_fixtures_match() {
    let fixture: Value = serde_json::from_str(include_str!(
        "../../../../../shared/fixtures/calendar/events.json"
    ))
    .unwrap();
    let hosts: Vec<String> = fixture["conferenceHosts"]
        .as_array()
        .unwrap()
        .iter()
        .map(|h| h.as_str().unwrap().to_string())
        .collect();
    let limits = EventLimits {
        conference_hosts: &hosts,
        max_attendees: fixture["maxAttendees"].as_u64().unwrap() as usize,
        max_agenda_chars: fixture["maxAgendaChars"].as_u64().unwrap() as usize,
    };
    for case in fixture["cases"].as_array().unwrap() {
        let name = case["name"].as_str().unwrap();
        let got: Vec<Value> = events(&case["answer"], &limits)
            .iter()
            .map(|e| {
                serde_json::json!({
                    "id": e.id, "title": e.title, "startMs": e.start_ms, "endMs": e.end_ms,
                    "conference": e.conference, "attendees": e.attendees, "agenda": e.agenda,
                    "links": e.links,
                })
            })
            .collect();
        assert_eq!(Value::Array(got), case["events"], "{name}");
    }
}
