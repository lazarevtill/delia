// Spec: docs/specs/recording.md
// Spec: docs/specs/note.md
// Ported from Coucou windows/src-tauri/src/notes/mod.rs (77cca6f). MIT License, Copyright (c) 2026 Louis Raillé.
//! The note commands (recording R22 to R26, note R9): thin, off the UI thread where they touch the recorder, and
//! forwarding what the recorder and the runner report as events.

use crate::export;
use crate::strings::s;
use delia_core::log::log;
use delia_core::markdown::MarkdownLabels;
use delia_core::note::{Language, NoteHeader};
use delia_notes::{
    ActionError, Labels, Notes, NotesEvent, Progress, RecorderStatus, SpeechEngines, StartError,
    SystemRequired,
};
use delia_speech::EngineKind;
use delia_store::DataDir;
use delia_store::note_file::write_note;
use delia_store::notes::NoteStore;
use delia_store::settings::{Settings, load_settings, save_settings};
use serde::Serialize;
use serde_json::Value;
use std::path::PathBuf;
use std::sync::atomic::{AtomicU64, Ordering};
use std::sync::{Arc, Mutex};
use tauri::{AppHandle, Emitter, Manager, State};

/// The note commands hold the Notes of one app, and its settings.
pub struct NotesState {
    pub(crate) notes: Arc<Notes>,
    pub(crate) settings: Mutex<Settings>,
    pub(crate) data_dir: DataDir,
}

/// Opens the notes of the running app: the store under the data folder, Delia's engines on its models, the power
/// request that keeps the PC awake while recording (recording R38) and the speaker names from the strings. Every event
/// the runner and the recorder report reaches the window.
pub fn open(
    app: &AppHandle,
    models_dir: PathBuf,
    store: NoteStore,
    data_dir: DataDir,
) -> NotesState {
    let handle = app.clone();
    let emit = Arc::new(move |event: NotesEvent| match event {
        NotesEvent::Changed(id) => {
            let _ = handle.emit("notes-changed", &Changed { id: &id });
            crate::island::note_changed(&handle, &id);
        }
        NotesEvent::Progress(progress) => {
            let _ = handle.emit("notes-progress", &progress_view(&progress));
            crate::island::note_processing(&progress.id);
        }
        NotesEvent::Recorder(status) => {
            let _ = handle.emit("recorder-status", &status_view(&handle, &status));
            crate::island::recorder(&handle, &status);
            crate::detection::recorder(&status);
            crate::tray::recorder(&handle, status);
        }
        NotesEvent::NeedsEngine(kind) => handle.state::<crate::setup::Setup>().prefer(kind),
    });
    let settings = load_settings(&data_dir);
    let notes = Arc::new(Notes::open(
        store,
        Arc::new(SpeechEngines {
            models_dir,
            downloading: Box::new({
                let app = app.clone();
                move |kind| app.state::<crate::setup::Setup>().downloading(kind)
            }),
        }),
        Arc::new(SystemRequired::new(&s::record_awake())),
        Labels {
            me: s::notes_speaker_me(),
            person: s::notes_speaker_person("{0}"),
            others: s::notes_speaker_others(),
        },
        delia_audio::audio_retention_bytes(),
        emit,
    ));
    NotesState {
        notes,
        settings: Mutex::new(settings),
        data_dir,
    }
}

/// Numbers each status the window is sent, by event or by answer, so it keeps the newest whichever arrives last.
static NEXT_STATUS: AtomicU64 = AtomicU64::new(1);

