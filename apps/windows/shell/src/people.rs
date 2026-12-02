// Spec: docs/specs/people.md
//! A call's people on the note page (R3): read from its meeting file and saved there, the list taken by R1's rules
//! first, as the page's own checks are only for showing why a name was refused.

use crate::notes::NotesState;
use crate::strings::s;
use delia_core::calendar::Event;
use delia_core::log::log;
use delia_notes::Notes;
use delia_store::meeting_file::{EventRef, FromEvent, LIMITS, MeetingFile, with_event};
use delia_store::notes::NoteStore;
use delia_store::summary_file::Loaded;
use serde::Serialize;
use std::collections::HashMap;
use std::sync::Mutex;
use tauri::{AppHandle, Emitter, State};

/// Every write of a meeting file reads and writes it under this lock, so two changes never undo each other; a summary
/// run's last check that the people it sent are still the note's holds it too (summary R14).
pub(crate) static MEETING: Mutex<()> = Mutex::new(());

/// What the page shows of a call's meeting file.
#[derive(Serialize, Debug, PartialEq, Eq)]
#[serde(rename_all = "camelCase")]
pub struct MeetingView {
    attendees: Vec<String>,
    agenda: Option<String>,
    /// A newer version wrote the file, so it shows as none and takes no change (R2, R3).
    newer: bool,
}

fn view(loaded: Loaded<MeetingFile>) -> MeetingView {
    match loaded {
        Loaded::File(file) => MeetingView {
            attendees: file.attendees,
            agenda: file.agenda,
            newer: false,
        },
        Loaded::None => MeetingView {
            attendees: Vec::new(),
            agenda: None,
            newer: false,
        },
        Loaded::Newer => MeetingView {
            attendees: Vec::new(),
            agenda: None,
            newer: true,
        },
    }
}

/// R3: the call's people and agenda.
#[tauri::command(async)]
pub fn notes_meeting(state: State<NotesState>, id: String) -> Result<MeetingView, String> {
    let loaded = state
        .notes
        .store()
        .load_meeting(&id)
        .map_err(|e| s::error_unexpected(&e.to_string()))?;
    Ok(view(loaded))
}

/// Note R7: every call's people by note id, for the list's rows, read as a reader that changes nothing reads them
/// (R2); a note with none, or whose meeting file cannot be read, is left out.
// shortcut: reads every note's meeting file on each call, as the search's person list does; keep them in memory when
// that grows slow.
#[tauri::command(async)]
pub fn notes_attendees(state: State<NotesState>) -> HashMap<String, Vec<String>> {
    let ids = state.notes.list().0.into_iter().map(|header| header.id);
    attendees_of(state.notes.store(), ids)
}

fn attendees_of(
    store: &NoteStore,
    ids: impl IntoIterator<Item = String>,
) -> HashMap<String, Vec<String>> {
    ids.into_iter()
        .filter_map(|id| match store.read_meeting(&id) {
            Ok(Some(meeting)) if !meeting.attendees.is_empty() => Some((id, meeting.attendees)),
            _ => None,
        })
        .collect()
}

/// Calendar R16: the calendar event each call was, by note id, the occurrence's id and start, so the Meetings page
/// offers Open note on its meeting; a note with none, or whose meeting file cannot be read, is left out.
// shortcut: reads every note's meeting file on each call, as `notes_attendees` does; keep them in memory when that
// grows slow.
#[tauri::command(async)]
pub fn notes_events(state: State<NotesState>) -> HashMap<String, EventRef> {
    let store = state.notes.store();
    state
        .notes
        .list()
        .0
        .into_iter()
        .filter_map(|header| match store.read_meeting(&header.id) {
            Ok(Some(MeetingFile {
                event: Some(event), ..
            })) => Some((header.id, event)),
            _ => None,
        })
        .collect()
}

/// R3: saves the call's people, taken by R1's rules, and keeps the rest of its meeting file.
#[tauri::command(async)]
pub fn notes_set_attendees(
    app: AppHandle,
    state: State<NotesState>,
    id: String,
    attendees: Vec<String>,
) -> Result<MeetingView, String> {
    if state.notes.get(&id).is_none() {
        return Err(s::notes_error_gone());
    }
    let attendees = attendees_from(attendees)?;
    let _meeting = MEETING.lock().unwrap();
    let store = state.notes.store();
    let mut file = match store
        .load_meeting(&id)
        .map_err(|e| s::error_unexpected(&e.to_string()))?
    {
        Loaded::File(file) => file,
        Loaded::None => MeetingFile::default(),
        Loaded::Newer => return Err(s::people_error_newer()),
    };
    file.attendees = attendees;
    store
        .save_meeting(&id, &file)
        .map_err(|e| s::notes_error_save_failed(&e.to_string()))?;
    // Search R2: a search narrowed by person runs again.
    let _ = app.emit("meeting-changed", &crate::notes::Changed { id: &id });
    Ok(view(Loaded::File(file)))
}

