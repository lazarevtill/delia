// Spec: docs/specs/people.md
//! A note's meeting file, `notes/<id>/meeting.json` (R1, R2): who was in the call, what it was for and the calendar
//! event it was, beside the note file, whose schema it leaves as it is.

use crate::notes::Side;
use serde::{Deserialize, Serialize};
use std::sync::LazyLock;

/// The version this app writes and reads (R1).
pub const MEETING_VERSION: i64 = 1;

/// R1: what the file holds.
#[derive(Clone, Debug, Default, PartialEq, Eq)]
pub struct MeetingFile {
    pub attendees: Vec<String>,
    pub agenda: Option<String>,
    pub event: Option<EventRef>,
}

/// R1: the calendar event the call was.
#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[serde(deny_unknown_fields, rename_all = "camelCase")]
pub struct EventRef {
    pub id: String,
    pub start_ms: i64,
    pub end_ms: i64,
}

/// The limits of `shared/config/people.json`.
#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct Limits {
    pub max_attendees: usize,
    pub max_name_chars: usize,
    pub max_agenda_chars: usize,
}

pub static LIMITS: LazyLock<Limits> = LazyLock::new(|| {
    serde_json::from_str(include_str!("../../../../../shared/config/people.json"))
        .expect("shared/config/people.json is valid; the fixture test reads files against it")
});

/// The file as it is on disk: the version first, then what it holds.
#[derive(Serialize, Deserialize)]
#[serde(deny_unknown_fields, rename_all = "camelCase")]
struct OnDisk {
    version: i64,
    attendees: Vec<String>,
    agenda: Option<String>,
    event: Option<EventRef>,
}

impl Side for MeetingFile {
    const FILE: &'static str = "meeting.json";
    const VERSION: i64 = MEETING_VERSION;

    /// R1: the file as this version reads it; `None` when it is not valid.
    fn parse(bytes: &[u8]) -> Option<MeetingFile> {
        let on_disk: OnDisk = serde_json::from_slice(bytes).ok()?;
        let file = MeetingFile {
            attendees: on_disk.attendees,
            agenda: on_disk.agenda,
            event: on_disk.event,
        };
        (on_disk.version == MEETING_VERSION && valid(&file)).then_some(file)
    }

    /// R1: indented JSON with a final newline.
    fn write(&self) -> Vec<u8> {
        let mut text = serde_json::to_string_pretty(&OnDisk {
            version: MEETING_VERSION,
            attendees: self.attendees.clone(),
            agenda: self.agenda.clone(),
            event: self.event.clone(),
        })
        .expect("a meeting file always serializes");
        text.push('\n');
        text.into_bytes()
    }
}

/// R4: what the calendar event a recording took brings to its meeting file.
pub struct FromEvent<'a> {
    pub id: &'a str,
    pub start_ms: i64,
    pub end_ms: i64,
    pub attendees: &'a [String],
    pub agenda: &'a str,
}

/// R4: `file` with the event a recording took: the event's people when the file has none, by R1's rules (each
/// without its leading and trailing whitespace, blank ones, repeats ignoring case and ones longer than `maxNameChars`
/// dropped, the first `maxAttendees`), its agenda when the file has none (none when blank, else its first
/// `maxAgendaChars` characters), and the event itself.
pub fn with_event(file: &MeetingFile, event: &FromEvent, limits: &Limits) -> MeetingFile {
    let attendees = if file.attendees.is_empty() {
        let mut kept: Vec<String> = Vec::new();
        for name in event.attendees.iter().map(|n| n.trim()) {
            let repeat = kept.iter().any(|k| k.to_lowercase() == name.to_lowercase());
            if !name.is_empty() && !repeat && name.chars().count() <= limits.max_name_chars {
                kept.push(name.to_string());
            }
        }
        kept.truncate(limits.max_attendees);
        kept
    } else {
        file.attendees.clone()
    };
    let agenda = file.agenda.clone().or_else(|| {
        (!event.agenda.trim().is_empty())
            .then(|| event.agenda.chars().take(limits.max_agenda_chars).collect())
    });
    MeetingFile {
        attendees,
        agenda,
        event: Some(EventRef {
            id: event.id.to_string(),
            start_ms: event.start_ms,
            end_ms: event.end_ms,
        }),
    }
}

/// R1: at most `maxAttendees` names, each not blank, without leading or trailing whitespace, at most `maxNameChars`
/// characters and different from the others ignoring case; an agenda that is not blank and at most `maxAgendaChars`
/// characters; an event with an id that ends after it starts.
pub fn valid(file: &MeetingFile) -> bool {
    let limits = &*LIMITS;
    let names = file.attendees.len() <= limits.max_attendees
        && file.attendees.iter().enumerate().all(|(i, name)| {
            !name.is_empty()
                && name.trim() == name
                && name.chars().count() <= limits.max_name_chars
                && !file.attendees[..i]
                    .iter()
                    .any(|other| other.to_lowercase() == name.to_lowercase())
        });
    let agenda = file
        .agenda
        .as_ref()
        .is_none_or(|a| !a.trim().is_empty() && a.chars().count() <= limits.max_agenda_chars);
    let event = file
        .event
        .as_ref()
        .is_none_or(|e| !e.id.is_empty() && e.end_ms > e.start_ms);
    names && agenda && event
}