/// The payload of `notes-changed` and `open-note`. Its shape, and those of the other events, are pinned by
/// `ui/tests/fixtures/events.json`, which the page's tests read too.
#[derive(Serialize)]
pub(crate) struct Changed<'a> {
    pub(crate) id: &'a str,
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
    /// R32: the note's audio is still in its folder, ready for another engine.
    audio_kept: bool,
    /// R30: the setup step of the engine the note waits for, while it does.
    waiting_for: Option<&'static str>,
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
    seq: u64,
    recording: Option<String>,
    elapsed_ms: u64,
    paused: bool,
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
    StatusView {
        seq: NEXT_STATUS.fetch_add(1, Ordering::Relaxed),
        recording: status.recording.clone(),
        elapsed_ms: status.elapsed_ms,
        paused: status.paused,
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

fn list_item(note: &NoteHeader, audio_kept: bool, waiting: Option<EngineKind>) -> NoteListItem {
    NoteListItem {
        id: note.id.clone(),
        title: note.title.clone(),
        start_ms: note.start_ms,
        end_ms: note.end_ms,
        start_local: note.start_local.clone(),
        status: note.status.as_str().into(),
        audio_kept,
        waiting_for: waiting.map(crate::setup::engine_step),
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

/// A language the window sent: `auto` or `ru`.
fn parse_language(text: &str) -> Result<Language, String> {
    Language::parse(text).ok_or_else(|| s::error_unexpected(text))
}

/// What the window and the tray say when a note action is refused.
pub(crate) fn action_error(error: ActionError) -> String {
    match error {
        ActionError::NoNote => s::notes_error_gone(),
        ActionError::NotRecording => s::record_error_not_recording(),
        ActionError::NoAudio => s::record_error_no_audio(),
        ActionError::Changed => s::notes_error_changed(),
        ActionError::ModelMissing(kind) => needs_text(kind),
        ActionError::SaveFailed(detail) => s::notes_error_save_failed(&detail),
    }
}

/// R30: what a language change or Re-transcribe says when the engine of the chosen language is not installed.
fn needs_text(kind: EngineKind) -> String {
    match kind {
        EngineKind::Parakeet => s::record_needs_model(),
        EngineKind::GigaAm => s::record_needs_gigaam(),
    }
}

/// A command whose blocking work could not finish: its thread was lost.
fn join_error(error: impl std::fmt::Display) -> String {
    s::error_unexpected(&error.to_string())
}

/// What Record says when a start fails, in the order the errors are checked (R25).
fn start_error(error: StartError) -> String {
    match error {
        StartError::AlreadyRecording => s::record_error_busy(),
        StartError::NoAudio => s::record_error_no_audio(),
        StartError::Io(reason) => s::record_error_other(&reason),
    }
}

#[tauri::command(async)]
pub fn settings_get(state: State<NotesState>) -> String {
    state
        .settings
        .lock()
        .unwrap()
        .meeting_language
        .as_str()
        .into()
}

/// R28: writes the meeting language; the next recording takes it (R29).
#[tauri::command(async)]
pub fn settings_set_meeting_language(
    state: State<NotesState>,
    language: String,
) -> Result<(), String> {
    let language = parse_language(&language)?;
    let mut settings = state.settings.lock().unwrap();
    set_meeting_language(&mut settings, &state.data_dir, language)
        .map_err(|e| s::settings_error_save(&e.to_string()))
}

/// R28: the settings with the new language are saved first and only then taken, so a failed save leaves the
/// language that the next launch reads.
fn set_meeting_language(
    settings: &mut Settings,
    dir: &DataDir,
    language: Language,
) -> std::io::Result<()> {
    let mut changed = settings.clone();
    changed.meeting_language = language;
    save_settings(dir, &changed)?;
    *settings = changed;
    Ok(())
}

/// R29: a note's language, while it is recording or failed.
#[tauri::command]
pub async fn notes_set_language(
    state: State<'_, NotesState>,
    id: String,
    language: String,
) -> Result<(), String> {
    let language = parse_language(&language)?;
    let notes = Arc::clone(&state.notes);
    tauri::async_runtime::spawn_blocking(move || {
        notes.set_language(&id, language).map_err(action_error)
    })
    .await
    .map_err(join_error)?
}

/// Note R11: saves a note's My notes, in any state of the note.
#[tauri::command]
pub async fn notes_set_my_notes(
    state: State<'_, NotesState>,
    id: String,
    text: String,
) -> Result<(), String> {
    let notes = Arc::clone(&state.notes);
    tauri::async_runtime::spawn_blocking(move || {
        notes.set_my_notes(&id, text).map_err(action_error)
    })
    .await
    .map_err(join_error)?
}

/// The list, from the notes' headers (note R15), with each note's audio and the engine it waits for.
#[tauri::command(async)]
pub fn notes_list(state: State<NotesState>) -> ListAnswer {
    let (notes, unreadable) = state.notes.list();
    ListAnswer {
        notes: notes
            .iter()
            .map(|note| {
                list_item(
                    note,
                    state.notes.audio_kept(&note.id),
                    state.notes.waiting(&note.id),
                )
            })
            .collect(),
        unreadable,
    }
}

/// The note file as it is stored, verbatim.
#[tauri::command(async)]
pub fn notes_get(state: State<NotesState>, id: String) -> Option<Value> {
    state
        .notes
        .get(&id)
        .map(|note| serde_json::from_slice(&write_note(&note)).expect("the canonical note parses"))
}

/// The default title of a note made now, and its local start time.
fn titled_now() -> (String, String) {
    let stamp = local_stamp();
    (
        s::notes_title_default(stamp.get(5..).unwrap_or(&stamp)),
        stamp,
    )
}

/// R25, note R14: Record, into the draft `into` names when it is one, else into a new note.
#[tauri::command]
pub async fn notes_start(
    state: State<'_, NotesState>,
    into: Option<String>,
) -> Result<String, String> {
    let notes = Arc::clone(&state.notes);
    let language = state.settings.lock().unwrap().meeting_language;
    tauri::async_runtime::spawn_blocking(move || record(&notes, language, into.as_deref()))
        .await
        .map_err(join_error)?
}

/// The one Record of the window and the tray (R25, R37): a recording in `language`, into the draft `into` names when
/// it is one, else into a new note (note R14). It blocks while the devices open.
pub(crate) fn record(
    notes: &Notes,
    language: Language,
    into: Option<&str>,
) -> Result<String, String> {
    let (title, stamp) = titled_now();
    notes
        .start(title, stamp, language, into)
        .map_err(start_error)
}

/// Detection R5: a recording in a new note named after the meeting app and the local start time, as the tray's
/// Record makes one otherwise. It blocks while the devices open.
pub(crate) fn record_meeting(
    notes: &Notes,
    language: Language,
    app: &str,
) -> Result<String, String> {
    let stamp = local_stamp();
    let title = s::notes_title_app(app, stamp.get(5..).unwrap_or(&stamp));
    notes
        .start(title, stamp, language, None)
        .map_err(start_error)
}

/// Note R14, setup R13: the draft the first window of a first run opens on; `None`, logged, when it can't be made.
pub fn first_run_draft(app: &AppHandle) -> Option<String> {
    let state = app.state::<NotesState>();
    let language = state.settings.lock().unwrap().meeting_language;
    let (title, stamp) = titled_now();
    state
        .notes
        .draft(title, stamp, language)
        // The draft's own failure is logged where it happened, with its code.
        .inspect_err(|_| log("the first run opens on Setup: no draft", &[]))
        .ok()
}

#[tauri::command]
pub async fn notes_stop(state: State<'_, NotesState>) -> Result<(), String> {
    let notes = Arc::clone(&state.notes);
    tauri::async_runtime::spawn_blocking(move || notes.stop().map_err(action_error))
        .await
        .map_err(join_error)?
}

/// R36: pauses the recording; the one Pause of `delia_notes::Notes`, which the other controls call too.
#[tauri::command]
pub async fn notes_pause(state: State<'_, NotesState>) -> Result<(), String> {
    let notes = Arc::clone(&state.notes);
    tauri::async_runtime::spawn_blocking(move || notes.pause().map_err(action_error))
        .await
        .map_err(join_error)?
}

/// R36: resumes the paused recording on the same note and timeline.
#[tauri::command]
pub async fn notes_resume(state: State<'_, NotesState>) -> Result<(), String> {
    let notes = Arc::clone(&state.notes);
    tauri::async_runtime::spawn_blocking(move || notes.resume().map_err(action_error))
        .await
        .map_err(join_error)?
}

#[tauri::command]
pub async fn notes_retry(state: State<'_, NotesState>, id: String) -> Result<(), String> {
    let notes = Arc::clone(&state.notes);
    tauri::async_runtime::spawn_blocking(move || notes.retry(&id).map_err(action_error))
        .await
        .map_err(join_error)?
}

/// R32: transcribes a ready note again with the engine of the chosen language.
#[tauri::command]
pub async fn notes_retranscribe(
    state: State<'_, NotesState>,
    id: String,
    language: String,
) -> Result<(), String> {
    let language = parse_language(&language)?;
    let notes = Arc::clone(&state.notes);
    tauri::async_runtime::spawn_blocking(move || {
        notes.retranscribe(&id, language).map_err(action_error)
    })
    .await
    .map_err(join_error)?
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
            return Err(s::notes_error_gone());
        };
        let labels = MarkdownLabels {
            transcript: &s::export_transcript(),
            minutes: &s::export_minutes(),
            my_notes: &s::export_my_notes(),
        };
        let text = delia_core::markdown::markdown(&note, &labels);
        let name = export_file_name(&note.title);
        let chosen = export::choose_path(owner, &name, &s::notes_action_export())
            .map_err(|e| s::notes_error_export(&e))?;
        export::write_selected(chosen, &text).map_err(|e| s::notes_error_export(&e))
    })
    .await
    .map_err(join_error)?
}

