// Spec: docs/specs/recording.md
// Spec: docs/specs/note.md
// Ported from Coucou windows/src-tauri/src/notes/mod.rs (77cca6f). MIT License, Copyright (c) 2026 Louis Raillé.
//! The note commands (recording R22 to R26, note R9): thin, off the UI thread where they touch the recorder, and
//! forwarding what the recorder and the runner report as events.

use crate::export;
use crate::strings::s;
use delia_core::calendar::Event;
use delia_core::log::log;
use delia_core::losses::Loss;
use delia_core::markdown::MarkdownLabels;
use delia_core::note::{Line, NoteHeader};
use delia_notes::{
    ActionError, Copies, HandOver, Labels, Notes, NotesEvent, Opening, Progress, RecorderStatus,
    SpeechEngines, StartError, SystemRequired, TrashError,
};
use delia_store::DataDir;
use delia_store::note_file::write_note;
use delia_store::notes::NoteStore;
use delia_store::settings::{Settings, load_settings};
use delia_store::stop_file::StopReason;
use delia_store::summary_file::Loaded;
use serde::Serialize;
use serde_json::Value;
use std::path::PathBuf;
use std::sync::{Arc, LazyLock, Mutex};
use tauri::{AppHandle, Emitter, Manager, State};

/// The note commands hold the Notes of one app, and its settings.
pub struct NotesState {
    pub(crate) notes: Arc<Notes>,
    /// Shared with the notes' question at Stop whether a call's copy is owed (recording R47).
    pub(crate) settings: Arc<Mutex<Settings>>,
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
        NotesEvent::Line(id, line) => {
            let _ = handle.emit("notes-line", &line_view(&id, &line));
            crate::island::note_changed(&handle, &id);
        }
        NotesEvent::Progress(progress) => {
            let _ = handle.emit("notes-progress", &progress_view(&progress));
            crate::island::note_processing(&progress.id);
        }
        NotesEvent::Recorder(status) => {
            // Recording R36, R40: a report read before one already told, as a watch tick's after a Resume's, is
            // dropped; the rest reach every consumer in their order.
            let mut told = TOLD.lock().unwrap();
            if !newer(&mut told, status.seq) {
                return;
            }
            let _ = handle.emit("recorder-status", &status_view(&handle, &status));
            crate::island::recorder(&handle, &status);
            crate::detection::recorder(&status);
            crate::tray::recorder(&handle, status);
            // Recording R45: a recording that started or ended may start or end a call.
            crate::call::changed(&handle);
        }
        NotesEvent::Ready(id) => {
            crate::toast::ready(&handle, &id);
            // Summary R24: sorted first, as a collection may name the template its summary takes.
            crate::collections::became_ready(&handle, &id);
            crate::summary_auto::became_ready(&handle, &id);
        }
        NotesEvent::NeedsEngine => handle.state::<crate::setup::Setup>().prefer(),
        NotesEvent::Quiet(id, token) => stop_quiet(&handle, id, token),
    });
    let settings = load_settings(&data_dir);
    // Setup R24: the language the speaker names below are in, and the theme of every window.
    crate::appearance::start(app, &settings);
    // Recording R41: the microphone chosen, before anything opens one.
    crate::microphone::start(&settings);
    let held = settings.audio_copies_owed.clone();
    let budget = crate::retention::budget(&settings);
    let keep_days = (!settings.unreadable)
        .then_some(settings.keep_audio_days)
        .flatten();
    let settings = Arc::new(Mutex::new(settings));
    let notes = Arc::new(Notes::open_with_settings(
        store,
        Arc::new(SpeechEngines { models_dir }),
        Arc::new(SystemRequired::new(&s::record_awake())),
        labels(),
        Opening {
            retention_bytes: budget,
            // Vocabulary R3: in place before the launch's first run.
            vocabulary: crate::vocabulary::saved(&data_dir),
            // Recording R47: the copies owed hold their audio from the launch's sweep, and a recording cut short owes
            // its own before it is saved complete.
            copies: Copies {
                held,
                owe: crate::audio_copy::owing(Arc::clone(&settings), data_dir.clone()),
            },
        },
        emit,
    ));
    // Recording R43: audio older than the days kept goes at launch too, unless the settings could not be read.
    if let Some(days) = keep_days {
        notes.set_retention(budget, Some(days));
    }
    NotesState {
        notes,
        settings,
        data_dir,
    }
}

