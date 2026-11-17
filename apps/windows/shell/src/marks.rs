// Spec: docs/specs/marks.md
//! The user's highlights on a ready note's transcript (R1, R2): read, changed one at a time under one lock and saved
//! before the window hears `marks-changed`; and the marks the export lists (R3).

use crate::notes::{Changed, NotesState};
use crate::strings::s;
use delia_core::note::{Note, NoteStatus};
use delia_store::marks_file::{LIMITS, Mark, MarkError, MarksFile};
use delia_store::notes::NoteStore;
use delia_store::summary_file::Loaded;
use serde::Serialize;
use std::sync::Mutex;
use tauri::{AppHandle, Emitter, State};

/// R2: one change of the marks at a time.
static LOCK: Mutex<()> = Mutex::new(());

/// R1: what the note page shows: its marks, and whether a newer Delia wrote them.
#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
pub struct MarksView {
    marks: Vec<Mark>,
    newer: bool,
}

#[tauri::command(async)]
pub fn notes_marks(state: State<NotesState>, id: String) -> Result<MarksView, String> {
    Ok(match state.notes.store().load_marks(&id) {
        Ok(Loaded::File(file)) => MarksView {
            marks: file.marks,
            newer: false,
        },
        Ok(Loaded::None) => MarksView {
            marks: Vec::new(),
            newer: false,
        },
        Ok(Loaded::Newer) => MarksView {
            marks: Vec::new(),
            newer: true,
        },
        Err(e) => return Err(s::marks_error_save(&e.to_string())),
    })
}

/// R2: whether the ready note has the line `line` starting at `start_ms` now, the line the user clicked; one
/// re-transcribed under the same id since is another line.
fn has_line(note: &Note, line: &str, start_ms: u64) -> bool {
    note.status == NoteStatus::Ready
        && note
            .lines
            .iter()
            .any(|l| l.id == line && l.start_ms == start_ms)
}

/// R2: the marks of lines the note has now, by id and start; those of lines gone since, which the page no longer
/// shows, go, so they fill no limit.
fn live(note: &Note, mut file: MarksFile) -> MarksFile {
    file.marks.retain(|m| has_line(note, &m.line, m.start_ms));
    file
}

/// R2: highlights the line `line` starting at `start_ms` of the ready note `id`, with `comment`, or takes its highlight
/// off; saved before the window hears `marks-changed`.
#[tauri::command(async)]
pub fn notes_mark(
    app: AppHandle,
    state: State<NotesState>,
    id: String,
    line: String,
    start_ms: u64,
    marked: bool,
    comment: Option<String>,
) -> Result<(), String> {
    let _held = LOCK.lock().unwrap();
    let Some(note) = state.notes.get(&id) else {
        return Err(s::notes_error_gone());
    };
    if marked && !has_line(&note, &line, start_ms) {
        return Err(s::notes_error_changed());
    }
    let store = state.notes.store();
    let before = match store.load_marks(&id) {
        Ok(Loaded::File(file)) => file,
        Ok(Loaded::None) => MarksFile::default(),
        Ok(Loaded::Newer) => return Err(s::marks_error_newer()),
        Err(e) => return Err(s::marks_error_save(&e.to_string())),
    };
    let before = if marked { live(&note, before) } else { before };
    let after = before
        .changed(&line, start_ms, marked, comment.as_deref())
        .map_err(|e| match e {
            MarkError::CommentLong => {
                s::marks_error_comment_long(&LIMITS.max_comment_chars.to_string())
            }
            MarkError::Full => s::marks_error_full(&LIMITS.max_marks.to_string()),
        })?;
    store
        .save_marks(&id, &after)
        .map_err(|e| s::marks_error_save(&e.to_string()))?;
    let _ = app.emit("marks-changed", &Changed { id: &id });
    Ok(())
}

/// R3: the marks the export lists; none when the note has none or a newer version wrote them.
pub(crate) fn exported(store: &NoteStore, id: &str) -> std::io::Result<Vec<Mark>> {
    Ok(match store.load_marks(id)? {
        Loaded::File(file) => file.marks,
        Loaded::None | Loaded::Newer => Vec::new(),
    })
}

#[cfg(test)]
mod tests {
    use super::{has_line, live};
    use delia_core::note::NoteStatus;
    use delia_store::marks_file::{Mark, MarksFile};
    use delia_store::note_file::parse_note;

    // spec: marks R2
    #[test]
    fn a_highlight_goes_only_on_the_line_clicked_by_its_id_and_start() {
        let mut note = parse_note(include_bytes!(
            "../../../../shared/fixtures/note/valid/ready-call.json"
        ))
        .unwrap();
        assert!(has_line(&note, "l1", 75000));
        assert!(
            !has_line(&note, "l1", 75001),
            "a line re-transcribed under the same id"
        );
        assert!(!has_line(&note, "l99", 75000));
        note.status = NoteStatus::Failed;
        assert!(!has_line(&note, "l1", 75000), "only a ready note's lines");
    }

    // spec: marks R2
    #[test]
    fn a_highlight_change_drops_the_marks_of_lines_gone_so_they_fill_no_limit() {
        let note = parse_note(include_bytes!(
            "../../../../shared/fixtures/note/valid/ready-call.json"
        ))
        .unwrap();
        let mark = |line: &str, start_ms| Mark {
            line: line.into(),
            start_ms,
            comment: None,
        };
        let file = MarksFile {
            marks: vec![mark("l1", 1), mark("l1", 75000), mark("l99", 0)],
        };
        assert_eq!(live(&note, file).marks, vec![mark("l1", 75000)]);
    }
}