/// R4, calendar R10: the meeting file of the note a recording made takes the event it took; one a newer version
/// wrote stays as it is. A failure is logged and the recording goes on.
pub(crate) fn take_event(notes: &Notes, id: &str, event: &Event) {
    let _meeting = MEETING.lock().unwrap();
    let store = notes.store();
    let file = match store.load_meeting(id) {
        Ok(Loaded::File(file)) => file,
        Ok(Loaded::None) => MeetingFile::default(),
        Ok(Loaded::Newer) => return,
        Err(e) => {
            log(
                "a recording could not read its meeting file",
                &[("error", &e)],
            );
            return;
        }
    };
    let from = FromEvent {
        id: &event.id,
        start_ms: event.start_ms,
        end_ms: event.end_ms,
        attendees: &event.attendees,
        agenda: &event.agenda,
    };
    if let Err(e) = store.save_meeting(id, &with_event(&file, &from, &LIMITS)) {
        log(
            "a recording could not keep its event's people",
            &[("error", &e)],
        );
    }
}

/// R1, R3: the names without their leading and trailing whitespace, blank ones and repeats ignoring case dropped, the
/// first kept; refused when one is longer than `maxNameChars` or there are more than `maxAttendees`.
fn attendees_from(names: Vec<String>) -> Result<Vec<String>, String> {
    let mut kept: Vec<String> = Vec::new();
    for name in names {
        let name = name.trim();
        if name.is_empty() || kept.iter().any(|k| k.to_lowercase() == name.to_lowercase()) {
            continue;
        }
        if name.chars().count() > LIMITS.max_name_chars {
            return Err(s::people_error_too_long(&LIMITS.max_name_chars.to_string()));
        }
        kept.push(name.to_string());
    }
    if kept.len() > LIMITS.max_attendees {
        return Err(s::people_error_too_many(&LIMITS.max_attendees.to_string()));
    }
    Ok(kept)
}

#[cfg(test)]
mod tests {
    use super::{attendees_from, attendees_of};
    use delia_store::meeting_file::{LIMITS, MeetingFile};
    use delia_store::notes::NoteStore;
    use std::collections::HashMap;
    use std::fs;

    // spec: people R2
    // spec: note R7
    #[test]
    fn the_list_reads_each_calls_people_and_changes_no_file() {
        let root = std::env::temp_dir().join(format!("delia-people-list-{}", std::process::id()));
        let _ = fs::remove_dir_all(&root);
        let store = NoteStore::at(root.clone()).unwrap();
        let ids: Vec<String> = (0..4)
            .map(|_| store.create(1_763_380_000_000).unwrap())
            .collect();
        let file = |i: usize| root.join(&ids[i]).join("meeting.json");
        let people = MeetingFile {
            attendees: vec!["Ana Ruiz".into()],
            ..MeetingFile::default()
        };
        store.save_meeting(&ids[0], &people).unwrap();
        let newer = br#"{"version":2,"attendees":["Bo"]}"#;
        fs::write(file(1), newer).unwrap();
        let broken = b"{ not json";
        fs::write(file(2), broken).unwrap();
        // The fourth note has no meeting file.
        assert_eq!(
            attendees_of(&store, ids.clone()),
            HashMap::from([(ids[0].clone(), vec!["Ana Ruiz".to_string()])])
        );
        assert_eq!(fs::read(file(1)).unwrap(), newer);
        assert_eq!(fs::read(file(2)).unwrap(), broken);
        for id in &ids {
            assert!(!root.join(id).join("meeting.json.bad").exists());
        }
        assert!(!file(3).exists());
        let _ = fs::remove_dir_all(&root);
    }

    // spec: people R3
    #[test]
    fn the_shell_takes_the_list_by_the_file_rules_before_it_saves() {
        let names = |list: &[&str]| list.iter().map(|n| n.to_string()).collect::<Vec<_>>();
        assert_eq!(
            attendees_from(names(&[" Ana Ruiz ", "", "ana ruiz", "Боб", "  "])).unwrap(),
            names(&["Ana Ruiz", "Боб"])
        );
        assert!(attendees_from(names(&[&"N".repeat(LIMITS.max_name_chars + 1)])).is_err());
        let many: Vec<String> = (0..=LIMITS.max_attendees)
            .map(|i| format!("P{i}"))
            .collect();
        assert!(attendees_from(many).is_err());
        let full: Vec<String> = (0..LIMITS.max_attendees).map(|i| format!("P{i}")).collect();
        assert_eq!(attendees_from(full.clone()).unwrap(), full);
    }
}
