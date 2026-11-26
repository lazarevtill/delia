// Spec: docs/specs/calendar.md
// Replays shared/fixtures/calendar-link/events.json through the meetings of a calendar link's answer, each file as it is
// and with CRLF line ends, as a server sends it.

use delia_core::calendar::{Event, EventLimits};
use delia_core::ics::{Civil, Read, meetings};
use serde_json::{Value, json};
use std::path::Path;

/// Milliseconds since 1970 of `at` read as UTC (Howard Hinnant's `days_from_civil`).
fn civil_ms(at: Civil) -> i64 {
    let y = if at.month <= 2 { at.year - 1 } else { at.year };
    let era = y.div_euclid(400);
    let yoe = y - era * 400;
    let doy = (153 * ((at.month + 9) % 12) + 2) / 5 + at.day - 1;
    let days = era * 146_097 + yoe * 365 + yoe / 4 - yoe / 100 + doy - 719_468;
    ((days * 24 + at.hour) * 60 + at.minute) * 60_000 + at.second * 1_000
}

fn view(e: &Event) -> Value {
    json!({
        "id": e.id, "title": e.title, "startMs": e.start_ms, "endMs": e.end_ms,
        "conference": e.conference, "attendees": e.attendees, "agenda": e.agenda,
    })
}

fn crlf(bytes: &[u8]) -> Vec<u8> {
    bytes
        .iter()
        .flat_map(|b| match b {
            b'\n' => vec![b'\r', b'\n'],
            b => vec![*b],
        })
        .collect()
}

// spec: calendar R15
#[test]
fn link_fixtures_match() {
    let dir =
        Path::new(env!("CARGO_MANIFEST_DIR")).join("../../../../shared/fixtures/calendar-link");
    let fixture: Value =
        serde_json::from_str(&std::fs::read_to_string(dir.join("events.json")).unwrap()).unwrap();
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
    let local = fixture["localMinutes"].as_i64().unwrap();
    let zones = fixture["zoneMinutes"].as_object().unwrap();
    let zone = |name: Option<&str>, at: Civil| {
        let offset = match name {
            None => local,
            Some(name) => zones.get(name)?.as_i64()?,
        };
        Some(civil_ms(at) - offset * 60_000)
    };
    let cases = fixture["cases"].as_array().unwrap();
    assert!(!cases.is_empty());
    for case in cases {
        let name = case["name"].as_str().unwrap();
        let file = std::fs::read(dir.join(case["file"].as_str().unwrap())).unwrap();
        let read = Read {
            from_ms: case["fromMs"].as_i64().unwrap(),
            to_ms: case["toMs"].as_i64().unwrap(),
            max: case["max"].as_u64().unwrap() as usize,
            limits: &limits,
            max_value_chars: fixture["maxValueChars"].as_u64().unwrap() as usize,
            max_steps: fixture["maxRepeatSteps"].as_u64().unwrap(),
            zone: &zone,
        };
        for (ends, bytes) in [("LF", file.clone()), ("CRLF", crlf(&file))] {
            match meetings(&bytes, &read) {
                Ok(events) => {
                    let got: Value = events.iter().map(view).collect();
                    assert_eq!(got, case["events"], "{name} ({ends})");
                }
                Err(e) => assert_eq!(Some(e.code()), case["error"].as_str(), "{name} ({ends})"),
            }
        }
    }
}