/// The recorder's lock is held while a source reopens, up to `deviceAnswerMs` per source, so the status is read on a
/// blocking thread and not on an async worker.
#[tauri::command]
pub async fn notes_status(
    app: AppHandle,
    state: State<'_, NotesState>,
) -> Result<StatusView, String> {
    let notes = Arc::clone(&state.notes);
    let status = tauri::async_runtime::spawn_blocking(move || notes.status())
        .await
        .map_err(join_error)?;
    Ok(status_view(&app, &status))
}

#[cfg(test)]
mod tests {
    use super::{
        Changed, SourceView, StatusView, export_file_name, list_item, progress_view,
        set_meeting_language,
    };
    use delia_core::note::Language;
    use delia_notes::{Progress, ProgressStage};
    use delia_speech::EngineKind;
    use delia_store::DataDir;
    use delia_store::note_file::parse_note;
    use delia_store::settings::{Settings, load_settings};

    // The three events the window listens to keep the shapes its code reads (ui/src/lib/note-file.ts).
    #[test]
    fn events_keep_the_shapes_the_window_reads() {
        let fixture: serde_json::Value =
            serde_json::from_str(include_str!("../../ui/tests/fixtures/events.json")).unwrap();
        let id = "1762070400000";
        assert_eq!(
            serde_json::to_value(Changed { id }).unwrap(),
            fixture["notes-changed"]
        );
        assert_eq!(
            serde_json::to_value(Changed { id }).unwrap(),
            fixture["open-note"]
        );
        let progress = progress_view(&Progress {
            id: id.into(),
            stage: ProgressStage::Microphone,
            done_ms: 28000,
            total_ms: 60000,
        });
        assert_eq!(
            serde_json::to_value(progress).unwrap(),
            fixture["notes-progress"]
        );
        let status = StatusView {
            seq: 7,
            recording: Some(id.into()),
            elapsed_ms: 61000,
            paused: true,
            sources: vec![SourceView {
                kind: "microphone".into(),
                connected: true,
                device: "Microphone Array".into(),
                level: 120,
                warnings: vec!["interrupted".into()],
            }],
            progress: None,
        };
        assert_eq!(
            serde_json::to_value(status).unwrap(),
            fixture["recorder-status"]
        );
    }