/// The names Delia gives speakers, in the language it shows now, and an unnamed note, in each language (setup R24).
pub(crate) fn labels() -> Labels {
    Labels {
        me: s::notes_speaker_me(),
        person: s::notes_speaker_person("{0}"),
        others: s::notes_speaker_others(),
        call: s::each(|| s::notes_title_default("{0}")).into(),
        names: s::each(|| {
            [
                s::notes_speaker_me(),
                s::notes_speaker_person("{0}"),
                s::notes_speaker_others(),
            ]
        })
        .into(),
    }
}

/// The newest recorder report told so far, by its place in the notes' order (`RecorderStatus::seq`); held while one is
/// told, so the reports reach the window, the pill, the tray and detection in that order.
static TOLD: Mutex<u64> = Mutex::new(0);

/// Whether a report at `seq` is newer than every one told, which it then is.
fn newer(told: &mut u64, seq: u64) -> bool {
    if seq <= *told {
        return false;
    }
    *told = seq;
    true
}

/// The payload of `notes-changed` and `open-note`. Its shape, and those of the other events, are pinned by
/// `ui/tests/fixtures/events.json`, which the page's tests read too.
#[derive(Serialize)]
pub(crate) struct Changed<'a> {
    pub(crate) id: &'a str,
}

/// The payload of `notes-line`: a live line that joined the note being recorded (recording R34).
fn line_view(id: &str, line: &Line) -> serde_json::Value {
    serde_json::json!({
        "id": id,
        "line": {
            "id": line.id,
            "speaker": line.speaker,
            "startMs": line.start_ms,
            "endMs": line.end_ms,
            "text": line.text,
        },
    })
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
    /// R30: the setup step of the engine, while the note waits for it.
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
    /// R41: the chosen microphone the device stands in for, by name; absent otherwise.
    #[serde(skip_serializing_if = "Option::is_none")]
    stand_in: Option<String>,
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
    /// Recording R36: a Resume opens the devices again, or a Stop was taken and the recording is being saved; each
    /// left out while false.
    #[serde(skip_serializing_if = "std::ops::Not::not")]
    resuming: bool,
    #[serde(skip_serializing_if = "std::ops::Not::not")]
    saving: bool,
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
            delia_notes::ProgressStage::Paused => "paused".into(),
        },
        done_ms: progress.done_ms,
        total_ms: progress.total_ms,
    }
}

fn status_view(app: &AppHandle, status: &RecorderStatus) -> StatusView {
    let state = app.state::<NotesState>();
    StatusView {
        seq: status.seq,
        recording: status.recording.clone(),
        elapsed_ms: status.elapsed_ms,
        paused: status.paused,
        resuming: status.resuming,
        saving: status.saving,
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
                stand_in: source.stand_in.clone(),
            })
            .collect(),
        // Also during a recording: a run paused for its call (recording R45) reported before the window opened.
        progress: state.notes.progress().map(|p| progress_view(&p)),
    }
}

fn list_item(note: &NoteHeader, waiting: bool) -> NoteListItem {
    NoteListItem {
        id: note.id.clone(),
        title: note.title.clone(),
        start_ms: note.start_ms,
        end_ms: note.end_ms,
        start_local: note.start_local.clone(),
        status: note.status.as_str().into(),
        waiting_for: waiting.then(crate::setup::engine_step),
    }
}

