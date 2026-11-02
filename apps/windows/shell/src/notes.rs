// Spec: docs/specs/recording.md
// Spec: docs/specs/note.md
// Ported from Coucou windows/src-tauri/src/notes/mod.rs (77cca6f). MIT License, Copyright (c) 2026 Louis Raillé.
//! The note commands (recording R22 to R26, note R9): thin, off the UI thread where they touch the recorder, and
//! forwarding what the recorder and the runner report as events.

use crate::export;
use crate::strings::s;
use delia_core::markdown::MarkdownLabels;
use delia_core::note::{Language, Note};
use delia_notes::{Labels, Notes, NotesEvent, Progress, RecorderStatus, SpeechEngines, StartError};
use delia_store::note_file::write_note;
use delia_store::notes::NoteStore;
use serde::Serialize;
use serde_json::Value;
use std::sync::Arc;
use tauri::{AppHandle, Emitter, Manager, State};

/// The note commands hold the Notes of one app.
pub struct NotesState {
    notes: Arc<Notes>,
}

/// Opens the notes of the running app: the store under the data folder, Delia's engines on its models, and the
/// speaker names from the strings. Every event the runner and the recorder report reaches the window.
pub fn open(app: &AppHandle, models_dir: std::path::PathBuf, store: NoteStore) -> NotesState {
    let handle = app.clone();
    let emit = Arc::new(move |event: NotesEvent| match event {
        NotesEvent::Changed(id) => {
            let _ = handle.emit("notes-changed", &Changed { id: &id });
        }
        NotesEvent::Progress(progress) => {
            let _ = handle.emit("notes-progress", &progress_view(&progress));
        }
        NotesEvent::Recorder(status) => {
            let _ = handle.emit("recorder-status", &status_view(&handle, &status));
        }
    });
    let notes = Arc::new(Notes::open(
        store,
        Arc::new(SpeechEngines { models_dir }),
        Labels {
            me: s::notes_speaker_me(),
            person: s::notes_speaker_person("{0}"),
        },
        emit,
    ));
    NotesState { notes }
}

/// The payload of `notes-changed`.
#[derive(Serialize)]
struct Changed<'a> {
    id: &'a str,
}

/// One note as the list shows it.
#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
struct NoteListItem {
    id: String,
    title: String,
    start_ms: i64,
    end_ms: Option<i64>,
    start_local: String,
    status: String,
}

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
pub struct ListAnswer {
    notes: Vec<NoteListItem>,
    unreadable: usize,
}

/// One source of the recorder as the UI shows it; `level` is permille, 0 to 1000.
#[derive(Serialize, Clone)]
#[serde(rename_all = "camelCase")]
struct SourceView {
    kind: String,
    connected: bool,
    device: String,
    level: u16,
    warnings: Vec<String>,
}

#[derive(Serialize, Clone)]
#[serde(rename_all = "camelCase")]
struct ProgressView {
    id: String,
    stage: String,
    done_ms: u64,
    total_ms: u64,
}

/// The payload of `recorder-status` and the answer of `notes_status`.
#[derive(Serialize, Clone, Default)]
#[serde(rename_all = "camelCase")]
pub struct StatusView {
    recording: Option<String>,
    elapsed_ms: u64,
    can_record: bool,
    sources: Vec<SourceView>,
    progress: Option<ProgressView>,
}

fn progress_view(progress: &Progress) -> ProgressView {
    ProgressView {
        id: progress.id.clone(),
        stage: match progress.stage {
            delia_notes::ProgressStage::Microphone => "microphone".into(),
            delia_notes::ProgressStage::System => "system".into(),
            delia_notes::ProgressStage::Speakers => "speakers".into(),
            delia_notes::ProgressStage::Saving => "saving".into(),
        },
        done_ms: progress.done_ms,
        total_ms: progress.total_ms,
    }
}

fn status_view(app: &AppHandle, status: &RecorderStatus) -> StatusView {
    let state = app.state::<NotesState>();
    let can_record = state.notes.engines_installed(Language::Auto);
    StatusView {
        recording: status.recording.clone(),
        elapsed_ms: status.elapsed_ms,
        can_record,
        sources: status
            .sources
            .iter()
            .map(|source| SourceView {
                kind: source.kind.as_str().into(),
                connected: source.connected,
                device: source.device.clone(),
                level: (source.level * 1000.0).round().clamp(0.0, 1000.0) as u16,
                warnings: source
                    .warnings
                    .iter()
                    .map(|w| w.as_str().to_string())
                    .collect(),
            })
            .collect(),
        progress: status
            .recording
            .is_none()
            .then(|| state.notes.progress())
            .flatten()
            .map(|p| progress_view(&p)),
    }
}

fn list_item(note: &Note) -> NoteListItem {
    NoteListItem {
        id: note.id.clone(),
        title: note.title.clone(),
        start_ms: note.start_ms,
        end_ms: note.end_ms,
        start_local: note.start_local.clone(),
        status: note.status.as_str().into(),
    }
}

