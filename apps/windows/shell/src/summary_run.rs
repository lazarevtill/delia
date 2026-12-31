// Spec: docs/specs/summary.md
//! A note's summary and follow-ups (R14, R15): written on a click, or for a ready note's summary by itself (R24), for a
//! ready note, one at a time per note, by the engine the user chose, with a long transcript read in parts that a Cancel
//! stops between requests, and saved in the note's summary file only while the note is still as it was read; and a
//! tick of an answer's task (R18).

use crate::credentials;
use crate::notes::NotesState;
use crate::strings::s;
use crate::summary::{self, Destination, Engine};
use crate::summary_auto::Naming;
use crate::templates;
use delia_core::log::log;
use delia_core::note::{Note, NoteStatus};
use delia_core::summary::{
    Input, Labels, Line, Plan, PlanError, Prompt, from_parts, halves, language_of, part_request,
    plan, tick,
};
use delia_store::meeting_file::MeetingFile;
use delia_store::notes::NoteStore;
use delia_store::summary_file::{Answer, Loaded, Summary, SummaryFile};
use serde::{Deserialize, Serialize};
use std::collections::{BTreeMap, HashMap};
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{Arc, LazyLock, Mutex};
use std::time::Instant;
use tauri::{AppHandle, Emitter, Manager, State};

/// The prompt and `partShare` of `shared/config/summary.json`.
#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct Config {
    part_share: f64,
    /// R2: the share of a transcript's letters that are Cyrillic from which it may be Russian.
    cyrillic_share: f64,
    prompt: PromptJson,
    title: TitleJson,
}

/// R2, R27: the English names of the languages a request may name, by their codes.
#[derive(Deserialize)]
struct TitleJson {
    languages: BTreeMap<String, String>,
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct PromptJson {
    system: String,
    part_system: String,
    /// R2: the line after the instructions.
    closing: Option<String>,
    written_closing: Option<String>,
    /// R2: the line naming the language to write in, in the closing line's place.
    named: Option<String>,
    labels: LabelsJson,
    templates: Vec<Instructions>,
    follow_ups: Vec<Instructions>,
    /// R23: the follow-up that suggests names for the speaker labels; the page offers it apart from the others.
    speakers: Instructions,
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct LabelsJson {
    title: String,
    attendees: String,
    agenda: String,
    my_notes: String,
    summary: String,
    transcript: String,
    transcript_part: String,
    part_notes: String,
    part: String,
}

#[derive(Deserialize)]
struct Instructions {
    id: String,
    instructions: String,
    system: Option<String>,
}

struct Writing {
    system: &'static str,
    text: String,
}

/// R18: every write of a note's summary file, a run's answer or a tick, reads and writes it under this lock, so neither
/// undoes the other.
static FILE: Mutex<()> = Mutex::new(());

static CONFIG: LazyLock<Config> = LazyLock::new(|| {
    serde_json::from_str(include_str!("../../../../shared/config/summary.json"))
        .expect("shared/config/summary.json is valid; a test parses it")
});

fn prompt(system: &'static str) -> Prompt<'static> {
    let p = &CONFIG.prompt;
    Prompt {
        system,
        part_system: &p.part_system,
        closing: p.closing.as_deref(),
        written_closing: p.written_closing.as_deref(),
        named: p.named.as_deref(),
        labels: Labels {
            title: &p.labels.title,
            attendees: &p.labels.attendees,
            agenda: &p.labels.agenda,
            my_notes: &p.labels.my_notes,
            summary: &p.labels.summary,
            transcript: &p.labels.transcript,
            transcript_part: &p.labels.transcript_part,
            part_notes: &p.labels.part_notes,
            part: &p.labels.part,
        },
    }
}

/// What a run writes: the summary with a template, or a follow-up's answer.
#[derive(Clone)]
enum Kind {
    Summary(String),
    FollowUp(String),
}

/// R2, R20: the ids of the config's templates, in its order.
pub(crate) fn built_in_templates() -> Vec<&'static str> {
    CONFIG
        .prompt
        .templates
        .iter()
        .map(|t| t.id.as_str())
        .collect()
}

impl Kind {
    /// The template's or follow-up's instructions: the config's, else for a summary the user's own template `own`
    /// gives (R19); another id is refused.
    fn instructions(&self, own: impl FnOnce(&str) -> Option<String>) -> Result<Writing, String> {
        let found = match self {
            Kind::Summary(id) => CONFIG.prompt.templates.iter().find(|i| &i.id == id),
            Kind::FollowUp(id) => CONFIG
                .prompt
                .follow_ups
                .iter()
                .chain(std::iter::once(&CONFIG.prompt.speakers))
                .find(|i| &i.id == id),
        };
        if let Some(found) = found {
            return Ok(Writing {
                system: found.system.as_deref().unwrap_or(&CONFIG.prompt.system),
                text: found.instructions.clone(),
            });
        }
        match self {
            Kind::Summary(id) => own(id)
                .map(|text| Writing {
                    system: &CONFIG.prompt.system,
                    text,
                })
                .ok_or_else(s::summary_error_template),
            Kind::FollowUp(id) => Err(s::error_unexpected(id)),
        }
    }

    /// The name the page knows a run by: `summary`, or the follow-up's id.
    fn name(&self) -> String {
        match self {
            Kind::Summary(_) => "summary".into(),
            Kind::FollowUp(id) => id.clone(),
        }
    }
}

/// R14: the run of each note that has one, with its Cancel, whether it is saving its answer, which a Cancel no longer
/// stops, and whether it is automatic (R24).
struct Run {
    kind: String,
    cancel: Arc<AtomicBool>,
    committing: bool,
    auto: bool,
    /// Why the run was stopped, first reason first, also while it was saving its answer, when no Cancel is taken.
    stopped: Option<Stop>,
    /// R28: the run's number when its engine is the program on this PC, whose request its Cancel ends.
    on_this_pc: Option<u64>,
}

/// Why a run was stopped: the user's Cancel or the note's move away, a change of Settings or a key (R25), a call that
/// started (R24, recording R45), or the note saved ready again (R24).
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub(crate) enum Stop {
    User,
    Settings,
    Call,
    Ready,
}

static RUNS: LazyLock<Mutex<HashMap<String, Run>>> = LazyLock::new(Mutex::default);
/// Note R17: `act`, the note's move away, only while no run of it goes on, with the runs held meanwhile, so none starts
/// until the move is done; a run that starts after it finds no note (`start`). An automatic run not saving its answer
/// yet is stopped by the move instead (R24). `None` when another run goes on.
pub(crate) fn unless_running<T>(id: &str, act: impl FnOnce() -> T) -> Option<T> {
    let mut runs = RUNS.lock().unwrap();
    match runs.get_mut(id) {
        None => Some(act()),
        Some(run) if run.auto && !run.committing => {
            stop(run, Stop::User);
            Some(act())
        }
        Some(_) => None,
    }
}

/// R24, R25: marks `run` stopped for `why` unless something stopped it before, and takes the Cancel at once; while
/// the run saves its answer, which no Cancel stops, the stop waits for its title, after it (`reopen`). Whether `why`
/// is the reason the run stopped.
fn stop(run: &mut Run, why: Stop) -> bool {
    let first = *run.stopped.get_or_insert(why) == why;
    if !run.committing {
        run.cancel.store(true, Ordering::SeqCst);
    }
    first
}

/// R25: the switch was turned off, the engine, its address or AI changed, or its key was saved or removed: every
/// automatic run stops, its remaining requests and its title's too; one saving its summary keeps it, and its title is
/// stopped.
pub(crate) fn cancel_autos() {
    for run in RUNS.lock().unwrap().values_mut() {
        if run.auto {
            stop(run, Stop::Settings);
        }
    }
}

/// R27: the summary of the note's automatic run is saved and its title is still to come, which a Cancel stops again,
/// as does a stop that came while the summary was saved.
pub(crate) fn reopen(id: &str) {
    if let Some(run) = RUNS.lock().unwrap().get_mut(id) {
        run.committing = false;
        if run.stopped.is_some() {
            run.cancel.store(true, Ordering::SeqCst);
        }
    }
}

/// R24: stops the note's automatic run for `why`, a call or the note saved ready again, as Cancel does; a run the
/// user started goes on. Whether `why` stopped it, and nothing before, as the user's Cancel.
pub(crate) fn cancel_auto(id: &str, why: Stop) -> bool {
    match RUNS.lock().unwrap().get_mut(id) {
        Some(run) if run.auto => stop(run, why),
        _ => false,
    }
}

/// What a run needs of the app: its notes and settings, an engine's saved key (R9), and the window, which hears
/// `summary-changed`. The app is the one host; the tests give their own.
pub(crate) trait Host: Clone + Send + 'static {
    fn notes_state(&self) -> &NotesState;
    fn key(&self, preset: &str) -> std::io::Result<Option<credentials::Saved>>;
    fn changed(&self, id: &str);

    /// R26: automatic summaries were paused, or went on.
    fn auto_changed(&self);

    /// R24: whether a call is on, a recording starting included (recording R45).
    fn call(&self) -> bool {
        crate::call::on()
    }

    /// R30: whether the file the program on this PC writes with is in place.
    fn local_file(&self) -> bool {
        crate::local_engine::file_in_place()
    }
}

impl Host for AppHandle {
    fn notes_state(&self) -> &NotesState {
        self.state::<NotesState>().inner()
    }

