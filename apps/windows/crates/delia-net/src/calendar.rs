// Spec: docs/specs/calendar.md
//! R1: the events of a Google Calendar `events.list` answer that a recording or the home can use: timed, titled, not
//! cancelled and not declined by the user, with whether each has a conference link, its attendees, its agenda and its
//! links.

use delia_core::calendar::{Event, parse_time};
use serde_json::Value;

/// How an answer's events are read (`shared/config/calendar.json`).
pub struct EventLimits<'a> {
    /// A location naming one of these hosts is a conference link.
    pub conference_hosts: &'a [String],
    pub max_attendees: usize,
    pub max_agenda_chars: usize,
}

/// R8: the fields of an `events.list` answer that `events` reads, and the next page's token: all a read asks for.
pub const FIELDS: &str = "nextPageToken,items(id,summary,status,start(dateTime),end(dateTime),\
attendees(displayName,email,self,resource,responseStatus),hangoutLink,conferenceData(entryPoints(uri)),location,description)";

/// R1: the answer's events, in its order.
pub fn events(answer: &Value, limits: &EventLimits) -> Vec<Event> {
    let items = answer["items"]
        .as_array()
        .map(Vec::as_slice)
        .unwrap_or_default();
    items
        .iter()
        .filter_map(|item| event(item, limits))
        .collect()
}

fn event(item: &Value, limits: &EventLimits) -> Option<Event> {
    let id = item["id"].as_str().filter(|id| !id.is_empty())?;
    let title = item["summary"]
        .as_str()
        .map(str::trim)
        .filter(|t| !t.is_empty())?;
    // An all-day event has a `date` and no `dateTime`.
    let start_ms = parse_time(item["start"]["dateTime"].as_str()?)?;
    let end_ms = parse_time(item["end"]["dateTime"].as_str()?)?;
    let people = item["attendees"]
        .as_array()
        .map(Vec::as_slice)
        .unwrap_or_default();
    let declined = people
        .iter()
        .any(|a| a["self"] == true && a["responseStatus"] == "declined");
    if end_ms <= start_ms || item["status"] == "cancelled" || declined {
        return None;
    }
    let location = item["location"].as_str().unwrap_or_default();
    let entries: Vec<&str> = item["conferenceData"]["entryPoints"]
        .as_array()
        .map(Vec::as_slice)
        .unwrap_or_default()
        .iter()
        .filter_map(|p| p["uri"].as_str())
        .collect();
    let conference = item["hangoutLink"].is_string()
        || !entries.is_empty()
        || limits
            .conference_hosts
            .iter()
            .any(|host| location.contains(host.as_str()));
    let links = item["hangoutLink"]
        .as_str()
        .into_iter()
        .chain(entries)
        .chain(Some(location).filter(|l| !l.trim().is_empty()))
        .map(str::to_string)
        .collect();
    let attendees = people
        .iter()
        .filter(|a| a["self"] != true && a["resource"] != true)
        .filter_map(|a| {
            let named = a["displayName"]
                .as_str()
                .map(str::trim)
                .filter(|n| !n.is_empty());
            named.or_else(|| {
                a["email"]
                    .as_str()?
                    .split('@')
                    .next()
                    .map(str::trim)
                    .filter(|n| !n.is_empty())
            })
        })
        .take(limits.max_attendees)
        .map(str::to_string)
        .collect();
    let agenda = item["description"]
        .as_str()
        .unwrap_or_default()
        .chars()
        .take(limits.max_agenda_chars)
        .collect();
    Some(Event {
        id: id.to_string(),
        title: title.to_string(),
        start_ms,
        end_ms,
        conference,
        attendees,
        agenda,
        links,
    })
}