/// `YYYY-MM-DD HH:MM` in the computer's local time, from `GetLocalTime`.
pub fn local_stamp() -> String {
    use windows_sys::Win32::Foundation::SYSTEMTIME;
    use windows_sys::Win32::System::SystemInformation::GetLocalTime;
    let mut now = SYSTEMTIME {
        wYear: 0,
        wMonth: 0,
        wDayOfWeek: 0,
        wDay: 0,
        wHour: 0,
        wMinute: 0,
        wSecond: 0,
        wMilliseconds: 0,
    };
    // SAFETY: `now` is an out parameter that GetLocalTime fills.
    unsafe { GetLocalTime(&mut now) };
    format!(
        "{:04}-{:02}-{:02} {:02}:{:02}",
        now.wYear, now.wMonth, now.wDay, now.wHour, now.wMinute
    )
}

/// Letters, digits, spaces and `-` are kept, every other character becomes a space, whitespace collapses, and an
/// empty result is `Delia notes`. The `.md` suffix is appended.
pub fn export_file_name(title: &str) -> String {
    let mut name = String::new();
    let mut space = false;
    for character in title.chars() {
        if character.is_alphanumeric() || character == '-' {
            if space && !name.is_empty() {
                name.push(' ');
            }
            space = false;
            name.push(character);
        } else {
            space = true;
        }
    }
    let name = name.trim_end();
    let name = if name.is_empty() { "Delia notes" } else { name };
    format!("{name}.md")
}

/// What Record says when a start fails, in the order the errors are checked (R25).
fn start_error(error: StartError) -> String {
    match error {
        StartError::AlreadyRecording => s::record_error_busy(),
        StartError::ModelMissing => s::record_needs_model(),
        StartError::NoAudio => s::record_error_no_audio(),
        StartError::Io(reason) => s::record_error_other(&reason),
    }
}

#[tauri::command]
pub fn notes_list(state: State<NotesState>) -> ListAnswer {
    let (notes, unreadable) = state.notes.list();
    ListAnswer {
        notes: notes.iter().map(list_item).collect(),
        unreadable,
    }
}

/// The note file as it is stored, verbatim.
#[tauri::command]
pub fn notes_get(state: State<NotesState>, id: String) -> Option<Value> {
    state
        .notes
        .get(&id)
        .map(|note| serde_json::from_slice(&write_note(&note)).expect("the canonical note parses"))
}

#[tauri::command]
pub async fn notes_start(state: State<'_, NotesState>) -> Result<String, String> {
    let notes = Arc::clone(&state.notes);
    tauri::async_runtime::spawn_blocking(move || {
        let stamp = local_stamp();
        let title = s::notes_title_default(stamp.get(5..).unwrap_or(&stamp));
        notes
            .start(title, stamp, Language::Auto)
            .map_err(start_error)
    })
    .await
    .map_err(|e| e.to_string())?
}

#[tauri::command]
pub async fn notes_stop(state: State<'_, NotesState>) -> Result<(), String> {
    let notes = Arc::clone(&state.notes);
    tauri::async_runtime::spawn_blocking(move || notes.stop())
        .await
        .map_err(|e| e.to_string())?
}

#[tauri::command]
pub async fn notes_retry(state: State<'_, NotesState>, id: String) -> Result<(), String> {
    let notes = Arc::clone(&state.notes);
    tauri::async_runtime::spawn_blocking(move || notes.retry(&id))
        .await
        .map_err(|e| e.to_string())?
}

/// The Markdown export (note R9): ask where with the Save As dialog, which confirms before overwriting; cancelling
/// writes no file and never changes the stored note.
#[tauri::command]
pub async fn notes_export(
    app: AppHandle,
    state: State<'_, NotesState>,
    id: String,
) -> Result<Option<String>, String> {
    let notes = Arc::clone(&state.notes);
    let owner = app
        .get_webview_window("main")
        .and_then(|window| window.hwnd().ok())
        .map(|hwnd| hwnd.0 as isize)
        .unwrap_or(0);
    tauri::async_runtime::spawn_blocking(move || {
        let Some(note) = notes.get(&id) else {
            return Err("no note with that id".into());
        };
        let labels = MarkdownLabels {
            transcript: &s::export_transcript(),
            minutes: &s::export_minutes(),
        };
        let text = delia_core::markdown::markdown(&note, &labels);
        let name = export_file_name(&note.title);
        let chosen = export::choose_path(owner, &name, &s::notes_action_export())?;
        export::write_selected(chosen, &text)
    })
    .await
    .map_err(|e| e.to_string())?
}

#[tauri::command]
pub fn notes_status(app: AppHandle, state: State<NotesState>) -> StatusView {
    status_view(&app, &state.notes.status())
}

#[cfg(test)]
mod tests {
    use super::export_file_name;

    #[test]
    fn export_file_name_keeps_letters_digits_spaces_and_hyphens() {
        assert_eq!(
            export_file_name("Звонок · 11-02 09:00"),
            "Звонок 11-02 09 00.md"
        );
        assert_eq!(export_file_name("***"), "Delia notes.md");
        assert_eq!(
            export_file_name("  Call — with  spaces "),
            "Call with spaces.md"
        );
    }
}