    fn key(&self, preset: &str) -> std::io::Result<Option<credentials::Saved>> {
        summary::read_key(preset)
    }

    fn changed(&self, id: &str) {
        let _ = self.emit("summary-changed", id);
    }

    fn auto_changed(&self) {
        let _ = self.emit("summary-auto-changed", ());
    }
}

/// How a run ended: its answer saved, a failure with its code and words, nothing, as after a Cancel, or, for an
/// automatic run whose note changed meanwhile, nothing for now, as the note runs again (R24).
pub(crate) enum Ended {
    Saved(String),
    Failed(&'static str, String),
    Cancelled,
    Again,
}

/// R14: why a note's last run wrote nothing, until its next run starts; memory only.
static FAILED: LazyLock<Mutex<HashMap<String, String>>> = LazyLock::new(Mutex::default);

/// The tests' notes reuse their ids, so each test starts with no failure kept from another's.
#[cfg(test)]
pub(crate) fn forget_failures() {
    FAILED
        .lock()
        .unwrap_or_else(std::sync::PoisonError::into_inner)
        .clear();
}

/// R14: why the note's last run wrote nothing, if it did.
pub(crate) fn failure(id: &str) -> Option<String> {
    FAILED.lock().unwrap().get(id).cloned()
}

/// A note's summary file as the page shows it, with the run in progress and the last failure.
#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
pub struct SummaryView {
    summary: Option<Summary>,
    follow_ups: BTreeMap<String, Answer>,
    running: Option<String>,
    /// R24: what the note's automatic run waits for, or None.
    waiting: Option<crate::summary_auto::Wait>,
    failure: Option<String>,
    newer: bool,
}

/// R10, R11, R14: the note's summary and follow-up answers, what is being written and why the last run wrote nothing.
#[tauri::command(async)]
pub fn notes_summary(state: State<NotesState>, id: String) -> Result<SummaryView, String> {
    let store = state.notes.store();
    let loaded = store
        .load_summary(&id)
        .map_err(|e| s::error_unexpected(&e.to_string()))?;
    let newer = loaded == Loaded::Newer;
    let file = match loaded {
        Loaded::File(file) => file,
        _ => SummaryFile::default(),
    };
    // One lock at a time: a settings change holds the settings while it stops the runs.
    let running = RUNS.lock().unwrap().get(&id).map(|r| r.kind.clone());
    let settings = state.settings.lock().unwrap().clone();
    let waiting = crate::summary_auto::wait_of(&id, &settings);
    Ok(SummaryView {
        summary: file.summary,
        follow_ups: file.follow_ups,
        running,
        waiting,
        failure: failure(&id),
        newer,
    })
}

/// What starts a run.
pub(crate) enum By {
    /// R14: a click, with the engine's `endpoint` as the page named it.
    Click(Option<String>),
    /// R24: the note's turn in the queue, with where its calls were to go as it was saved ready (R25).
    Queue(Option<Destination>),
}

/// R14: writes the note's summary with the template `template`, in the language whose code `language` is, when the
/// user chose one (R2).
#[tauri::command(async)]
pub fn notes_summarize(
    app: AppHandle,
    id: String,
    template: String,
    language: Option<String>,
    endpoint: Option<String>,
) -> Result<(), String> {
    let by = By::Click(endpoint);
    start(&app, id, Kind::Summary(template), language, by)
}

/// R15: writes the follow-up `kind` of the note, in the language whose code `language` is, when the user chose one
/// (R2).
#[tauri::command(async)]
pub fn notes_follow_up(
    app: AppHandle,
    id: String,
    kind: String,
    language: Option<String>,
    endpoint: Option<String>,
) -> Result<(), String> {
    let by = By::Click(endpoint);
    start(&app, id, Kind::FollowUp(kind), language, by)
}

/// R2: the English name of the language whose code is `code`, among those a request may name.
fn language_name(code: &str) -> Option<&'static str> {
    CONFIG.title.languages.get(code).map(String::as_str)
}

/// R24: starts a ready note's automatic summary with the template its picker would start at (collections R4), while
/// the engine writes by itself for its host now and nothing paused it (R25, R26), the note has no summary and no run of
/// it goes on, and only on the engine and host it is `bound` to (R25, R30); refused otherwise.
pub(crate) fn start_auto<H: Host>(
    host: &H,
    id: &str,
    bound: Option<Destination>,
) -> Result<(), String> {
    let state = host.notes_state();
    let chosen = state.settings.lock().unwrap().summary_template.clone();
    let collection = crate::collections::template_of(&state.data_dir, id);
    let template = templates::start(&state.data_dir, chosen.as_deref(), collection.as_deref());
    start(
        host,
        id.to_string(),
        Kind::Summary(template),
        None,
        By::Queue(bound),
    )
}

/// R14: stops the note's run after the request it is waiting for; that answer and every later one are not saved. A run
/// already saving its answer goes on.
#[tauri::command(async)]
pub fn notes_summary_cancel(app: AppHandle, id: String) {
    // R24: an automatic run the user cancelled is owed nothing more, also when Delia quits before it ends.
    // The turn of the run this Cancel stops, read before it, as that run's end may start the note's next turn at once.
    let turn = crate::summary_auto::running_turn(&id);
    if cancel_run(&id) {
        crate::summary_auto::cancelled(&app, &id, turn);
    }
}

/// R27: Name the call: the note's title written from its saved summary, whatever it is.
#[tauri::command(async)]
pub fn notes_title(app: AppHandle, id: String) -> Result<(), String> {
    start_title(&app, id)
}

/// R27: checks what Name the call needs, a ready note with a saved summary and an engine, takes the note's slot as a
/// run of R14 does, so Cancel stops it, and asks for the title; the page hears `summary-changed` when it ends, and a
/// failure says why as a run's does.
pub(crate) fn start_title<H: Host>(host: &H, id: String) -> Result<(), String> {
    let state = host.notes_state();
    let settings = state.settings.lock().unwrap().clone();
    let Some(engine_id) = settings.summary_engine.clone() else {
        return Err(s::summary_error_no_engine());
    };
    let engine = summary::engine(&settings, &engine_id)?;
    let note = state.notes.get(&id).ok_or_else(s::notes_error_gone)?;
    if note.status != NoteStatus::Ready {
        return Err(s::notes_error_changed());
    }
    let saved = match state
        .notes
        .store()
        .load_summary(&id)
        .map_err(|e| s::error_unexpected(&e.to_string()))?
    {
        Loaded::Newer => return Err(s::summary_error_newer()),
        Loaded::File(SummaryFile {
            summary: Some(saved),
            ..
        }) => saved.text,
        _ => return Err(s::notes_error_changed()),
    };
    let cancel = Arc::new(AtomicBool::new(false));
    let ticket = TICKETS.fetch_add(1, Ordering::SeqCst);
    let mark = crate::local_engine::RunMark {
        ticket,
        cancel: Arc::clone(&cancel),
        auto: false,
    };
    {
        let mut runs = RUNS.lock().unwrap();
        if runs.contains_key(&id) {
            return Err(s::summary_error_running());
        }
        runs.insert(
            id.clone(),
            Run {
                kind: "title".into(),
                cancel: Arc::clone(&cancel),
                committing: false,
                auto: false,
                stopped: None,
                on_this_pc: engine.on_this_pc().then_some(ticket),
            },
        );
    }
    // Note R17: a note moved away meanwhile sends nothing.
    if state.notes.note_status(&id).is_none() {
        RUNS.lock().unwrap().remove(&id);
        return Err(s::notes_error_gone());
    }
    FAILED.lock().unwrap().remove(&id);
    let worker = host.clone();
    let started = std::thread::Builder::new()
        .name("delia-title".into())
        .spawn({
            let id = id.clone();
            move || {
                crate::local_engine::as_run(mark, move || {
                    // R28: the program on this PC runs for the request.
                    let _held = engine.on_this_pc().then(crate::local_engine::lease);
                    let named = engine
                        .key_using(|preset| worker.key(preset))
                        .map_err(|_| ("keyRead", s::summary_key_unavailable()))
                        .and_then(|key| {
                            crate::summary_auto::name_note(
                                &worker,
                                &id,
                                &engine,
                                key.as_ref(),
                                &saved,
                                &cancel,
                                Naming::Click,
                            )
                        });
                    match named {
                        Ok(()) | Err(("cancelled", _)) => {}
                        Err((code, words)) => {
                            log("a title was not written", &[("code", &code)]);
                            FAILED.lock().unwrap().insert(id.clone(), words);
                        }
                    }
                    RUNS.lock().unwrap().remove(&id);
                    worker.changed(&id);
                })
            }
        });
    if started.is_err() {
        RUNS.lock().unwrap().remove(&id);
        return Err(s::error_unexpected("the title could not start"));
    }
    host.changed(&id);
    Ok(())
}

/// R14: `notes_summary_cancel`'s stop of the note's run; whether it stopped an automatic one.
pub(crate) fn cancel_run(id: &str) -> bool {
    let (on_this_pc, auto) = match RUNS.lock().unwrap().get_mut(id) {
        Some(run) if !run.committing => {
            stop(run, Stop::User);
            (run.on_this_pc, run.auto)
        }
        _ => (None, false),
    };
    // R28: the request it waits for ends with the program, only while that request holds the program's slot; the
    // next request starts it again.
    if let Some(ticket) = on_this_pc {
        crate::local_engine::end_for(ticket);
    }
    auto
}

/// R30: Remove: every run on this PC stops as Cancel does, before the program ends, so none ends as a failure.
pub(crate) fn cancel_on_this_pc() {
    for run in RUNS.lock().unwrap().values_mut() {
        if run.on_this_pc.is_some() && !run.committing {
            stop(run, Stop::User);
        }
    }
}

/// R28: the number of the next run, which marks its requests to the program on this PC.
static TICKETS: std::sync::atomic::AtomicU64 = std::sync::atomic::AtomicU64::new(1);

/// R14: whether the run of `id` may save its answer: not when a Cancel came first. From then on a Cancel is too late,
/// so one that was taken always wins and one that was not never changes what is saved.
pub(crate) fn may_commit(id: &str) -> bool {
    match RUNS.lock().unwrap().get_mut(id) {
        Some(run) if !run.cancel.load(Ordering::SeqCst) => {
            run.committing = true;
            true
        }
        _ => false,
    }
}

/// R1, R15: the saved summary a run's request carries: a follow-up's only, never a summary's own rewrite.
fn carried(kind: &Kind, saved: Option<String>) -> Option<String> {
    match kind {
        Kind::FollowUp(_) => saved,
        Kind::Summary(_) => None,
    }
}

/// R14, R15, R24: checks everything a run needs, takes the note's slot and starts the run, in the language whose code
/// `language` is when the user chose one (R2); the page hears `summary-changed` when it ends. A click's goes only
/// where the page said it would. An automatic run also needs the engine to write by itself now, to be the one the note
/// is bound to (R25, R30), and the note to have no summary.
fn start<H: Host>(
    host: &H,
    id: String,
    kind: Kind,
    language: Option<String>,
    by: By,
) -> Result<(), String> {
    let auto = matches!(by, By::Queue(_));
    // R26: taken before the settings, so a change after it never lets an old failure pause.
    let generation = crate::summary_auto::generation();
    let state = host.notes_state();
    let settings = state.settings.lock().unwrap().clone();
    let Some(engine_id) = settings.summary_engine.clone() else {
        return Err(s::summary_error_no_engine());
    };
    let engine = summary::engine(&settings, &engine_id)?;
    // R30: from the same read of the settings, so a choice made after it stops the run as R25 says.
    match by {
        By::Click(shown) => engine.shown_as(shown.as_deref())?,
        By::Queue(bound) => {
            if bound != Some(engine.destination())
                || !crate::summary_auto::writes(&settings, &engine)
            {
                return Err(s::summary_error_no_engine());
            }
        }
    }
    // R30: an automatic run on this PC never starts without its file, so it neither fails nor pauses: it waits for it.
    if auto && engine.on_this_pc() && crate::summary_auto::hold(host, &id) {
        return Err(s::summary_error_local_downloading());
    }
    let instructions = kind.instructions(|own| templates::instructions(&state.data_dir, own))?;
    let language = language
        .map(|code| language_name(&code).ok_or_else(|| s::error_unexpected(&code)))
        .transpose()?;
    let note = state.notes.get(&id).ok_or_else(s::notes_error_gone)?;
    if note.status != NoteStatus::Ready {
        return Err(s::notes_error_changed());
    }
    let store = state.notes.store();
    let saved = match store
        .load_summary(&id)
        .map_err(|e| s::error_unexpected(&e.to_string()))?
    {
        Loaded::Newer => return Err(s::summary_error_newer()),
        Loaded::File(file) => file.summary.map(|s| s.text),
        Loaded::None => None,
    };
    if auto && saved.is_some() {
        return Err(s::summary_error_running());
    }
    let summary_text = carried(&kind, saved);
    // People R1: the call's people and agenda go with the title; a file that cannot be read gives none.
    let meeting = match store.load_meeting(&id) {
        Ok(Loaded::File(file)) => file,
        _ => MeetingFile::default(),
    };
    let cancel = Arc::new(AtomicBool::new(false));
    let ticket = TICKETS.fetch_add(1, Ordering::SeqCst);
    let mark = crate::local_engine::RunMark {
        ticket,
        cancel: Arc::clone(&cancel),
        auto,
    };
    {
        let mut runs = RUNS.lock().unwrap();
        if runs.contains_key(&id) {
            return Err(s::summary_error_running());
        }
        runs.insert(
            id.clone(),
            Run {
                kind: kind.name(),
                cancel: Arc::clone(&cancel),
                committing: false,
                auto,
                stopped: None,
                on_this_pc: engine.on_this_pc().then_some(ticket),
            },
        );
    }
    // Note R17: a note moved away while this run was admitted is gone now; its run sends nothing.
    if state.notes.note_status(&id).is_none() {
        RUNS.lock().unwrap().remove(&id);
        return Err(s::notes_error_gone());
    }
    // R25: a switch turned off or an engine changed while this run was admitted came before `cancel_autos` could see
    // it in RUNS; the settings are read again now that it can.
    if auto && !crate::summary_auto::still_writes(host, &engine) {
        RUNS.lock().unwrap().remove(&id);
        return Err(s::summary_error_no_engine());
    }
    // R24: so is a call that started meanwhile, which found no run to stop: the note waits again instead.
    if auto && host.call() {
        RUNS.lock().unwrap().remove(&id);
        crate::summary_auto::wait_again(&id);
        return Err(s::summary_error_running());
    }
    FAILED.lock().unwrap().remove(&id);
    let worker = host.clone();
    let started = std::thread::Builder::new()
        .name("delia-summary".into())
        .spawn({
            let id = id.clone();
            move || {
                crate::local_engine::as_run(mark, move || {
                    // R28: the program on this PC runs from the first request through the title (R27).
                    let _held = engine.on_this_pc().then(crate::local_engine::lease);
                    let began = Instant::now();
                    let key = engine.key_using(|preset| worker.key(preset));
                    let outcome = match &key {
                        Ok(key) => run(
                            &engine,
                            key.as_ref(),
                            &note,
                            &meeting,
                            summary_text.as_deref(),
                            &instructions,
                            language,
                            &cancel,
                        ),
                        Err(_) => Err(("keyRead", s::summary_key_unavailable())),
                    };
                    let asked = Asked { note, meeting };
                    let ended = finish(&worker, &id, &kind, &engine, &asked, outcome, began, auto);
                    // R27: the note's slot is held through its title, so a click meanwhile is refused as running; a
                    // summary written on a click names the call again while its title is Delia's.
                    if let (false, Kind::Summary(_), Ended::Saved(summary)) = (auto, &kind, &ended)
                    {
                        reopen(&id);
                        let key = key.as_ref().ok().and_then(Option::as_ref);
                        let named = crate::summary_auto::name_note(
                            &worker,
                            &id,
                            &engine,
                            key,
                            summary,
                            &cancel,
                            Naming::Summary,
                        );
                        if let Err((code, _)) = named
                            && code != "cancelled"
                        {
                            log("a title was not written", &[("code", &code)]);
                        }
                    }
                    if auto {
                        let key = key.ok().flatten();
                        crate::summary_auto::ended(
                            &worker,
                            &id,
                            &engine,
                            key.as_ref(),
                            ended,
                            &cancel,
                            generation,
                        );
                    }
                    RUNS.lock().unwrap().remove(&id);
                    worker.changed(&id);
                    if auto {
                        crate::summary_auto::done(&worker, &id);
                    }
                })
            }
        });
    if started.is_err() {
        RUNS.lock().unwrap().remove(&id);
        return Err(s::error_unexpected("the summary could not start"));
    }
    host.changed(&id);
    Ok(())
}

/// R1 to R3, R14: the note's requests, in order, and the last answer; a Cancel between requests ends it. They name the
/// language `language`, the user's choice, else the one the transcript is in when Delia can tell it (R2).
#[allow(clippy::too_many_arguments)]
fn run(
    engine: &Engine,
    key: Option<&credentials::Saved>,
    note: &Note,
    meeting: &MeetingFile,
    summary_text: Option<&str>,
    instructions: &Writing,
    language: Option<&str>,
    cancel: &AtomicBool,
) -> Result<String, (&'static str, String)> {
    let lines: Vec<Line> = note
        .lines
        .iter()
        .map(|line| Line {
            speaker: note
                .speakers
                .iter()
                .find(|s| s.id == line.speaker)
                .map_or(line.speaker.as_str(), |s| s.name.as_str()),
            start_ms: line.start_ms,
            text: &line.text,
        })
        .collect();
    let language = language.or_else(|| language_name(language_of(&lines, CONFIG.cyrillic_share)?));
    let input = Input {
        title: &note.title,
        attendees: &meeting.attendees,
        agenda: meeting.agenda.as_deref(),
        my_notes: &note.my_notes,
        lines,
        summary: summary_text,
        language,
    };
    let prompt = prompt(instructions.system);
    let instructions = &instructions.text;
    let max_chars = engine.max_request_chars();
    let planned =
        plan(&prompt, &input, instructions, max_chars, CONFIG.part_share).map_err(plan_words)?;
    let request = match planned {
        Plan::Single(request) => request,
        Plan::Parts(mut parts) => {
            let mut answers = Vec::with_capacity(parts.len());
            while answers.len() < parts.len() {
                let i = answers.len();
                let part = part_request(&prompt, &input, &parts[i], i + 1, parts.len());
                // Right before it is sent, so nothing goes once the run was cancelled.
                if cancel.load(Ordering::SeqCst) {
                    return Err(("cancelled", String::new()));
                }
                match asked(cancel, summary::ask(engine, key, &part.system, &part.user)) {
                    // R3: notes the engine cut at its length limit are read again in two halves.
                    Err(("cut", words)) => {
                        let (first, rest) = halves(&parts[i]).ok_or(("cut", words))?;
                        parts.splice(i..=i, [first, rest]);
                    }
                    answer => answers.push(answer?),
                }
                // R14: a Cancel while the part was asked wins over what its notes came to.
                if cancel.load(Ordering::SeqCst) {
                    return Err(("cancelled", String::new()));
                }
                // R3: notes already longer than the last request may be can only end too long.
                let notes: usize = answers
                    .iter()
                    .map(|a: &String| a.trim().chars().count())
                    .sum();
                if notes > max_chars {
                    return Err(plan_words(PlanError::TooLong));
                }
            }
            from_parts(&prompt, &input, instructions, &answers, max_chars).map_err(plan_words)?
        }
    };
    if cancel.load(Ordering::SeqCst) {
        return Err(("cancelled", String::new()));
    }
    let text = asked(
        cancel,
        summary::ask(engine, key, &request.system, &request.user),
    )?;
    if cancel.load(Ordering::SeqCst) {
        return Err(("cancelled", String::new()));
    }
    Ok(text)
}

/// R14, R28: a request that failed after a Cancel, as when the Cancel ended the program it waited for, was cancelled.
fn asked(
    cancel: &AtomicBool,
    answer: Result<String, (&'static str, String)>,
) -> Result<String, (&'static str, String)> {
    answer.map_err(|failure| {
        if cancel.load(Ordering::SeqCst) {
            ("cancelled", String::new())
        } else {
            failure
        }
    })
}

fn plan_words(error: PlanError) -> (&'static str, String) {
    match error {
        PlanError::Nothing => ("nothing", s::summary_error_nothing()),
        PlanError::TooLong => ("tooLong", s::summary_error_too_long()),
    }
}

/// R14, R15: saves the answer, but only while the note is still ready with the transcript and notes it was read with;
/// otherwise, and on a failure, the note keeps what it had and the page learns why. The caller frees the note's slot.
#[allow(clippy::too_many_arguments)]
fn finish<H: Host>(
    host: &H,
    id: &str,
    kind: &Kind,
    engine: &Engine,
    asked: &Asked,
    outcome: Result<String, (&'static str, String)>,
    began: Instant,
    auto: bool,
) -> Ended {
    let state = host.notes_state();
    let ended = match outcome {
        Ok(_) if !may_commit(id) => Ended::Cancelled,
        Ok(text) => {
            // The people and agenda it was asked with must still be the note's: checked under the lock their writes
            // take, then the note's under its own, so neither changes between the check and the save.
            let _meeting = crate::people::MEETING.lock().unwrap();
            let saved = state.notes.while_unchanged(
                id,
                |now| {
                    unchanged(&asked.note, Some(now))
                        && meeting_unchanged(state.notes.store(), id, &asked.meeting)
                },
                || save(state, id, kind, engine, text.clone(), auto),
            );
            match saved {
                Some(Ok(true)) => Ended::Saved(text),
                Some(Ok(false)) => Ended::Cancelled,
                Some(Err(words)) => Ended::Failed("saveFailed", words),
                // R24: an automatic run's note changed meanwhile: it runs again as it is now, with no error shown.
                None if auto && crate::summary_auto::again(id) => Ended::Again,
                None => Ended::Failed("changed", s::summary_error_changed()),
            }
        }
        Err(("cancelled", _)) => Ended::Cancelled,
        Err((code, words)) => {
            log("a summary run failed", &[("code", &code)]);
            Ended::Failed(code, words)
        }
    };
    match &ended {
        Ended::Failed(_, words) => {
            FAILED.lock().unwrap().insert(id.to_string(), words.clone());
        }
        _ => log("a summary run ended", &[("duration", &began.elapsed())]),
    }
    host.changed(id);
    ended
}

/// R14: whether the note is still what the run read: ready, with the same title, My notes and transcript, its speakers'
/// names included (note R19).
fn unchanged(before: &Note, now: Option<&Note>) -> bool {
    now.is_some_and(|n| {
        n.status == NoteStatus::Ready
            && n.lines == before.lines
            && n.speakers == before.speakers
            && n.my_notes == before.my_notes
            && n.title == before.title
    })
}

/// R14: what a run was read with, which must still be the note's when its answer is saved.
struct Asked {
    note: Note,
    meeting: MeetingFile,
}

/// R14: whether the note's people and agenda are still those a run was asked with, read as the run read them.
fn meeting_unchanged(store: &NoteStore, id: &str, before: &MeetingFile) -> bool {
    let now = match store.load_meeting(id) {
        Ok(Loaded::File(file)) => file,
        _ => MeetingFile::default(),
    };
    now.attendees == before.attendees && now.agenda == before.agenda
}

/// R10, R15: the summary replaces the note's summary, a follow-up its earlier answer of that kind; the rest stays. An
/// automatic summary (`auto`) saves nothing over a summary there now; whether it was saved.
fn save(
    state: &NotesState,
    id: &str,
    kind: &Kind,
    engine: &Engine,
    text: String,
    auto: bool,
) -> Result<bool, String> {
    let _file = FILE.lock().unwrap();
    let store = state.notes.store();
    let mut file = match store
        .load_summary(id)
        .map_err(|e| s::error_unexpected(&e.to_string()))?
    {
        Loaded::File(file) => file,
        Loaded::None => SummaryFile::default(),
        Loaded::Newer => return Err(s::summary_error_newer()),
    };
    // R24: an automatic summary never replaces one, as one the user wrote while it waited.
    if auto && file.summary.is_some() {
        return Ok(false);
    }
    let created_ms = delia_store::now_ms();
    match kind {
        Kind::Summary(template) => {
            file.summary = Some(Summary {
                text,
                template: template.clone(),
                preset: engine.preset_id().to_string(),
                model: engine.model().to_string(),
                created_ms,
            });
        }
        Kind::FollowUp(follow_up) => {
            file.follow_ups.insert(
                follow_up.clone(),
                Answer {
                    text,
                    preset: engine.preset_id().to_string(),
                    model: engine.model().to_string(),
                    created_ms,
                },
            );
        }
    }
    store
        .save_summary(id, &file)
        .map(|()| true)
        .map_err(|e| s::notes_error_save_failed(&e.to_string()))
}

/// R18: ticks or unticks the `index`-th task of the summary (`answer` "summary") or of a follow-up's answer (its kind),
/// only while that answer is still the one the page showed (`created_ms`). The window hears `summary-changed`.
#[tauri::command(async)]
pub fn notes_summary_tick(
    app: AppHandle,
    state: State<NotesState>,
    id: String,
    answer: String,
    created_ms: i64,
    index: usize,
    checked: bool,
) -> Result<(), String> {
    let ticked = tick_saved(
        state.notes.store(),
        &id,
        &answer,
        created_ms,
        index,
        checked,
    );
    let _ = app.emit("summary-changed", &id);
    ticked
}

fn tick_saved(
    store: &NoteStore,
    id: &str,
    answer: &str,
    created_ms: i64,
    index: usize,
    checked: bool,
) -> Result<(), String> {
    let _file = FILE.lock().unwrap();
    let mut file = match store
        .load_summary(id)
        .map_err(|e| s::error_unexpected(&e.to_string()))?
    {
        Loaded::File(file) => file,
        Loaded::None => SummaryFile::default(),
        Loaded::Newer => return Err(s::summary_error_newer()),
    };
    let shown = match answer {
        "summary" => file
            .summary
            .as_mut()
            .filter(|a| a.created_ms == created_ms)
            .map(|a| &mut a.text),
        kind => file
            .follow_ups
            .get_mut(kind)
            .filter(|a| a.created_ms == created_ms)
            .map(|a| &mut a.text),
    };
    let Some(text) = shown else {
        return Err(s::summary_error_answer_changed());
    };
    let Some(ticked) = tick(text, index, checked) else {
        return Err(s::summary_error_answer_changed());
    };
    *text = ticked;
    store
        .save_summary(id, &file)
        .map_err(|e| s::notes_error_save_failed(&e.to_string()))
}

#[cfg(test)]
mod tests {
    use super::{
        CONFIG, Kind, RUNS, Run, carried, language_name, may_commit, run, tick_saved, unchanged,
    };
    use crate::summary::{edited, engine};
    use delia_core::note::{Language, Line, Note, NoteStatus, Speaker};
    use delia_store::meeting_file::MeetingFile;
    use delia_store::settings::Settings;
    use std::io::{BufRead, BufReader, Read, Write};
    use std::net::TcpListener;
    use std::sync::atomic::AtomicBool;
    use std::sync::mpsc;

    fn note(lines: usize, text: &str) -> Note {
        Note {
            id: "1763380800000".into(),
            title: "Release planning".into(),
            start_ms: 1_763_380_800_000,
            end_ms: Some(1_763_380_860_000),
            start_local: "2026-11-17 12:00".into(),
            status: NoteStatus::Ready,
            language: Language::Auto,
            error: None,
            my_notes: "Ship Friday".into(),
            edited: false,
            sources: Vec::new(),
            speakers: vec![Speaker {
                id: "me".into(),
                name: "Me".into(),
                color: 0,
                is_me: true,
                voice_print: None,
            }],
            lines: (0..lines)
                .map(|i| Line {
                    id: format!("l{i}"),
                    speaker: "me".into(),
                    start_ms: i as u64 * 1000,
                    end_ms: i as u64 * 1000 + 500,
                    text: text.into(),
                })
                .collect(),
        }
    }

    /// A fake engine on 127.0.0.1 that answers every request with the text `answer` and reports each request's system
    /// and user text, joined by a blank line.
    fn engine_answering(answer: &'static str) -> (String, mpsc::Receiver<String>) {
        engine_cutting(answer, usize::MAX)
    }

    /// `engine_answering`, stopping at its length limit (`finish_reason` `length`) for a request whose user text is
    /// longer than `longest` characters, as a small model's notes on a long part run past what it writes.
    fn engine_cutting(answer: &'static str, longest: usize) -> (String, mpsc::Receiver<String>) {
        engine_with(answer, longest, || {})
    }

    /// `engine_cutting`, with `before` called once a request came and before its answer goes.
    fn engine_with(
        answer: &'static str,
        longest: usize,
        before: impl Fn() + Send + 'static,
    ) -> (String, mpsc::Receiver<String>) {
        let listener = TcpListener::bind("127.0.0.1:0").unwrap();
        let url = format!("http://{}", listener.local_addr().unwrap());
        let (tx, rx) = mpsc::channel();
        std::thread::spawn(move || {
            for stream in listener.incoming() {
                let Ok(mut stream) = stream else { continue };
                let mut reader = BufReader::new(stream.try_clone().unwrap());
                let mut length = 0;
                loop {
                    let mut line = String::new();
                    reader.read_line(&mut line).unwrap();
                    if let Some(v) = line.to_ascii_lowercase().strip_prefix("content-length:") {
                        length = v.trim().parse().unwrap();
                    }
                    if line == "\r\n" {
                        break;
                    }
                }
                let mut sent = vec![0; length];
                reader.read_exact(&mut sent).unwrap();
                let body: serde_json::Value = serde_json::from_slice(&sent).unwrap();
                let text = |i: usize| body["messages"][i]["content"].as_str().unwrap().to_string();
                let _ = tx.send(format!("{}\n\n{}", text(0), text(1)));
                before();
                let finish = if text(1).chars().count() > longest {
                    "length"
                } else {
                    "stop"
                };
                let reply = serde_json::json!({"choices": [{"message": {"content": answer}, "finish_reason": finish}]})
                    .to_string();
                let head = format!(
                    "HTTP/1.1 200 OK\r\nContent-Length: {}\r\nConnection: close\r\n\r\n",
                    reply.len()
                );
                let _ = stream.write_all((head + &reply).as_bytes());
            }
        });
        (url, rx)
    }

    fn local(url: &str) -> crate::summary::Engine {
        let (settings, _) = edited(
            &Settings::default(),
            "custom",
            &format!("{url}/v1"),
            "local",
        )
        .unwrap();
        engine(&settings, "custom").unwrap()
    }

    // spec: summary R14
    #[test]
    fn a_note_is_summarized_in_one_request_with_its_notes_and_transcript() {
        let (url, sent) = engine_answering("## Summary\nShip on Friday.");
        let general = Kind::Summary("general".into())
            .instructions(|_| None)
            .unwrap();
        let text = run(
            &local(&url),
            None,
            &note(2, "Let's ship."),
            &MeetingFile::default(),
            None,
            &general,
            None,
            &AtomicBool::new(false),
        );
        assert_eq!(text, Ok("## Summary\nShip on Friday.".to_string()));
        let user = sent.recv().unwrap();
        assert!(user.contains("My notes:\nShip Friday"), "{user}");
        assert!(user.contains("Me (0:01): Let's ship."), "{user}");
        assert!(sent.try_recv().is_err(), "one request");
    }

    // spec: summary R2 R14 R15
    #[test]
    fn a_run_writes_in_the_language_chosen_else_in_russian_when_the_transcript_is() {
        let (url, sent) = engine_answering("notes");
        let general = Kind::Summary("general".into())
            .instructions(|_| None)
            .unwrap();
        let ask = |note: &Note, language: Option<&str>| {
            run(
                &local(&url),
                None,
                note,
                &MeetingFile::default(),
                None,
                &general,
                language,
                &AtomicBool::new(false),
            )
            .unwrap();
            sent.recv().unwrap()
        };
        let russian = note(2, "Мы ставим релиз на пятницу.");
        let system = ask(&russian, None);
        assert!(
            system.contains("Write in Russian, whatever language the transcript is in."),
            "{system}"
        );
        let system = ask(&russian, Some("English"));
        assert!(
            system.contains("Write in English, whatever language the transcript is in."),
            "{system}"
        );
        let system = ask(&note(2, "Let's ship."), None);
        assert!(
            system.contains("Write in the language most of the transcript is in.")
                && !system.contains("whatever language"),
            "{system}"
        );
        assert_eq!(language_name("ru"), Some("Russian"));
        assert_eq!(language_name("es"), Some("Spanish"));
        assert_eq!(
            language_name("ko"),
            None,
            "a language the page never offers"
        );
    }

    // spec: summary R2 R15 R19. Only the task follow-up changes the role. The user's
    // own instructions may match its words without turning a summary into a follow-up.
    #[test]
    fn an_action_list_uses_its_own_role_and_the_chosen_language() {
        let (url, sent) = engine_answering("tasks");
        let task = Kind::FollowUp("actions".into())
            .instructions(|_| None)
            .unwrap();
        assert_ne!(task.system, CONFIG.prompt.system);
        let own = Kind::Summary("custom-1".into())
            .instructions(|_| Some(task.text.clone()))
            .unwrap();
        assert_eq!(own.system, CONFIG.prompt.system);
        for name in ["speakers", "email"] {
            let other = Kind::FollowUp(name.into()).instructions(|_| None).unwrap();
            assert_eq!(other.system, CONFIG.prompt.system);
        }
        run(
            &local(&url),
            None,
            &note(2, "Let's ship."),
            &MeetingFile::default(),
            Some("The plan"),
            &task,
            Some("Spanish"),
            &AtomicBool::new(false),
        )
        .unwrap();
        let request = sent.recv().unwrap();
        assert!(request.starts_with(&format!(
            "{}\n\n{}\n\nWrite in Spanish, whatever language the transcript is in.\n\n",
            task.system, task.text
        )));
        assert!(request.contains("Summary:\nThe plan"));
    }

    // spec: summary R3 R14
    #[test]
    fn a_long_call_is_read_in_parts_then_summarized_from_their_notes() {
        let (url, sent) = engine_answering("notes");
        let general = Kind::Summary("general".into())
            .instructions(|_| None)
            .unwrap();
        // About 30,000 characters of transcript, over the custom engine's 24,000.
        let long = note(300, &"word ".repeat(19));
        let text = run(
            &local(&url),
            None,
            &long,
            &MeetingFile::default(),
            None,
            &general,
            None,
            &AtomicBool::new(false),
        );
        assert_eq!(text, Ok("notes".to_string()));
        let users: Vec<String> = sent.try_iter().collect();
        assert!(
            users.len() >= 3,
            "two parts and the last request: {}",
            users.len()
        );
        assert!(users[0].contains("Transcript, part 1 of"), "{}", users[0]);
        assert!(
            users
                .last()
                .unwrap()
                .contains("Notes on the transcript, part by part")
        );
    }

    // spec: summary R3 R14
    #[test]
    fn a_part_whose_notes_the_engine_cut_is_read_again_in_two_halves() {
        // Parts of the custom engine's 19,200 characters; the fake cuts any request longer than 12,000.
        let (url, sent) = engine_cutting("notes", 12_000);
        let general = Kind::Summary("general".into())
            .instructions(|_| None)
            .unwrap();
        let long = note(300, &"word ".repeat(19));
        let text = run(
            &local(&url),
            None,
            &long,
            &MeetingFile::default(),
            None,
            &general,
            None,
            &AtomicBool::new(false),
        );
        assert_eq!(text, Ok("notes".to_string()));
        let sent: Vec<String> = sent.try_iter().collect();
        let (last, parts) = sent.split_last().unwrap();
        // What the fake saw is the system text, a blank line and the user's text, which starts at its title.
        let user = |p: &String| p[p.find("Title: ").unwrap()..].chars().count();
        let answered: Vec<&String> = parts.iter().filter(|p| user(p) <= 12_000).collect();
        assert!(
            answered.len() > 2,
            "the cut parts were read again in halves"
        );
        for i in 0..300 {
            let line = format!("Me ({}:{:02}): ", i / 60, i % 60);
            assert_eq!(
                answered.iter().filter(|p| p.contains(&line)).count(),
                1,
                "each line is in one answered part: {line}"
            );
        }
        let n = answered.len();
        assert!(last.contains(&format!("Part {n} of {n}:")), "{last}");
        assert!(!last.contains(&format!("Part {} of", n + 1)), "{last}");
    }

    // spec: summary R3
    #[test]
    fn a_run_whose_notes_are_already_too_long_for_the_last_request_sends_no_more_parts() {
        // Four parts of the custom engine's 19,200 characters, each answered with 13,000: two make more than its 24,000.
        let answer: &'static str = Box::leak("n".repeat(13_000).into_boxed_str());
        let (url, sent) = engine_answering(answer);
        let general = Kind::Summary("general".into())
            .instructions(|_| None)
            .unwrap();
        let text = run(
            &local(&url),
            None,
            &note(700, &"word ".repeat(19)),
            &MeetingFile::default(),
            None,
            &general,
            None,
            &AtomicBool::new(false),
        );
        assert_eq!(text.map_err(|(code, _)| code), Err("tooLong"));
        assert_eq!(
            sent.try_iter().count(),
            2,
            "no part after the notes passed the limit"
        );
    }

    // spec: summary R3 R14
    #[test]
    fn a_cancel_while_a_part_is_asked_wins_over_notes_that_got_too_long() {
        let cancel = std::sync::Arc::new(AtomicBool::new(false));
        let answer: &'static str = Box::leak("n".repeat(25_000).into_boxed_str());
        let (url, _sent) = engine_with(answer, usize::MAX, {
            let cancel = std::sync::Arc::clone(&cancel);
            move || cancel.store(true, std::sync::atomic::Ordering::SeqCst)
        });
        let general = Kind::Summary("general".into())
            .instructions(|_| None)
            .unwrap();
        let text = run(
            &local(&url),
            None,
            &note(700, &"word ".repeat(19)),
            &MeetingFile::default(),
            None,
            &general,
            None,
            &cancel,
        );
        assert_eq!(text.map_err(|(code, _)| code), Err("cancelled"));
    }

    // spec: summary R3 R6
    #[test]
    fn a_part_of_one_line_whose_notes_the_engine_cut_ends_the_run_as_cut() {
        let (url, _sent) = engine_cutting("notes", 12_000);
        let general = Kind::Summary("general".into())
            .instructions(|_| None)
            .unwrap();
        let text = run(
            &local(&url),
            None,
            &note(1, &"word ".repeat(6_000)),
            &MeetingFile::default(),
            None,
            &general,
            None,
            &AtomicBool::new(false),
        );
        assert_eq!(text.map_err(|(code, _)| code), Err("cut"));
    }

    // spec: summary R14
    // spec: summary R14 R28
    #[test]
    fn a_request_that_failed_after_its_runs_cancel_was_cancelled_and_one_without_failed() {
        let failed: Result<String, (&'static str, String)> = Err(("network", "gone".into()));
        assert_eq!(
            super::asked(&AtomicBool::new(true), failed.clone()).map_err(|(code, _)| code),
            Err("cancelled")
        );
        assert_eq!(
            super::asked(&AtomicBool::new(false), failed).map_err(|(code, _)| code),
            Err("network")
        );
        assert_eq!(
            super::asked(&AtomicBool::new(true), Ok("x".into())),
            Ok("x".to_string())
        );
    }

    #[test]
    fn a_cancelled_run_sends_nothing_more_and_saves_nothing() {
        let (url, sent) = engine_answering("notes");
        let general = Kind::Summary("general".into())
            .instructions(|_| None)
            .unwrap();
        let text = run(
            &local(&url),
            None,
            &note(300, &"word ".repeat(19)),
            &MeetingFile::default(),
            None,
            &general,
            None,
            &AtomicBool::new(true),
        );
        assert_eq!(text.map_err(|(code, _)| code), Err("cancelled"));
        assert!(sent.try_recv().is_err(), "no request");
    }

    // spec: summary R15
    #[test]
    fn a_follow_up_carries_the_notes_summary() {
        let (url, sent) = engine_answering("- [ ] Me: send the build");
        let actions = Kind::FollowUp("actions".into())
            .instructions(|_| None)
            .unwrap();
        let text = run(
            &local(&url),
            None,
            &note(1, "Send it."),
            &MeetingFile::default(),
            Some("Ship on Friday."),
            &actions,
            None,
            &AtomicBool::new(false),
        );
        assert_eq!(text, Ok("- [ ] Me: send the build".to_string()));
        assert!(sent.recv().unwrap().contains("Summary:\nShip on Friday."));
    }

    // spec: summary R1 R15
    #[test]
    fn only_a_follow_up_carries_the_saved_summary() {
        let saved = || Some("Ship on Friday.".to_string());
        assert_eq!(carried(&Kind::FollowUp("email".into()), saved()), saved());
        assert_eq!(carried(&Kind::Summary("general".into()), saved()), None);
    }

    // spec: summary R14
    #[test]
    fn a_cancel_taken_before_the_commit_wins_and_one_after_it_changes_nothing() {
        use std::sync::Arc;
        use std::sync::atomic::Ordering;
        let start = |id: &str| {
            let cancel = Arc::new(AtomicBool::new(false));
            RUNS.lock().unwrap().insert(
                id.into(),
                Run {
                    kind: "summary".into(),
                    cancel: Arc::clone(&cancel),
                    committing: false,
                    auto: false,
                    stopped: None,
                    on_this_pc: None,
                },
            );
            cancel
        };
        // Cancelled while it waited: it may not save.
        start("test-cancel-first");
        super::cancel_run("test-cancel-first");
        assert!(!may_commit("test-cancel-first"));
        // Committing first: a later Cancel is too late and is not taken.
        let cancel = start("test-commit-first");
        assert!(may_commit("test-commit-first"));
        super::cancel_run("test-commit-first");
        assert!(!cancel.load(Ordering::SeqCst));
        // A run that is gone may not save.
        assert!(!may_commit("test-no-run"));
        RUNS.lock().unwrap().remove("test-cancel-first");
        RUNS.lock().unwrap().remove("test-commit-first");
    }

    // spec: note R17, summary R24
    #[test]
    fn a_note_moves_away_only_while_no_run_of_it_goes_on_but_its_own_automatic_run() {
        let run = |auto: bool, committing: bool| Run {
            kind: "summary".into(),
            cancel: Default::default(),
            committing,
            auto,
            stopped: None,
            on_this_pc: None,
        };
        RUNS.lock()
            .unwrap()
            .insert("test-trash-running".into(), run(false, false));
        assert_eq!(super::unless_running("test-trash-running", || 1), None);
        // R24: the move stops an automatic run instead, unless it is saving its answer already.
        RUNS.lock()
            .unwrap()
            .insert("test-trash-running".into(), run(true, false));
        assert_eq!(super::unless_running("test-trash-running", || 1), Some(1));
        let cancelled = RUNS.lock().unwrap()["test-trash-running"]
            .cancel
            .load(std::sync::atomic::Ordering::SeqCst);
        assert!(cancelled, "the automatic run was stopped");
        RUNS.lock()
            .unwrap()
            .insert("test-trash-running".into(), run(true, true));
        assert_eq!(super::unless_running("test-trash-running", || 1), None);
        // A Ready stops an automatic run (R24), never a run the user started.
        RUNS.lock()
            .unwrap()
            .insert("test-trash-running".into(), run(false, false));
        assert!(!super::cancel_auto(
            "test-trash-running",
            super::Stop::Ready
        ));
        assert!(
            !RUNS.lock().unwrap()["test-trash-running"]
                .cancel
                .load(std::sync::atomic::Ordering::SeqCst)
        );
        RUNS.lock().unwrap().remove("test-trash-running");
        // While the move runs, the runs are held, so no run is admitted until it is done.
        assert_eq!(
            super::unless_running("test-trash-idle", || RUNS.try_lock().is_err()),
            Some(true)
        );
    }

    // spec: summary R14
    #[test]
    fn an_answer_is_saved_only_while_the_note_is_still_as_it_was_read() {
        let before = note(2, "Let's ship.");
        assert!(unchanged(&before, Some(&before.clone())));
        let mut retranscribed = before.clone();
        retranscribed.lines[0].text = "Let us ship.".into();
        assert!(!unchanged(&before, Some(&retranscribed)));
        let mut typed = before.clone();
        typed.my_notes.push_str(" and Monday");
        assert!(!unchanged(&before, Some(&typed)));
        let mut processing = before.clone();
        processing.status = NoteStatus::Processing;
        assert!(!unchanged(&before, Some(&processing)));
        // spec: note R19: the request names each line's speaker
        let mut renamed = before.clone();
        renamed.speakers[0].name = "Ana Ruiz".into();
        assert!(!unchanged(&before, Some(&renamed)));
        assert!(!unchanged(&before, None), "a deleted note");
    }

    // spec: summary R14 R15 R23
    #[test]
    fn a_run_takes_only_a_template_or_follow_up_the_config_names() {
        let none = |_: &str| None;
        assert!(Kind::Summary("general".into()).instructions(none).is_ok());
        assert!(Kind::FollowUp("email".into()).instructions(none).is_ok());
        // R23: the speakers follow-up is a follow-up, never a template.
        assert!(Kind::FollowUp("speakers".into()).instructions(none).is_ok());
        assert!(Kind::Summary("speakers".into()).instructions(none).is_err());
        assert!(Kind::Summary("email".into()).instructions(none).is_err());
        assert!(Kind::FollowUp("general".into()).instructions(none).is_err());
        // R19: a summary may take the user's own template; a follow-up never does.
        let own = |id: &str| (id == "custom-1").then(|| "Ask: budget?".to_string());
        assert_eq!(
            Kind::Summary("custom-1".into())
                .instructions(own)
                .unwrap()
                .text,
            "Ask: budget?"
        );
        assert!(Kind::Summary("custom-2".into()).instructions(own).is_err());
        assert!(Kind::FollowUp("custom-1".into()).instructions(own).is_err());
        assert_eq!(Kind::Summary("standup".into()).name(), "summary");
        assert_eq!(Kind::FollowUp("actions".into()).name(), "actions");
        assert!(CONFIG.part_share > 0.0 && CONFIG.part_share < 1.0);
    }

    // spec: summary R25 R27
    #[test]
    fn a_settings_or_key_change_while_the_summary_is_saved_stops_the_title_after_it() {
        use std::sync::Arc;
        use std::sync::atomic::Ordering;
        // `cancel_autos` stops every automatic run there is: the tests that run them wait their turn.
        let _serial = crate::summary_auto::testing::serial();
        let id = "test-pending-cancel";
        let cancel = Arc::new(AtomicBool::new(false));
        RUNS.lock().unwrap().insert(
            id.into(),
            Run {
                kind: "summary".into(),
                cancel: Arc::clone(&cancel),
                committing: true,
                auto: true,
                stopped: None,
                on_this_pc: None,
            },
        );
        // A key saved, an address saved or the switch turned off while the summary is being saved: too late for it.
        super::cancel_autos();
        assert!(!cancel.load(Ordering::SeqCst), "the summary is still saved");
        // Its title, after it, is stopped.
        super::reopen(id);
        assert!(cancel.load(Ordering::SeqCst), "the title is not asked for");
        // A user's own Cancel while it saves is too late for the title as well, as R14 says of the run.
        let quiet = Arc::new(AtomicBool::new(false));
        RUNS.lock().unwrap().insert(
            id.into(),
            Run {
                kind: "summary".into(),
                cancel: Arc::clone(&quiet),
                committing: true,
                auto: true,
                stopped: None,
                on_this_pc: None,
            },
        );
        super::cancel_run(id);
        super::reopen(id);
        assert!(!quiet.load(Ordering::SeqCst));
        RUNS.lock().unwrap().remove(id);
    }

    // spec: summary R24 R27
    #[test]
    fn a_click_while_the_title_is_asked_for_is_refused_as_running_and_the_title_lands() {
        use crate::summary_auto::testing::{app, fake, idle, ready, serial, title};
        let _serial = serial();
        let engine = fake("Release planning");
        *engine.hold.lock().unwrap() = Some("title");
        let (host, ids, root) = app(
            "click-in-title",
            &engine.url,
            &[("Call · 11-25 10:01", "2026-11-25 10:01", 1)],
        );
        ready(&host, &ids[0]);
        engine.next(); // the summary
        engine.next(); // the title request, which waits
        assert_eq!(
            super::start(
                &host,
                ids[0].clone(),
                Kind::FollowUp("actions".into()),
                None,
                shown(&host),
            ),
            Err(crate::strings::s::summary_error_running()),
            "the note's run goes on until its title is written"
        );
        engine.release.send(()).unwrap();
        idle();
        assert_eq!(title(&host, &ids[0]), "Release planning");
        assert!(
            !RUNS.lock().unwrap().contains_key(&ids[0]),
            "the slot is free"
        );
        drop(host);
        let _ = std::fs::remove_dir_all(&root);
    }

    /// A click with the engine chosen now as the page shows it.
    fn shown(host: &impl super::Host) -> super::By {
        let settings = host.notes_state().settings.lock().unwrap().clone();
        let chosen = settings.summary_engine.clone().unwrap();
        super::By::Click(
            crate::summary::engine(&settings, &chosen)
                .unwrap()
                .endpoint(),
        )
    }

    // spec: summary R14
    #[test]
    fn a_click_sends_nothing_once_the_engine_the_page_named_changed() {
        use crate::summary_auto::testing::{app, fake, saved, serial};
        let _serial = serial();
        let (named, chosen) = (fake("Release planning"), fake("Release planning"));
        let (host, ids, root) = app(
            "click-engine-changed",
            &named.url,
            &[("Call · 11-25 10:01", "2026-11-25 10:01", 1)],
        );
        let click = shown(&host);
        // Another address saved while the click waited for the note's saves.
        crate::summary::edit_engine(&host, "custom", &chosen.url, "model").unwrap();
        assert_eq!(
            super::start(
                &host,
                ids[0].clone(),
                Kind::Summary("general".into()),
                None,
                click
            ),
            Err(crate::strings::s::summary_error_engine_changed())
        );
        assert!(!RUNS.lock().unwrap().contains_key(&ids[0]));
        assert_eq!(chosen.sent.try_iter().count(), 0);
        assert_eq!(named.sent.try_iter().count(), 0);
        assert_eq!(saved(&host, &ids[0]), None);
        drop(host);
        let _ = std::fs::remove_dir_all(&root);
    }

    /// Waits until the note's run, a click's included, has ended.
    fn run_ended(id: &str) {
        let deadline = std::time::Instant::now() + std::time::Duration::from_secs(30);
        while RUNS.lock().unwrap().contains_key(id) {
            assert!(std::time::Instant::now() < deadline, "the run never ended");
            std::thread::sleep(std::time::Duration::from_millis(20));
        }
    }

    // spec: summary R27
    #[test]
    fn a_summary_written_on_a_click_names_the_call_again_while_its_title_is_delias() {
        use super::Host;
        use crate::summary_auto::testing::{SUMMARY, app, fake, serial, title};
        use delia_store::title_file::TitleFile;
        let _serial = serial();
        let engine = fake("Release planning");
        // Delia's own title; one Delia wrote from an earlier summary; one the user typed; and one Delia wrote that
        // the user typed over since.
        let (host, ids, root) = app(
            "rewrite-title",
            &engine.url,
            &[
                ("Call · 11-25 10:01", "2026-11-25 10:01", 1),
                ("주간 회의", "2026-11-25 11:00", 1),
                ("Budget review", "2026-11-25 12:00", 1),
                ("Budget, again", "2026-11-25 13:00", 1),
            ],
        );
        let store = host.notes_state().notes.store();
        let delias = |title: &str| TitleFile {
            title: title.into(),
        };
        store.save_title(&ids[1], &delias("주간 회의")).unwrap();
        store.save_title(&ids[3], &delias("Weekly sync")).unwrap();
        for (i, id) in ids.iter().enumerate() {
            let language = (i == 1).then(|| "en".to_string());
            super::start(
                &host,
                id.clone(),
                Kind::Summary("general".into()),
                language,
                shown(&host),
            )
            .unwrap();
            run_ended(id);
        }
        assert_eq!(
            title(&host, &ids[0]),
            "Release planning",
            "Delia's own title"
        );
        assert_eq!(
            title(&host, &ids[1]),
            "Release planning",
            "the one Delia wrote"
        );
        assert_eq!(
            title(&host, &ids[2]),
            "Budget review",
            "a typed title stays"
        );
        assert_eq!(
            title(&host, &ids[3]),
            "Budget, again",
            "a title typed over Delia's stays"
        );
        assert_eq!(
            store.read_title(&ids[1]).unwrap(),
            Some(delias("Release planning")),
            "the title Delia wrote is kept as hers"
        );
        assert_eq!(
            store.read_title(&ids[0]).unwrap(),
            Some(delias("Release planning"))
        );
        assert_eq!(store.read_title(&ids[2]).unwrap(), None);
        let requests: Vec<(String, String)> = engine.sent.try_iter().collect();
        let titles: Vec<&(String, String)> = requests
            .iter()
            .filter(|(system, _)| system.starts_with("You name meetings"))
            .collect();
        assert_eq!(titles.len(), 2, "{requests:?}");
        assert!(
            titles.iter().all(|(_, user)| user == SUMMARY),
            "the title request carries the saved summary only"
        );
        drop(host);
        let _ = std::fs::remove_dir_all(&root);
    }

    // spec: summary R27
    #[test]
    fn name_the_call_writes_a_title_on_a_click_whatever_the_title_and_keeps_it_as_delias() {
        use super::Host;
        use crate::summary_auto::testing::{SUMMARY, app, fake, serial, title};
        use delia_store::summary_file::{Summary, SummaryFile};
        use delia_store::title_file::TitleFile;
        let _serial = serial();
        let engine = fake("Release planning");
        let (host, ids, root) = app(
            "name-the-call",
            &engine.url,
            &[
                ("Budget review", "2026-11-25 10:01", 1),
                ("Call · 11-25 11:00", "2026-11-25 11:00", 1),
            ],
        );
        let store = host.notes_state().notes.store();
        let written = SummaryFile {
            summary: Some(Summary {
                text: SUMMARY.into(),
                template: "general".into(),
                preset: "custom".into(),
                model: "local".into(),
                created_ms: 1,
            }),
            ..SummaryFile::default()
        };
        store.save_summary(&ids[0], &written).unwrap();
        super::start_title(&host, ids[0].clone()).unwrap();
        run_ended(&ids[0]);
        assert_eq!(
            title(&host, &ids[0]),
            "Release planning",
            "a click names a typed title too"
        );
        assert_eq!(
            store.read_title(&ids[0]).unwrap(),
            Some(TitleFile {
                title: "Release planning".into()
            })
        );
        let (system, user) = engine.next();
        assert!(system.starts_with("You name meetings"), "{system}");
        assert_eq!(user, SUMMARY, "the saved summary only");
        assert_eq!(
            super::start_title(&host, ids[1].clone()),
            Err(crate::strings::s::notes_error_changed()),
            "a note with no summary has nothing to name it from"
        );
        assert!(engine.sent.try_recv().is_err(), "and sends nothing");
        drop(host);
        let _ = std::fs::remove_dir_all(&root);
    }

    /// Name the call on a note titled Budget review, its request held by the engine while `meanwhile` runs; then the
    /// answer, with `status`, comes. The title after it, and why nothing was written, if anything says so.
    fn named_after(
        name: &str,
        status: u16,
        meanwhile: impl FnOnce(&crate::summary_auto::testing::TestHost, &str),
    ) -> (String, Option<String>) {
        use super::Host;
        use crate::summary_auto::testing::{SUMMARY, app, fake, serial, title};
        use delia_store::summary_file::{Summary, SummaryFile};
        let _serial = serial();
        let engine = fake("Release planning");
        *engine.hold.lock().unwrap() = Some("title");
        let (host, ids, root) = app(
            name,
            &engine.url,
            &[("Budget review", "2026-11-25 10:01", 1)],
        );
        let written = SummaryFile {
            summary: Some(Summary {
                text: SUMMARY.into(),
                template: "general".into(),
                preset: "custom".into(),
                model: "local".into(),
                created_ms: 1,
            }),
            ..SummaryFile::default()
        };
        let store = host.notes_state().notes.store();
        store.save_summary(&ids[0], &written).unwrap();
        super::start_title(&host, ids[0].clone()).unwrap();
        engine.next(); // the title request, which waits
        meanwhile(&host, &ids[0]);
        *engine.status.lock().unwrap() = status;
        engine.release.send(()).unwrap();
        run_ended(&ids[0]);
        let after = (
            title(&host, &ids[0]),
            super::FAILED.lock().unwrap().remove(&ids[0]),
        );
        drop(host);
        let _ = std::fs::remove_dir_all(&root);
        after
    }

    // spec: summary R27
    #[test]
    fn a_title_asked_for_on_a_click_is_dropped_when_the_engine_changed_meanwhile() {
        use super::Host;
        let after = named_after("title-engine-changed", 200, |host, _| {
            let state = host.notes_state();
            state.settings.lock().unwrap().summary_engine = Some("ollama".into());
        });
        assert_eq!(after, ("Budget review".to_string(), None));
    }

    // spec: summary R14 R27
    #[test]
    fn a_title_request_that_fails_after_its_cancel_was_cancelled_and_one_without_failed() {
        let after = named_after("title-cancelled", 500, |_, id| {
            super::cancel_run(id);
        });
        assert_eq!(after, ("Budget review".to_string(), None));
        let (title, why) = named_after("title-failed", 500, |_, _| {});
        assert_eq!(title, "Budget review");
        assert!(why.is_some(), "a failure with no Cancel says why");
    }

    // spec: summary R24
    #[test]
    fn an_automatic_summary_never_replaces_one_saved_meanwhile() {
        use super::Host;
        use crate::summary_auto::testing::{app, serial};
        use delia_store::summary_file::{Loaded, Summary, SummaryFile};
        let _serial = serial();
        let (host, ids, root) = app(
            "saved-meanwhile",
            "http://127.0.0.1:9",
            &[("Call · 11-25 10:01", "2026-11-25 10:01", 1)],
        );
        let state = host.notes_state();
        let engine = engine(&state.settings.lock().unwrap(), "custom").unwrap();
        let general = Kind::Summary("general".into());
        // A summary the user wrote while the automatic run waited for its answer.
        let mine = SummaryFile {
            summary: Some(Summary {
                text: "Mine.".into(),
                template: "standup".into(),
                preset: "custom".into(),
                model: "local".into(),
                created_ms: 1,
            }),
            ..SummaryFile::default()
        };
        state.notes.store().save_summary(&ids[0], &mine).unwrap();
        assert_eq!(
            super::save(state, &ids[0], &general, &engine, "Automatic.".into(), true),
            Ok(false)
        );
        let text =
            |state: &crate::notes::NotesState| match state.notes.store().load_summary(&ids[0]) {
                Ok(Loaded::File(file)) => file.summary.map(|s| s.text),
                _ => None,
            };
        assert_eq!(text(state).as_deref(), Some("Mine."));
        // A click's run replaces it, as R14 says.
        assert_eq!(
            super::save(
                state,
                &ids[0],
                &general,
                &engine,
                "Rewritten.".into(),
                false
            ),
            Ok(true)
        );
        assert_eq!(text(state).as_deref(), Some("Rewritten."));
        drop(host);
        let _ = std::fs::remove_dir_all(&root);
    }

    // spec: summary R18
    #[test]
    fn a_tick_rewrites_only_the_answer_the_page_showed() {
        use delia_store::notes::NoteStore;
        use delia_store::summary_file::{Answer, Loaded, Summary, SummaryFile};
        let root = std::env::temp_dir().join(format!("delia-tick-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&root);
        let store = NoteStore::at(root.clone()).unwrap();
        let id = store.create(1_763_380_000_000).unwrap();
        let mut file = SummaryFile {
            summary: Some(Summary {
                text: "## Action items\n- [ ] Me: send it\n- [ ] Anna: book it".into(),
                template: "general".into(),
                preset: "custom".into(),
                model: "local".into(),
                created_ms: 7,
            }),
            ..SummaryFile::default()
        };
        let actions = Answer {
            text: "- [ ] Me: send it".into(),
            preset: "custom".into(),
            model: "local".into(),
            created_ms: 8,
        };
        file.follow_ups.insert("actions".into(), actions);
        store.save_summary(&id, &file).unwrap();
        let saved = |store: &NoteStore| match store.load_summary(&id).unwrap() {
            Loaded::File(file) => file,
            other => panic!("{other:?}"),
        };

        tick_saved(&store, &id, "summary", 7, 1, true).unwrap();
        let after = saved(&store);
        assert_eq!(
            after.summary.as_ref().unwrap().text,
            "## Action items\n- [ ] Me: send it\n- [x] Anna: book it"
        );
        assert_eq!(
            after.summary.as_ref().unwrap().created_ms,
            7,
            "a tick is no new answer"
        );
        assert_eq!(after.follow_ups["actions"].text, "- [ ] Me: send it");

        tick_saved(&store, &id, "actions", 8, 0, true).unwrap();
        assert_eq!(
            saved(&store).follow_ups["actions"].text,
            "- [x] Me: send it"
        );

        let before = std::fs::read(root.join(&id).join("summary.json")).unwrap();
        for (answer, created_ms, index) in [("summary", 6, 0), ("actions", 8, 1), ("email", 8, 0)] {
            assert!(
                tick_saved(&store, &id, answer, created_ms, index, false).is_err(),
                "{answer} {created_ms} {index}: an answer written again, a task not there, an answer not there"
            );
        }
        assert_eq!(
            std::fs::read(root.join(&id).join("summary.json")).unwrap(),
            before,
            "a refused tick changes nothing"
        );
        let _ = std::fs::remove_dir_all(&root);
    }

    // spec: summary R14
    #[test]
    fn an_answer_is_kept_only_while_the_people_and_agenda_are_those_it_was_asked_with() {
        use super::meeting_unchanged;
        use delia_store::notes::NoteStore;
        let root = std::env::temp_dir().join(format!("delia-run-meeting-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&root);
        let store = NoteStore::at(root.clone()).unwrap();
        let id = store.create(1_763_380_000_000).unwrap();
        assert!(
            meeting_unchanged(&store, &id, &MeetingFile::default()),
            "no file, none asked with"
        );
        let asked = MeetingFile {
            attendees: vec!["Ana Ruiz".into()],
            agenda: Some("Release".into()),
            event: None,
        };
        store.save_meeting(&id, &asked).unwrap();
        assert!(meeting_unchanged(&store, &id, &asked));
        assert!(
            !meeting_unchanged(&store, &id, &MeetingFile::default()),
            "people added meanwhile"
        );
        let changed = MeetingFile {
            attendees: vec!["Ana Ruiz".into(), "Bob".into()],
            ..asked.clone()
        };
        store.save_meeting(&id, &changed).unwrap();
        assert!(
            !meeting_unchanged(&store, &id, &asked),
            "a person added during the run"
        );
        let _ = std::fs::remove_dir_all(&root);
    }
}