    // spec: recording R30
    #[test]
    fn a_waiting_note_names_the_setup_step_of_its_engine() {
        let note = parse_note(include_bytes!(
            "../../../../shared/fixtures/note/valid/recording.json"
        ))
        .unwrap()
        .header();
        let item = |waiting| serde_json::to_value(list_item(&note, true, waiting)).unwrap();
        assert_eq!(item(Some(EngineKind::GigaAm))["waitingFor"], "model-gigaam");
        assert_eq!(
            item(Some(EngineKind::Parakeet))["waitingFor"],
            "model-parakeet"
        );
        assert!(item(None)["waitingFor"].is_null());
    }

    // spec: recording R28
    #[test]
    fn a_language_that_could_not_be_saved_is_not_taken() {
        let root =
            std::env::temp_dir().join(format!("delia-shell-settings-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&root);
        let dir = DataDir::at(root.clone()).unwrap();
        let mut settings = Settings::default();

        set_meeting_language(&mut settings, &dir, Language::Russian).unwrap();
        assert_eq!(settings.meeting_language, Language::Russian);
        assert_eq!(load_settings(&dir), settings);

        // A folder in the file's place: the save fails.
        std::fs::remove_file(root.join("settings.json")).unwrap();
        std::fs::create_dir(root.join("settings.json")).unwrap();
        assert!(set_meeting_language(&mut settings, &dir, Language::Auto).is_err());
        assert_eq!(
            settings.meeting_language,
            Language::Russian,
            "memory keeps the saved choice"
        );
        std::fs::remove_dir_all(&root).unwrap();
    }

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