/// Import R2: `YYYY-MM-DD HH:MM` of `ms` since 1970 in the computer's local time, by the time zone's rules of that
/// year, daylight saving time included; the UTC time when Windows cannot convert it.
#[cfg(windows)]
pub fn local_stamp_at(ms: i64) -> String {
    use windows_sys::Win32::Foundation::{FILETIME, SYSTEMTIME};
    use windows_sys::Win32::System::Time::{
        DYNAMIC_TIME_ZONE_INFORMATION, FileTimeToSystemTime, GetDynamicTimeZoneInformation,
        SystemTimeToTzSpecificLocalTimeEx,
    };
    // FILETIME counts 100 ns from 1601; 1970 is 11 644 473 600 s later.
    let ticks = (ms.max(0) as u64 + 11_644_473_600_000) * 10_000;
    let file = FILETIME {
        dwLowDateTime: ticks as u32,
        dwHighDateTime: (ticks >> 32) as u32,
    };
    let blank = SYSTEMTIME {
        wYear: 0,
        wMonth: 0,
        wDayOfWeek: 0,
        wDay: 0,
        wHour: 0,
        wMinute: 0,
        wSecond: 0,
        wMilliseconds: 0,
    };
    let (mut utc, mut local) = (blank, blank);
    // SAFETY: `file` is a valid FILETIME; `zone`, `utc` and `local` are out parameters the calls fill, and the
    // dynamic zone makes the conversion take the rules of the year it converts.
    let converted = unsafe {
        let mut zone: DYNAMIC_TIME_ZONE_INFORMATION = std::mem::zeroed();
        GetDynamicTimeZoneInformation(&mut zone) != u32::MAX
            && FileTimeToSystemTime(&file, &mut utc) != 0
            && SystemTimeToTzSpecificLocalTimeEx(&zone, &utc, &mut local) != 0
    };
    let t = if converted { local } else { utc };
    format!(
        "{:04}-{:02}-{:02} {:02}:{:02}",
        t.wYear, t.wMonth, t.wDay, t.wHour, t.wMinute
    )
}

/// `YYYY-MM-DD HH:MM` in the computer's local time, from `GetLocalTime`.
#[cfg(windows)]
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

/// What the window and the tray say when a note action is refused.
pub(crate) fn action_error(error: ActionError) -> String {
    match error {
        ActionError::NoNote => s::notes_error_gone(),
        ActionError::NotRecording => s::record_error_not_recording(),
        ActionError::NoAudio => s::record_error_no_audio(),
        ActionError::Changed => s::notes_error_changed(),
        ActionError::ModelMissing => s::record_needs_model(),
        ActionError::SaveFailed(detail) => s::notes_error_save_failed(&detail),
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

/// Note R18: saves a note's title, in any state of the note.
#[tauri::command]
pub async fn notes_rename(
    state: State<'_, NotesState>,
    id: String,
    title: String,
) -> Result<(), String> {
    let notes = Arc::clone(&state.notes);
    tauri::async_runtime::spawn_blocking(move || notes.rename(&id, title).map_err(action_error))
        .await
        .map_err(join_error)?
}

/// Note R19: names a speaker of a ready note, in that note only; an empty name is the one Delia gives by itself.
#[tauri::command]
pub async fn notes_rename_speaker(
    state: State<'_, NotesState>,
    id: String,
    speaker: String,
    name: String,
) -> Result<(), String> {
    let notes = Arc::clone(&state.notes);
    tauri::async_runtime::spawn_blocking(move || {
        notes
            .rename_speaker(&id, &speaker, name)
            .map_err(action_error)
    })
    .await
    .map_err(join_error)?
}

/// Note R19: two speakers of a ready note are one person.
#[tauri::command]
pub async fn notes_merge_speakers(
    state: State<'_, NotesState>,
    id: String,
    from: String,
    into: String,
) -> Result<(), String> {
    let notes = Arc::clone(&state.notes);
    tauri::async_runtime::spawn_blocking(move || {
        notes
            .merge_speakers(&id, &from, &into)
            .map_err(action_error)
    })
    .await
    .map_err(join_error)?
}

/// Note R19: Undo of the note's last merge, of speaker `from`.
#[tauri::command]
pub async fn notes_unmerge_speakers(
    state: State<'_, NotesState>,
    id: String,
    from: String,
) -> Result<(), String> {
    let notes = Arc::clone(&state.notes);
    tauri::async_runtime::spawn_blocking(move || {
        notes.unmerge_speakers(&id, &from).map_err(action_error)
    })
    .await
    .map_err(join_error)?
}

/// Note R20: the words of a ready note's line, the one with that id and start; blank words keep the old ones.
#[tauri::command]
pub async fn notes_edit_line(
    state: State<'_, NotesState>,
    id: String,
    line: String,
    start_ms: u64,
    text: String,
) -> Result<(), String> {
    let notes = Arc::clone(&state.notes);
    tauri::async_runtime::spawn_blocking(move || {
        notes
            .edit_line(&id, &line, start_ms, text)
            .map_err(action_error)
    })
    .await
    .map_err(join_error)?
}

/// The list, from the notes' headers (note R15), with whether each note waits for the engine.
#[tauri::command(async)]
pub fn notes_list(state: State<NotesState>) -> ListAnswer {
    let (notes, unreadable) = state.notes.list();
    ListAnswer {
        notes: notes
            .iter()
            .map(|note| list_item(note, state.notes.waiting(&note.id)))
            .collect(),
        unreadable,
    }
}

/// R32: whether the note's audio is still in its folder, every source of it, read now: asked for the note shown, so
/// the list never checks every note's files.
#[tauri::command(async)]
pub fn notes_audio_kept(state: State<NotesState>, id: String) -> bool {
    state.notes.audio_kept(&id)
}

/// Recording R31: whether any of the note's audio files is still in its folder, as one Delete audio left of two.
#[tauri::command(async)]
pub fn notes_audio_left(state: State<NotesState>, id: String) -> bool {
    state.notes.audio_left(&id)
}

/// Note R25: the line that says why a recording stopped by itself, "Stopped by itself: the call ended at 11:42", its
/// note's end in local `HH:MM`, as the pill and the notification show it.
pub(crate) fn stop_line(reason: StopReason, end_ms: i64) -> String {
    let stamp = local_stamp_at(end_ms);
    let at = stamp.get(11..).unwrap_or(&stamp);
    match reason {
        StopReason::CallEnded => s::notes_stopped_call_ended(at),
        StopReason::Quiet => {
            s::notes_stopped_quiet(&delia_audio::config().live.quiet_stop_minutes.to_string())
        }
    }
}

/// Recording R34: a recording quiet for `quietStopMinutes` stops whole, off this thread, only while detection runs and
/// its last read found no listed meeting app holding the microphone; one that stopped says so as a call's end does (note R25).
fn stop_quiet(app: &AppHandle, id: String, token: delia_notes::QuietToken) {
    if !crate::detection::none_holding() {
        return;
    }
    let handle = app.clone();
    tauri::async_runtime::spawn_blocking(move || {
        // Looked at again as it stops, as a meeting app may have taken the microphone meanwhile.
        if !crate::detection::none_holding() {
            return;
        }
        let notes = &handle.state::<NotesState>().notes;
        if let Ok(true) = notes.stop_after_quiet(&id, token)
            && let Some(end) = notes.get(&id).and_then(|n| n.end_ms)
        {
            crate::island::stopped(&handle, id, stop_line(StopReason::Quiet, end));
        }
    });
}

/// Note R29: a place where the note's recording lost sound, as the page shows it.
#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
pub struct LossView {
    source: &'static str,
    start_ms: u64,
    length_ms: u64,
}

/// Note R29: where the recording of the note shown lost sound, from its losses file, asked with the note; null when it
/// has none, or the file is one this version cannot read.
#[tauri::command(async)]
pub fn notes_losses(state: State<NotesState>, id: String) -> Option<Vec<LossView>> {
    let file = state.notes.store().read_losses(&id).ok().flatten()?;
    let view = |loss: &Loss| LossView {
        source: loss.source.as_str(),
        start_ms: loss.start_ms,
        length_ms: loss.length_ms,
    };
    Some(file.losses.iter().map(view).collect())
}

/// Note R25: why the note shown stopped by itself, from its stop file, asked with the note; none when it did not, or
/// the file is one this version cannot read.
#[tauri::command(async)]
pub fn notes_stopped(state: State<NotesState>, id: String) -> Option<StopReason> {
    state
        .notes
        .store()
        .read_stop(&id)
        .ok()
        .flatten()
        .map(|file| file.reason)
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

/// R25, note R14: Record, into the draft `into` names when it is one, else into a new note; with the calendar event
/// `event` names, a Record of that event (calendar R10), and with `start` too, of that occurrence only (calendar R16).
#[tauri::command]
pub async fn notes_start(
    app: AppHandle,
    into: Option<String>,
    event: Option<String>,
    start: Option<i64>,
) -> Result<String, String> {
    tauri::async_runtime::spawn_blocking(move || {
        record(&app, into.as_deref(), event.as_deref(), start)
    })
    .await
    .map_err(join_error)?
}

/// The one Record of the window, the tray and the shortcut (R25, R37): a recording into the draft `into` names when
/// it is one, else into a new note (note R14). It takes the calendar event `event` names, at `start` when given, else
/// the one under way or about to start, for the call of the meeting app on the microphone when there is one (calendar
/// R2, R10, R16). It blocks while the devices open.
pub(crate) fn record(
    app: &AppHandle,
    into: Option<&str>,
    event: Option<&str>,
    start: Option<i64>,
) -> Result<String, String> {
    let taken = crate::calendar::event_for(app, event, start, None);
    let stamp = local_stamp();
    let title = match &taken {
        Some(event) => event.title.clone(),
        None => s::notes_title_default(stamp.get(5..).unwrap_or(&stamp)),
    };
    started(app, title, stamp, into, taken)
}

/// Detection R5: a recording in a new note named after the meeting app and the local start time, or after the
/// calendar event under way or about to start, the app's own call's first (calendar R2, R10), as the tray's Record
/// makes one otherwise. It blocks while the devices open.
pub(crate) fn record_meeting(app: &AppHandle, meeting: &str) -> Result<String, String> {
    let (title, stamp, taken) = meeting_title(app, meeting);
    started(app, title, stamp, None, taken)
}

/// Detection R5's continuation: a new note for `meeting`'s call, titled as the prompt's Record titles it, takes the
/// recording of `from` over; `None` when that recording is no longer the slot's unpaused one, and the words of a new
/// note that could not start, the recording going on as it was.
pub(crate) fn continue_meeting(
    app: &AppHandle,
    from: &str,
    inferred: bool,
    meeting: &str,
) -> Result<Option<String>, String> {
    let (title, stamp, taken) = meeting_title(app, meeting);
    let notes = Arc::clone(&app.state::<NotesState>().notes);
    let over = crate::call::starting(app, || notes.hand_over(from, inferred, title, stamp))
        .map_err(start_error)?;
    let HandOver::Started(id) = over else {
        return Ok(None);
    };
    if let Some(event) = taken {
        crate::people::take_event(&notes, &id, &event);
        let _ = app.emit("meeting-changed", &Changed { id: &id });
    }
    Ok(Some(id))
}

/// A recording's title for `meeting`'s call: its calendar event's, else the app's name and the local start; with the
/// stamp and the event it took (detection R5, calendar R10).
fn meeting_title(app: &AppHandle, meeting: &str) -> (String, String, Option<Event>) {
    let taken = crate::calendar::event_for(app, None, None, Some(meeting));
    let stamp = local_stamp();
    let title = match &taken {
        Some(event) => event.title.clone(),
        None => s::notes_title_app(meeting, stamp.get(5..).unwrap_or(&stamp)),
    };
    (title, stamp, taken)
}

/// Starts the recording; its note's meeting file then takes the event it took, if any (calendar R10, people R4).
fn started(
    app: &AppHandle,
    title: String,
    stamp: String,
    into: Option<&str>,
    taken: Option<Event>,
) -> Result<String, String> {
    let notes = Arc::clone(&app.state::<NotesState>().notes);
    // Recording R45: a call from here, also when the start fails, which reports no recorder.
    let id = crate::call::starting(app, || notes.start(title, stamp, into)).map_err(start_error)?;
    if let Some(event) = taken {
        crate::people::take_event(&notes, &id, &event);
        // A note page open on the draft shows the people the event brought before it takes another change.
        let _ = app.emit("meeting-changed", &Changed { id: &id });
    }
    Ok(id)
}

/// Note R14: New note: a new draft titled by the local time now, saved at once; its id.
#[tauri::command(async)]
pub fn notes_new(state: State<NotesState>) -> Result<String, String> {
    let (title, stamp) = titled_now();
    state.notes.new_draft(title, stamp)
}

/// Note R14, setup R13: the draft the first window of a first run opens on; `None`, logged, when it can't be made.
pub fn first_run_draft(app: &AppHandle) -> Option<String> {
    let state = app.state::<NotesState>();
    let (title, stamp) = titled_now();
    state
        .notes
        .draft(title, stamp)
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

/// R32: transcribes a ready note again from its kept audio.
#[tauri::command]
pub async fn notes_retranscribe(state: State<'_, NotesState>, id: String) -> Result<(), String> {
    let notes = Arc::clone(&state.notes);
    tauri::async_runtime::spawn_blocking(move || notes.retranscribe(&id).map_err(action_error))
        .await
        .map_err(join_error)?
}

/// Insights R1: `shared/config/insights.json`.
static INSIGHTS: LazyLock<delia_core::insights::Limits> = LazyLock::new(|| {
    #[derive(serde::Deserialize)]
    #[serde(rename_all = "camelCase")]
    struct Config {
        monologue_gap_ms: u64,
        min_pace_seconds: u64,
        fast_wpm: u64,
    }
    let c: Config = serde_json::from_str(include_str!("../../../../shared/config/insights.json"))
        .expect("shared/config/insights.json is valid; a test parses it");
    delia_core::insights::Limits {
        monologue_gap_ms: c.monologue_gap_ms,
        min_pace_seconds: c.min_pace_seconds,
        fast_wpm: c.fast_wpm,
    }
});

/// Insights R1: one speaker's insights as the page reads them.
#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
pub struct InsightView {
    speaker: String,
    talk_ms: u64,
    share: u64,
    words: u64,
    wpm: Option<u64>,
    fast: bool,
    longest_ms: u64,
    questions: u64,
    segments: Vec<[u64; 2]>,
}

/// Insights R1: the speaker insights of a note's transcript, most talk first.
#[tauri::command(async)]
pub fn notes_insights(state: State<NotesState>, id: String) -> Result<Vec<InsightView>, String> {
    let note = state.notes.get(&id).ok_or_else(s::notes_error_gone)?;
    Ok(delia_core::insights::insights(&note.lines, *INSIGHTS)
        .into_iter()
        .map(|it| InsightView {
            speaker: it.speaker,
            talk_ms: it.talk_ms,
            share: it.share,
            words: it.words,
            wpm: it.wpm,
            fast: it.fast,
            longest_ms: it.longest_ms,
            questions: it.questions,
            segments: it.segments,
        })
        .collect())
}

/// Recording R31: Delete audio: the ready note's audio files to the Recycle Bin, where File Explorer can put them back;
/// the note stays, with its transcript, summary and highlights. Refused while the note records, waits or is written.
#[tauri::command(async)]
pub async fn notes_audio_recycle(
    app: AppHandle,
    state: State<'_, NotesState>,
    id: String,
    window: u64,
) -> Result<(), String> {
    if !crate::trash_allowed(&app, window) {
        return Err(s::playback_delete_audio_failed());
    }
    let notes = Arc::clone(&state.notes);
    // Windows' question before it would delete instead belongs to Delia's window.
    let owner = crate::dialog_owner(&app);
    tauri::async_runtime::spawn_blocking(move || {
        notes
            .recycle_audio(&id, |file| crate::recycle::recycle(file, owner))
            .map_err(|e| match e {
                TrashError::NoNote => s::notes_error_gone(),
                TrashError::Recording => s::note_trash_recording(),
                TrashError::Writing => s::note_trash_writing(),
                TrashError::Failed(detail) => {
                    log(
                        "could not move a note's audio to the Recycle Bin",
                        &[("error", &detail)],
                    );
                    s::playback_delete_audio_failed()
                }
            })
    })
    .await
    .map_err(join_error)?
}

/// Note R17: moves the note's folder to the Recycle Bin when a delete's notice ends; refused while it records, is being
/// transcribed or has a summary run going that the user started, while an automatic one is stopped (summary R24), and
/// once the close of the page's window (`window`, its number) began, so a close or a Quit during the notice moves
/// nothing. A move that fails deletes nothing.
#[tauri::command]
pub async fn notes_trash(
    app: AppHandle,
    state: State<'_, NotesState>,
    id: String,
    window: u64,
) -> Result<(), String> {
    if !crate::trash_allowed(&app, window) {
        return Err(s::note_recycle_failed());
    }
    let notes = Arc::clone(&state.notes);
    // Windows' question before it would delete instead belongs to Delia's window.
    let owner = crate::dialog_owner(&app);
    let moved = tauri::async_runtime::spawn_blocking(move || {
        let Some(moved) = crate::summary_run::unless_running(&id, || {
            notes.trash(&id, |folder| crate::recycle::recycle(folder, owner))
        }) else {
            return Err(s::note_recycle_summary());
        };
        moved.map_err(|e| match e {
            TrashError::NoNote => s::notes_error_gone(),
            TrashError::Recording => s::note_trash_recording(),
            TrashError::Writing => s::note_trash_writing(),
            TrashError::Failed(detail) => {
                log(
                    "could not move a note to the Recycle Bin",
                    &[("error", &detail)],
                );
                s::note_recycle_failed()
            }
        })
    })
    .await
    .map_err(join_error)?;
    if moved.is_ok() {
        crate::tray::note_gone(&app);
    }
    moved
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
    let owner = crate::dialog_owner(&app);
    // Fillers R2: the export leaves out the filler words while the switch is on.
    let hide_fillers = state.settings.lock().unwrap().hide_fillers;
    tauri::async_runtime::spawn_blocking(move || {
        let Some(mut note) = notes.get(&id) else {
            return Err(s::notes_error_gone());
        };
        if hide_fillers {
            crate::fillers::tidy(&mut note);
        }
        let labels = MarkdownLabels {
            transcript: &s::export_transcript(),
            minutes: &s::export_minutes(),
            my_notes: &s::export_my_notes(),
            summary: &s::export_summary(),
        };
        let summary =
            saved_summary(notes.store(), &id).map_err(|e| s::notes_error_export(&e.to_string()))?;
        // Marks R3: the lines the user highlighted, after the summary.
        let marks = crate::marks::exported(notes.store(), &id)
            .map_err(|e| s::notes_error_export(&e.to_string()))?;
        let marks: Vec<(&str, u64, Option<&str>)> = marks
            .iter()
            .map(|m| (m.line.as_str(), m.start_ms, m.comment.as_deref()))
            .collect();
        let text = delia_core::markdown::markdown_marked(
            &note,
            summary.as_deref(),
            &marks,
            &s::export_highlights(),
            &labels,
        );
        let name = export_file_name(&note.title);
        let chosen = export::choose_path(
            owner,
            &name,
            &s::notes_action_export(),
            export::Kind::Markdown,
        )
        .map_err(|e| s::notes_error_export(&e))?;
        export::write_selected(chosen, &text).map_err(|e| s::notes_error_export(&e))
    })
    .await
    .map_err(join_error)?
}

/// Summary R17: the note's saved summary for its export; none when it has none or a newer version wrote its file.
fn saved_summary(store: &NoteStore, id: &str) -> std::io::Result<Option<String>> {
    Ok(match store.load_summary(id)? {
        Loaded::File(file) => file.summary.map(|summary| summary.text),
        Loaded::None | Loaded::Newer => None,
    })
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

#[cfg(target_os = "linux")]
pub fn local_stamp_at(ms: i64) -> String {
    let seconds = ms.div_euclid(1000) as libc::time_t;
    // SAFETY: localtime_r writes a plain tm into a valid out pointer; no global locale is changed.
    let mut time: libc::tm = unsafe { std::mem::zeroed() };
    if unsafe { libc::localtime_r(&seconds, &mut time) }.is_null() {
        unsafe { libc::gmtime_r(&seconds, &mut time) };
    }
    format!(
        "{:04}-{:02}-{:02} {:02}:{:02}",
        time.tm_year + 1900,
        time.tm_mon + 1,
        time.tm_mday,
        time.tm_hour,
        time.tm_min
    )
}

#[cfg(target_os = "linux")]
pub fn local_stamp() -> String {
    local_stamp_at(delia_store::now_ms())
}

#[cfg(test)]
mod tests {
    use super::{
        Changed, SourceView, StatusView, export_file_name, list_item, progress_view, saved_summary,
    };
    use delia_core::note::Line;
    use delia_notes::{Progress, ProgressStage};
    use delia_store::note_file::parse_note;
    use delia_store::notes::NoteStore;
    use delia_store::summary_file::{Answer, Summary, SummaryFile};

    // spec: insights R1
    #[test]
    fn the_insights_limits_are_read() {
        assert!(super::INSIGHTS.fast_wpm > 0 && super::INSIGHTS.monologue_gap_ms > 0);
    }

    // spec: summary R17
    #[test]
    fn the_export_takes_the_saved_summary_only() {
        let root =
            std::env::temp_dir().join(format!("delia-export-summary-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&root);
        let store = NoteStore::at(root.clone()).unwrap();
        let id = store.create(1_763_380_000_000).unwrap();
        assert_eq!(saved_summary(&store, &id).unwrap(), None, "no summary file");

        let answer = Answer {
            text: "- [ ] Me: send it".into(),
            preset: "custom".into(),
            model: "local".into(),
            created_ms: 1,
        };
        let mut file = SummaryFile::default();
        file.follow_ups.insert("actions".into(), answer);
        store.save_summary(&id, &file).unwrap();
        assert_eq!(
            saved_summary(&store, &id).unwrap(),
            None,
            "follow-ups are not exported"
        );

        file.summary = Some(Summary {
            text: "## Summary\nShip on Friday.".into(),
            template: "general".into(),
            preset: "custom".into(),
            model: "local".into(),
            created_ms: 2,
        });
        store.save_summary(&id, &file).unwrap();
        assert_eq!(
            saved_summary(&store, &id).unwrap().as_deref(),
            Some("## Summary\nShip on Friday.")
        );

        let newer = include_bytes!("../../../../shared/fixtures/summary/file/newer.json");
        std::fs::write(root.join(&id).join("summary.json"), newer).unwrap();
        assert_eq!(
            saved_summary(&store, &id).unwrap(),
            None,
            "a file a newer version wrote"
        );
        let _ = std::fs::remove_dir_all(&root);
    }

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
        let line = Line {
            id: "live-2".into(),
            speaker: "others".into(),
            start_ms: 61_000,
            end_ms: 62_500,
            text: "Ship on Friday.".into(),
        };
        assert_eq!(super::line_view(id, &line), fixture["notes-line"]);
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
        // Recording R45, note R24: a run waiting for a call to end.
        let paused = progress_view(&Progress {
            id: id.into(),
            stage: ProgressStage::Paused,
            done_ms: 28000,
            total_ms: 60000,
        });
        assert_eq!(paused.stage, "paused");
        let status = StatusView {
            seq: 7,
            recording: Some(id.into()),
            elapsed_ms: 61000,
            paused: true,
            resuming: false,
            saving: false,
            sources: vec![SourceView {
                kind: "microphone".into(),
                connected: true,
                device: "Microphone Array".into(),
                level: 120,
                warnings: vec!["interrupted".into()],
                stand_in: Some("USB Microphone".into()),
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
    fn a_waiting_note_names_the_setup_step_of_the_engine() {
        let note = parse_note(include_bytes!(
            "../../../../shared/fixtures/note/valid/recording.json"
        ))
        .unwrap()
        .header();
        let item = |waiting| serde_json::to_value(list_item(&note, waiting)).unwrap();
        assert_eq!(item(true)["waitingFor"], "model-parakeet");
        assert!(item(false)["waitingFor"].is_null());
    }

    // spec: recording R36 R40
    #[test]
    fn a_report_read_before_one_told_is_dropped() {
        let mut told = 0;
        assert!(super::newer(&mut told, 5));
        assert!(!super::newer(&mut told, 4), "read before the one told");
        assert!(!super::newer(&mut told, 5), "the same report again");
        assert!(super::newer(&mut told, 6));
        assert_eq!(told, 6);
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
