// Spec: docs/specs/recording.md
// Ported from Coucou windows/src-tauri/src/notes/mod.rs (77cca6f). MIT License, Copyright (c) 2026 Louis Raillé.
//! The Windows `notes` module (design 6.2, 7.3): the recorder started from one click (R22 to R26), the note list in
//! memory as headers (note R15) with every change saved, and the pipeline runner behind them. `Track::start`,
//! `refresh` and `stop` block on a driver, so the monitor and the stop run on their own threads, never the UI thread.

mod engines;
mod power;
mod recorder;
mod runner;

use delia_audio::TrackStatus;
use delia_audio::config as audio_config;
use delia_core::calendar::titled;
use delia_core::clock::Instant;
use delia_core::detection::{Rules, cut_at};
use delia_core::log::log;
use delia_core::note::{
    CaptureWarning, ErrorCode, Line, Note, NoteError, NoteHeader, NoteStatus, SourceInfo,
    SourceKind, Speaker,
};
use delia_core::quiet::QuietClock;
use delia_core::retention::{KeptAudio, sweep_in_order};
use delia_core::speakers::{Merged, merge, unmerge};
use delia_core::text::push_word;
use delia_store::losses_file::LossesFile;
use delia_store::notes::{AudioEntry, NoteStore};
use delia_store::stop_file::{StopFile, StopReason};
use recorder::Recorder;
use std::collections::{HashMap, HashSet};
use std::io;
use std::path::Path;
use std::sync::atomic::{AtomicBool, AtomicU64, Ordering};
use std::sync::mpsc::{self, Sender, SyncSender};
use std::sync::{Arc, Condvar, Mutex, PoisonError, Weak};
use std::thread::JoinHandle;
use std::time::Duration;

pub use engines::{Decoder, Engines, SpeechEngines};
pub use power::{Power, SystemRequired};
pub use runner::Progress;
pub use runner::ProgressStage;

/// The speaker names of a note: `person` holds `{0}` for the number; `others` names the computer's sound in the live
/// transcript (R34). `call` is the title of a note no one named, `{0}` for its local start's `MM-DD HH:MM`, in each
/// language Delia may have given it in (setup R24), which a draft records into with its own name only once the user
/// typed one (note R14).
#[derive(Clone, Debug)]
pub struct Labels {
    pub me: String,
    pub person: String,
    pub others: String,
    pub call: Vec<String>,
    /// Note R19: `me`, `person` and `others` in each language, as a saved note keeps the names of the language Delia
    /// showed then.
    pub names: Vec<[String; 3]>,
}

/// What the recorder reports while it runs: the note, the elapsed time on its timeline, which counts a pause (R36),
/// whether it is paused, whether the user ever paused it, how many live lines the computer's sound gave it (R34), and
/// each source's state; and whether a Resume is opening the devices again, or a Stop was taken and the recording is
/// being saved, its time stopped at the Stop (R36, R40). `seq` orders the reports as they were read under the
/// recorder's lock, so one read before another is never taken after it.
#[derive(Clone, Debug, Default)]
pub struct RecorderStatus {
    pub seq: u64,
    pub recording: Option<String>,
    pub elapsed_ms: u64,
    pub paused: bool,
    pub paused_once: bool,
    pub others_lines: u64,
    pub sources: Vec<TrackStatus>,
    /// Detection R2, R5: where the computer's sound's quiet began and how far the live transcript examined the
    /// recording, as instants, while the live transcript vouches for that quiet.
    pub others_quiet: Option<(Instant, Instant)>,
    pub resuming: bool,
    pub saving: bool,
}

/// Detection R5: what the live transcript found of the computer's sound: its live lines, and its quiet while it vouches
/// for it.
#[derive(Default)]
struct Others {
    lines: AtomicU64,
    quiet: Mutex<Option<Vouched>>,
}

/// Detection R2, R5: the computer's sound's quiet as the live transcript last vouched for it: where it began and how far
/// the recording was examined, in ms on the timeline, with the recording's Pauses and that sound's interruptions then,
/// `None` while its source is gone, so a stop after another of either takes none of it.
#[derive(Clone, Copy, Debug)]
struct Vouched {
    since: u64,
    examined: u64,
    pauses: u32,
    breaks: Option<u64>,
}

/// Detection R2, R5: the computer's sound's quiet as vouched for at `now`, by `clock`, which `seen`, the Pauses and
/// interruptions at the last look, starts again on another of either, as when the source goes or comes back: none then,
/// during a Pause (`view` is none), while the live transcript is more than two stretches behind, or while sound waits to
/// be decoded, which may be speech.
fn vouch(
    clock: &mut QuietClock,
    seen: &mut (u32, Option<u64>),
    view: Option<recorder::OthersView>,
    pauses: u32,
    now: u64,
) -> Option<Vouched> {
    let as_seen = view.filter(|view| {
        std::mem::replace(seen, (pauses, view.breaks)) == (pauses, view.breaks)
            && !behind(view.pending)
    });
    let Some(view) = as_seen else {
        clock.restart(now);
        return None;
    };
    clock.restart(view.lost);
    (!view.audible).then_some(Vouched {
        since: clock.since(),
        examined: view.examined,
        pauses,
        breaks: view.breaks,
    })
}

/// R34: whether `pending` ms of the computer's sound waiting for the live transcript are more than two stretches.
fn behind(pending: u64) -> bool {
    pending > 2 * (audio_config().live.max_seconds * 1000.0) as u64
}

/// Detection R2, R5: where a stop at the let-go `left` cuts the recording from, before `cut_at`'s margin, in ms on the
/// timeline, earlier than it when the let-go was before the recording: the let-go when it waited for no quiet of the
/// computer's sound, else as `quiet_from` has it; none while that sound is no longer quiet, the call going on.
fn quiet_cut(live: &Live, left: Instant, rules: &Rules) -> Option<i64> {
    let origin = live.recorder.origin;
    let left_ms = match left.checked_duration_since(origin) {
        Some(after) => after.as_millis() as i64,
        None => -(origin.duration_since(left).as_millis() as i64),
    };
    if rules.call_end_quiet_ms == 0 || live.others.lines.load(Ordering::Relaxed) == 0 {
        return Some(left_ms);
    }
    let view = live.recorder.others_view()?;
    let vouched = (*live.others.quiet.lock().unwrap())?;
    quiet_from(
        &view,
        vouched,
        live.recorder.pauses,
        left_ms,
        rules.call_end_quiet_ms,
    )
}

/// Detection R2, R5: where a stop at `left_ms` that waited for the computer's sound's quiet cuts the recording from:
/// the later of the let-go and where that quiet began, so speech decoded after the stop was decided is kept, while the
/// live transcript now (`view`) still vouches for the quiet it last vouched for, with no Pause (`pauses` now), no
/// interruption and no audio it never examined since, none of that sound waiting to be decoded, and quiet for
/// `quiet_ms` after that point; none otherwise.
fn quiet_from(
    view: &recorder::OthersView,
    vouched: Vouched,
    pauses: u32,
    left_ms: i64,
    quiet_ms: u64,
) -> Option<i64> {
    let from = left_ms.max(vouched.since as i64);
    (pauses == vouched.pauses
        && view.breaks == vouched.breaks
        && view.lost <= vouched.since
        && !view.audible
        && vouched.examined as i64 - from >= quiet_ms as i64)
        .then_some(from)
}

/// Detection R5: the computer's sound's quiet of the recording, as instants.
fn others_quiet(live: &Live) -> Option<(Instant, Instant)> {
    let origin = live.recorder.origin;
    live.others.quiet.lock().unwrap().map(|quiet| {
        (
            origin + Duration::from_millis(quiet.since),
            origin + Duration::from_millis(quiet.examined),
        )
    })
}

/// The recorder's report of a recording.
/// R36, R40: the recording's time at `at`, as a Stop stops it.
fn elapsed_at(live: &Live, at: Instant) -> u64 {
    at.saturating_duration_since(live.recorder.origin)
        .as_millis() as u64
}

/// R36, R40: the next report's place in the order, taken under the recorder's lock.
fn next_seq() -> u64 {
    static SEQ: AtomicU64 = AtomicU64::new(1);
    SEQ.fetch_add(1, Ordering::Relaxed)
}

/// The recording's report, read under the recorder's lock.
fn status_of(live: &Live) -> RecorderStatus {
    RecorderStatus {
        seq: next_seq(),
        recording: Some(live.recorder.id.clone()),
        elapsed_ms: live.recorder.elapsed_ms(),
        paused: live.recorder.paused(),
        paused_once: live.recorder.paused_once,
        others_lines: live.others.lines.load(Ordering::Relaxed),
        sources: live.recorder.shown_statuses(),
        resuming: live.resuming,
        saving: false,
        others_quiet: others_quiet(live),
    }
}

/// What the app is told: a note changed on disk, the runner moved, the recorder reported, or a note records or waits
/// while the engine is not installed, whose download then goes first (R30, setup R17).
pub enum NotesEvent {
    Changed(String),
    /// R34: this live line joined the note being recorded; the first one, with the note's speakers, is `Changed`.
    Line(String, Line),
    /// A run saved the note as ready (collections R3).
    Ready(String),
    Progress(Progress),
    Recorder(RecorderStatus),
    NeedsEngine,
    /// Recording R34: the recording of this note has been quiet for `quietStopMinutes`, as its live transcript found it,
    /// as its token says.
    Quiet(String, QuietToken),
}

/// Recording R34: what a quiet stop was judged on, which must hold still as it stops: the Pauses, the interruptions,
/// the stretches taken to decode and where the latest audio never examined ended.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct QuietToken {
    pub pauses: u32,
    pub interruptions: u64,
    pub takes: u64,
    pub lost: u64,
}

/// Why a recording did not start (R25). A missing engine is never one (R30).
#[derive(Debug, PartialEq, Eq)]
pub enum StartError {
    AlreadyRecording,
    NoAudio,
    Io(String),
}

/// Detection R5: what a stop at a call's end did.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum CallEndStop {
    Stopped,
    /// The recording is another note's, paused, or for an inferred stop ever paused: it stays as it is.
    Refused,
    /// Detection R2: the computer's sound is no longer quiet so long after the cut: the call goes on.
    Sounding,
}

/// Detection R5's continuation: the new note that took the recording over, or none, as the slot no longer held that
/// recording unpaused.
#[derive(Debug, PartialEq, Eq)]
pub enum HandOver {
    Started(String),
    Refused,
}

/// What a recording's watch and live threads take once it is in the slot.
struct Workers {
    wake_rx: mpsc::Receiver<()>,
    live_wake_rx: mpsc::Receiver<()>,
    others: Arc<Others>,
}

/// Why a note action was refused; the app words it.
#[derive(Debug, PartialEq, Eq)]
pub enum ActionError {
    /// No note has that id.
    NoNote,
    /// Stop, Pause or Resume, with no recording running.
    NotRecording,
    /// R36: Resume opened neither source; the recording stays paused.
    NoAudio,
    /// The note is no longer in the state the action needs: Retry needs a failed note, Re-transcribe a ready note
    /// with its audio.
    Changed,
    /// R32: the engine is not installed.
    ModelMissing,
    /// The note could not be saved and stays as it was; what Windows said, or empty.
    SaveFailed(String),
}

/// What the notes open with, from the user's settings: the audio budget (R31), the vocabulary in place before the
/// launch's first run (vocabulary R3) and the calls' copies (R47).
pub struct Opening {
    pub retention_bytes: u64,
    pub vocabulary: Vec<(String, String)>,
    pub copies: Copies,
}

/// R47: asked with a note's id and its title whether its call's copy is owed.
pub type OweCopy = Arc<dyn Fn(&str, &str) -> bool + Send + Sync>;

/// R47: each recorded call's copy into the folder the user chose. `owe` is asked, with the note's id and its title
/// then, before a recording's note is saved complete, by Stop or by launch recovery, whether its copy is owed; `held`
/// names the notes whose copy is still owed at launch. While a copy is owed, its note's audio is held from every sweep.
#[derive(Clone)]
pub struct Copies {
    pub held: Vec<String>,
    pub owe: OweCopy,
}

impl Default for Copies {
    fn default() -> Copies {
        Copies {
            held: Vec::new(),
            owe: Arc::new(|_, _| false),
        }
    }
}

/// Note R17: why a note was not moved to the Recycle Bin.
#[derive(Debug)]
pub enum TrashError {
    /// No note has that id.
    NoNote,
    /// The note records, or a recording is starting.
    Recording,
    /// The note is being transcribed, or waits for a run.
    Writing,
    /// The move failed and nothing was deleted; what Windows said.
    Failed(io::Error),
}

/// One open recording, its watch thread and its live transcript thread (R34), and the power request that keeps the
/// PC awake until it ends (R38).
struct Live {
    recorder: Recorder,
    wake: SyncSender<()>,
    monitor: Option<JoinHandle<()>>,
    live_wake: SyncSender<()>,
    live: Option<JoinHandle<()>>,
    /// What the live transcript found of the computer's sound: its lines, which the live thread counts, and its quiet
    /// (detection R2, R5).
    others: Arc<Others>,
    /// R36, R40: a Resume is opening the devices again, from its look at the recorder to its end, so every report read
    /// meanwhile says so.
    resuming: bool,
    _awake: Box<dyn Send>,
}

/// How a recording opens its sources into its note's folder: `Recorder::start`, or a test's stand-in with no device.
type Open = fn(&NoteStore, &str) -> std::io::Result<Recorder>;

/// The note a start saved before its devices open (R25): a new note, or the draft it records into as the draft was,
/// with the title the start gave it (note R14).
enum Begun {
    New(Note),
    Draft(Note, String),
}

impl Begun {
    fn id(&self) -> &str {
        match self {
            Begun::New(note) | Begun::Draft(note, _) => &note.id,
        }
    }
}

/// One note of the list (note R15): its header, and the whole note only while the recorder or the runner works on it
/// (recording or processing), or while its last save failed, as memory then holds what its file does not. Any other
/// note is read from its file when it is asked for.
struct Held {
    header: NoteHeader,
    whole: Option<Note>,
}

impl Held {
    /// The note as a save left it; `saved` says whether the save succeeded.
    fn new(note: Note, saved: bool) -> Held {
        let keep = !saved || matches!(note.status, NoteStatus::Recording | NoteStatus::Processing);
        Held {
            header: note.header(),
            whole: keep.then_some(note),
        }
    }
}

/// Everything the threads share. Lock order: `notes` before `recorder`, never the other way.
struct Inner {
    /// Recording R34: every stretch the live transcript took to decode, so a quiet stop it overtook is none.
    live_takes: AtomicU64,
    store: NoteStore,
    engines: Arc<dyn Engines>,
    power: Arc<dyn Power>,
    open: Open,
    /// The names Delia gives speakers and an unnamed note, in the language it shows (setup R24).
    labels: Mutex<Labels>,
    /// R31: the most kept audio of finished notes, in bytes.
    /// R31: the audio budget and the days a ready note's audio is kept, if the user set them.
    retention: Mutex<(u64, Option<u32>)>,
    /// Vocabulary R3: each word or phrase as heard, and as the user writes it.
    vocabulary: Mutex<Vec<(String, String)>>,
    emit: Arc<dyn Fn(NotesEvent) + Send + Sync>,
    /// Every note, newest first (note R7). A note that is not held whole is read from its file under this lock, so no
    /// save lands between the read and a change.
    notes: Mutex<Vec<Held>>,
    /// How many note files could not be opened at launch.
    unreadable: usize,
    recorder: Mutex<Option<Live>>,
    /// R47: the notes whose audio no sweep takes, as their copy is owed.
    held: Mutex<HashSet<String>>,
    /// R47: whether a recording's copy is owed, asked before its note is saved complete.
    owe_copy: OweCopy,
    /// R36, R40: the recording whose Stop was taken while it is saved, as the controls show it; taken under the
    /// recorder's lock, never the other way round.
    saving: Mutex<Option<RecorderStatus>>,
    /// R22: how many recordings were taken out of the recorder's slot and are not saved yet, with `ended` told as one is.
    ending: Mutex<usize>,
    ended: Condvar,
    starting: AtomicBool,
    jobs: Sender<runner::Job>,
    /// The ids of the jobs queued or running, one per job, with `idle` to wait for none.
    busy: Mutex<Vec<String>>,
    idle: Condvar,
    last_progress: Mutex<Option<Progress>>,
    /// Note R19: each note's last merge of two speakers, with the name it gave, for its Undo. Memory only.
    merged: Mutex<HashMap<String, (Merged, String)>>,
    /// Counts watch threads, so each gets its own name.
    monitors: AtomicU64,
    /// The engine's decoder, shared by the runner and the live transcript while either holds it, so a recording made
    /// while another note is processing never loads the model twice.
    decoder: Mutex<Option<Weak<dyn Decoder>>>,
    /// R30: the notes waiting for the engine, in the order they began to wait. Memory only: at launch R22 runs each
    /// again, and it waits again while the engine is missing.
    waiting: Mutex<Vec<String>>,
    /// R45: whether a call is on, as the app says, with `call_over` to wait for its end.
    call: Mutex<bool>,
    call_over: Condvar,
}

/// `Inner::ending`: one recording taken out of the slot, until it drops.
struct Ending(Arc<Inner>);

impl Drop for Ending {
    fn drop(&mut self) {
        *self.0.ending.lock().unwrap_or_else(PoisonError::into_inner) -= 1;
        self.0.ended.notify_all();
    }
}

impl Inner {
    /// R36, R40: a Stop takes `live` out of the slot at `asked`: from then until its note is saved, the controls say it
    /// is saving. Called under the recorder's lock, in the same step as the take, so a recording a continuation ended
    /// meanwhile, never taken this way, cannot say it in its place.
    fn saving_from(self: &Arc<Self>, live: &Live, asked: Instant) -> Ending {
        *self.saving.lock().unwrap() = Some(RecorderStatus {
            saving: true,
            resuming: false,
            elapsed_ms: elapsed_at(live, asked),
            ..status_of(live)
        });
        self.ending()
    }

    /// R22: a recording taken out of the slot, called under its lock, is ending until the answer drops.
    fn ending(self: &Arc<Self>) -> Ending {
        *self.ending.lock().unwrap() += 1;
        Ending(Arc::clone(self))
    }

    /// The names as they are now; a copy, so no other lock is ever taken under this one.
    fn labels(&self) -> Labels {
        self.labels.lock().unwrap().clone()
    }

    /// R30: whether the engine is installed; when it is not, the note waits for it, still processing and with its
    /// audio. The check and the wait share the lock `Notes::engines_changed` takes, so an engine that lands between
    /// the two still runs the note.
    fn engine_or_wait(&self, id: &str) -> bool {
        let mut waiting = self.waiting.lock().unwrap();
        if self.engines.installed() {
            return true;
        }
        if !waiting.iter().any(|waiting| waiting == id) {
            waiting.push(id.to_string());
        }
        drop(waiting);
        (self.emit)(NotesEvent::Changed(id.to_string()));
        (self.emit)(NotesEvent::NeedsEngine);
        false
    }

    /// The whole note (note R15); a file that can't be read is logged and gives none.
    fn note(&self, id: &str) -> Option<Note> {
        let notes = self.notes.lock().unwrap();
        let held = notes.iter().find(|n| n.header.id == id)?;
        self.whole(held)
            .inspect_err(|e| log("could not read a note", &[("error", e)]))
            .ok()
    }

    /// The note held, copied, else the note its file holds.
    fn whole(&self, held: &Held) -> std::io::Result<Note> {
        match &held.whole {
            Some(note) => Ok(note.clone()),
            None => self.store.load(&held.header.id),
        }
    }

    fn status(&self, id: &str) -> Option<NoteStatus> {
        let notes = self.notes.lock().unwrap();
        notes
            .iter()
            .find(|n| n.header.id == id)
            .map(|n| n.header.status)
    }

    /// Every note's header, newest first.
    fn headers(&self) -> Vec<NoteHeader> {
        let notes = self.notes.lock().unwrap();
        notes.iter().map(|n| n.header.clone()).collect()
    }

    /// Changes the note under the list lock, so two writers never undo each other's fields, then saves it and
    /// tells the app. `change` answers whether it changed anything; nothing is saved when it did not. A failed save
    /// is logged and memory keeps the change, holding the whole note (note R15). A note whose file can't be read is
    /// logged and stays as it is.
    fn update(&self, id: &str, change: impl FnOnce(&mut Note) -> bool) {
        let mut notes = self.notes.lock().unwrap();
        let Some(held) = notes.iter_mut().find(|n| n.header.id == id) else {
            return;
        };
        let was_held = held.whole.is_some();
        // Taken, not copied: a live line joins the recording without a copy of its transcript.
        let mut note = match held.whole.take() {
            Some(note) => note,
            None => match self.store.load(id) {
                Ok(note) => note,
                Err(e) => {
                    log("could not read a note", &[("error", &e)]);
                    return;
                }
            },
        };
        if !change(&mut note) {
            held.whole = was_held.then_some(note);
            return;
        }
        let saved = self.store.save(&note);
        if let Err(e) = &saved {
            log("could not save a note", &[("error", e)]);
        }
        *held = Held::new(note, saved.is_ok());
        drop(notes);
        (self.emit)(NotesEvent::Changed(id.to_string()));
    }

    /// R34: a live line joins the note being recorded in memory alone, so a long call's transcript is neither written nor
    /// read whole again at each one; `save_live` writes it. Answers whether it joined.
    fn live_line(&self, id: &str, line: Line, labels: &Labels) -> bool {
        let mut notes = self.notes.lock().unwrap();
        let Some(note) = notes
            .iter_mut()
            .find(|n| n.header.id == id)
            .and_then(|held| held.whole.as_mut())
        else {
            return false;
        };
        let first = note.speakers.is_empty();
        if !add_live_line(note, line.clone(), labels) {
            return false;
        }
        drop(notes);
        (self.emit)(if first {
            NotesEvent::Changed(id.to_string())
        } else {
            NotesEvent::Line(id.to_string(), line)
        });
        true
    }

    /// R34: saves the note being recorded with the live lines since its last save, for a crash.
    fn save_live(&self, id: &str) {
        let notes = self.notes.lock().unwrap();
        if let Some(note) = notes
            .iter()
            .find(|n| n.header.id == id)
            .and_then(|held| held.whole.as_ref())
            && let Err(e) = self.store.save(note)
        {
            log("could not save a note", &[("error", &e)]);
        }
    }

    /// R6: like `update`, but the changed note is saved before memory takes it: a failed save keeps the note as it
    /// was and answers why, as a note's error detail, and so does a note whose file can't be read. `change` answers
    /// whether it changed anything; nothing is saved when it did not.
    fn update_saved(&self, id: &str, change: impl FnOnce(&mut Note) -> bool) -> Result<(), String> {
        let mut notes = self.notes.lock().unwrap();
        let Some(held) = notes.iter_mut().find(|n| n.header.id == id) else {
            log("could not save a note: it is gone", &[]);
            return Err(String::new());
        };
        let mut changed = self
            .whole(held)
            .map_err(|e| os_detail("could not read a note", &e))?;
        if !change(&mut changed) {
            return Ok(());
        }
        self.store
            .save(&changed)
            .map_err(|e| os_detail("could not save a note", &e))?;
        *held = Held::new(changed, true);
        drop(notes);
        (self.emit)(NotesEvent::Changed(id.to_string()));
        Ok(())
    }

    /// R32: whether the note's audio is still in its folder: a WAV, and the WAV of every source its recording lists.
    /// Only a note with one of its two WAVs is read, so the list stays headers only (note R15).
    fn audio_kept(&self, id: &str) -> bool {
        let missing: Vec<SourceKind> = [SourceKind::Microphone, SourceKind::System]
            .into_iter()
            .filter(|kind| !matches!(self.store.audio_entry(id, *kind), Ok(AudioEntry::File(_))))
            .collect();
        match missing.as_slice() {
            [] => true,
            [gone] => self
                .note(id)
                .is_some_and(|note| note.sources.iter().all(|source| source.kind != *gone)),
            _ => false,
        }
    }

    fn set_status(&self, id: &str, status: NoteStatus, error: Option<NoteError>) {
        self.update(id, |note| {
            let changed = note.status != status || note.error != error;
            note.status = status;
            note.error = error;
            changed
        });
    }

    fn set_failed(&self, id: &str, code: ErrorCode, detail: &str) {
        self.set_status(
            id,
            NoteStatus::Failed,
            Some(NoteError {
                code,
                detail: detail.to_string(),
            }),
        );
    }

    fn set_end(&self, id: &str, end_ms: i64) {
        self.update(id, |note| {
            let changed = note.end_ms != Some(end_ms);
            note.end_ms = Some(end_ms);
            changed
        });
    }

    /// R2: the progress of one chunk just decoded, kept for `progress` and told to the app.
    fn progress(&self, id: &str, stage: ProgressStage, done_ms: u64, total_ms: u64) {
        let progress = Progress {
            id: id.to_string(),
            stage,
            done_ms,
            total_ms,
        };
        *self.last_progress.lock().unwrap() = Some(progress.clone());
        (self.emit)(NotesEvent::Progress(progress));
    }

    /// R45: while a call is on, the run waits here, its progress paused where `stage` is at `done_ms` of `total_ms`,
    /// and goes on from there once the call ends.
    fn wait_for_call(&self, id: &str, stage: &ProgressStage, done_ms: u64, total_ms: u64) {
        if !*self.call.lock().unwrap() {
            return;
        }
        self.progress(id, ProgressStage::Paused, done_ms, total_ms);
        let call = self.call.lock().unwrap();
        drop(self.call_over.wait_while(call, |on| *on).unwrap());
        self.progress(id, stage.clone(), done_ms, total_ms);
    }

    /// The engine's decoder: the one in use if any, else a newly loaded one, kept while someone holds it.
    fn shared_decoder(&self) -> Result<Arc<dyn Decoder>, String> {
        let mut shared = self.decoder.lock().unwrap();
        if let Some(decoder) = shared.as_ref().and_then(Weak::upgrade) {
            return Ok(decoder);
        }
        let decoder = self.engines.decoder()?;
        *shared = Some(Arc::downgrade(&decoder));
        Ok(decoder)
    }

    /// R25: saves the recording's note before its devices open, which can take seconds, so a crash meanwhile leaves a
    /// note that the next launch resumes (R22), never a folder without its note file. Note R14: into the draft `into`
    /// names, which keeps its id and My notes; otherwise into a new note, which joins the list once its devices open.
    fn begin(&self, mut recording: Note, into: Option<&str>) -> Result<Begun, StartError> {
        if let Some(id) = into.filter(|id| self.status(id) == Some(NoteStatus::Draft)) {
            // The draft as it is under the lock of the attach, so a name typed just before Record is the one a start
            // undone gives back (note R18).
            let mut begun = None;
            let attached = self.update_saved(id, |note| {
                if note.status != NoteStatus::Draft {
                    return false;
                }
                let draft = note.clone();
                attach(note, &recording, &self.labels());
                begun = Some(Begun::Draft(draft, note.title.clone()));
                true
            });
            if let Some(begun) = begun {
                attached.map_err(StartError::Io)?;
                return Ok(begun);
            }
        }
        recording.id = self
            .store
            .create(recording.start_ms)
            .map_err(|e| StartError::Io(e.to_string()))?;
        if let Err(e) = self.store.save(&recording) {
            let _ = self.store.delete(&recording.id);
            return Err(StartError::Io(e.to_string()));
        }
        Ok(Begun::New(recording))
    }

    /// R25: at least one device opened. The note takes its sources and leads the list (R7).
    fn opened(&self, begun: &Begun, sources: Vec<SourceInfo>) -> Result<(), StartError> {
        match begun {
            Begun::New(recording) => {
                let mut note = recording.clone();
                note.sources = sources;
                self.store
                    .save(&note)
                    .map_err(|e| StartError::Io(e.to_string()))?;
                self.notes.lock().unwrap().insert(0, Held::new(note, true)); // newest first
                (self.emit)(NotesEvent::Changed(recording.id.clone()));
            }
            Begun::Draft(draft, _) => {
                self.update_saved(&draft.id, |note| {
                    note.sources = sources;
                    true
                })
                .map_err(StartError::Io)?;
                let mut notes = self.notes.lock().unwrap();
                if let Some(at) = notes.iter().position(|n| n.header.id == draft.id) {
                    let note = notes.remove(at);
                    notes.insert(0, note);
                }
            }
        }
        Ok(())
    }

    /// R25: a start that failed leaves nothing behind: a new note's folder is removed, on a best-effort basis, and a
    /// draft is a draft again, with the My notes typed meanwhile (note R14).
    fn undo(&self, begun: &Begun) {
        match begun {
            Begun::New(recording) => {
                let _ = self.store.delete(&recording.id);
            }
            Begun::Draft(draft, title) => {
                self.update(&draft.id, |note| restore(note, draft, title))
            }
        }
    }

    fn queue(&self, job: runner::Job) {
        self.busy.lock().unwrap().push(job.id().to_string());
        let _ = self.jobs.send(job);
    }

    fn job_done(&self, id: &str) {
        let mut busy = self.busy.lock().unwrap();
        if let Some(at) = busy.iter().position(|queued| queued == id) {
            busy.remove(at);
        }
        self.idle.notify_all();
    }

    /// Whether a job of this note is queued or running.
    fn queued(&self, id: &str) -> bool {
        self.busy.lock().unwrap().iter().any(|queued| queued == id)
    }
}

/// R31: keeps the finished notes' audio while its total stays under the budget, sweeping the oldest notes' audio
/// until it does. Audio of notes still recording, processing or failed is not counted and never swept. A file that
/// can't be deleted is skipped and the sweep goes on; the first such error, naming its note, is returned (R8).
/// `swept` hears each note whose audio was deleted, which can no longer be transcribed again (R32).
pub fn sweep_audio(
    store: &NoteStore,
    notes: &[NoteHeader],
    budget: u64,
    before_ms: Option<i64>,
    swept: impl FnMut(&str),
) -> std::io::Result<()> {
    sweep_audio_holding(store, notes, budget, before_ms, swept, |_| false)
}

/// `sweep_audio`, but a note `held` names right before its audio would go keeps it, its audio still counted, as a
/// note whose copy is owed (R47); so does one whose file no longer reads as a ready note, as one damaged since it was
/// listed, whose audio is then all that is left of the call.
fn sweep_audio_holding(
    store: &NoteStore,
    notes: &[NoteHeader],
    budget: u64,
    before_ms: Option<i64>,
    mut swept: impl FnMut(&str),
    held: impl Fn(&str) -> bool,
) -> std::io::Result<()> {
    let size = |id: &str| {
        [SourceKind::Microphone, SourceKind::System]
            .iter()
            .map(|kind| match store.audio_entry(id, *kind) {
                Ok(AudioEntry::File(size)) => size,
                _ => 0,
            })
            .sum::<u64>()
    };
    let kept: Vec<KeptAudio> = notes
        .iter()
        .filter(|n| n.status == NoteStatus::Ready)
        .map(|n| KeptAudio {
            id: n.id.clone(),
            start_ms: n.start_ms,
            ready: true,
            bytes: size(&n.id),
            stuck: false,
        })
        .collect();
    let mut first_error = None;
    sweep_in_order(&kept, budget, before_ms, |note| {
        let id = &note.id;
        let ready = store
            .load(id)
            .is_ok_and(|note| note.status == NoteStatus::Ready);
        if held(id) || !ready {
            return note.bytes;
        }
        let result = store.delete_audio(id);
        let left = size(id);
        match result {
            Ok(()) => swept(id),
            Err(e) => {
                log("could not sweep the audio of a note", &[("error", &e)]);
                first_error.get_or_insert(std::io::Error::new(e.kind(), format!("note {id}: {e}")));
            }
        }
        left
    });
    first_error.map_or(Ok(()), Err)
}

/// R25: the note's sources when at least one opened; the one that did not records alone and carries `unavailable`.
/// With neither open, the recording is `NoAudio` and nothing is kept.
fn opened_sources(statuses: &[TrackStatus]) -> Result<Vec<SourceInfo>, StartError> {
    if !statuses.iter().any(|status| status.connected) {
        return Err(StartError::NoAudio);
    }
    Ok(statuses.iter().map(TrackStatus::info).collect())
}

/// A note's error detail from an I/O error: what Windows said, in the user's language, or empty when the text is
/// Delia's own, which the window words from the error's code instead. The log holds only `context` and the code.
pub(crate) fn os_detail(context: &'static str, e: &std::io::Error) -> String {
    log(context, &[("error", e)]);
    match e.raw_os_error() {
        Some(_) => e.to_string(),
        None => String::new(),
    }
}

/// What Stop pins on its note: the end time, the final sources, and `processing`, so the note no longer says it is
/// recording while it waits for the runner (R11: processing resumes from stop like recording).
fn pin_stop(note: &mut Note, end_ms: i64, sources: Vec<SourceInfo>) -> bool {
    note.end_ms = Some(end_ms);
    note.sources = sources;
    note.status = NoteStatus::Processing;
    true
}

/// Note R14: Record on a draft records into it: the draft takes the recording's start, and its title unless the user
/// named the draft, and keeps its id and My notes.
fn attach(note: &mut Note, recording: &Note, labels: &Labels) -> bool {
    // Calendar R4: the recording's title only while the draft still has the title it was made with, in any language
    // Delia may have made it in (setup R24).
    let start = note.start_local.get(5..).unwrap_or(&note.start_local);
    if let Some(title) = labels
        .call
        .iter()
        .find_map(|call| titled(&note.title, &call.replace("{0}", start), &recording.title))
    {
        note.title = title.to_string();
    }
    note.start_ms = recording.start_ms;
    note.start_local = recording.start_local.clone();
    note.status = NoteStatus::Recording;
    true
}

/// R25, note R14: a start into a draft that failed makes it the draft it was, with the My notes typed meanwhile, and its
/// title while the note still has the one the start gave it (note R18).
fn restore(note: &mut Note, draft: &Note, given: &str) -> bool {
    if note.title == given {
        note.title = draft.title.clone();
    }
    note.start_ms = draft.start_ms;
    note.start_local = draft.start_local.clone();
    note.status = NoteStatus::Draft;
    note.sources = draft.sources.clone();
    true
}

/// Note R19: the name Delia gives a speaker by itself: Me, Others for the computer's sound of the live transcript (R34),
/// or Person and the number of its id, as `p2` is Person 2 (R21, R33); a speaker of any other id is named by it.
fn automatic_name(speaker: &Speaker, labels: &Labels) -> String {
    name_from(speaker, &labels.me, &labels.person, &labels.others)
}

/// Note R19: whether Delia gave the speaker its name, in any of its languages.
fn named_by_delia(speaker: &Speaker, labels: &Labels) -> bool {
    speaker.name == automatic_name(speaker, labels)
        || labels
            .names
            .iter()
            .any(|[me, person, others]| speaker.name == name_from(speaker, me, person, others))
}

/// The name of `automatic_name` in the language of `me`, `person` and `others`.
fn name_from(speaker: &Speaker, me: &str, person: &str, others: &str) -> String {
    if speaker.is_me {
        return me.to_string();
    }
    if speaker.id == "others" {
        return others.to_string();
    }
    match speaker
        .id
        .strip_prefix('p')
        .and_then(|n| n.parse::<u32>().ok())
    {
        Some(number) => person.replace("{0}", &number.to_string()),
        None => speaker.id.clone(),
    }
}

/// R34: a live line joins its note while the note is recording, by its start, so the two sources' lines stay in time
/// order whichever is decoded first; the first one adds the speakers Me and Others.
fn add_live_line(note: &mut Note, line: Line, labels: &Labels) -> bool {
    if note.status != NoteStatus::Recording {
        return false;
    }
    if note.speakers.is_empty() {
        note.speakers = vec![
            Speaker {
                id: "me".into(),
                name: labels.me.clone(),
                color: 0,
                is_me: true,
                voice_print: None,
            },
            Speaker {
                id: "others".into(),
                name: labels.others.clone(),
                color: 1,
                is_me: false,
                voice_print: None,
            },
        ];
    }
    let at = note.lines.partition_point(|l| l.start_ms <= line.start_ms);
    note.lines.insert(at, line);
    true
}

/// The notes of one app: the recorder, the list and the runner.
pub struct Notes {
    inner: Arc<Inner>,
}

impl Notes {
    /// Loads the list, sweeps the audio of ready notes over the budget (R31), and runs every note that was still
    /// recording or processing again from stop (R22). `power` keeps the PC awake while a recording runs (R38).
    pub fn open(
        store: NoteStore,
        engines: Arc<dyn Engines>,
        power: Arc<dyn Power>,
        labels: Labels,
        retention_bytes: u64,
        emit: Arc<dyn Fn(NotesEvent) + Send + Sync>,
    ) -> Notes {
        Notes::open_with_settings(
            store,
            engines,
            power,
            labels,
            Opening {
                retention_bytes,
                vocabulary: Vec::new(),
                copies: Copies::default(),
            },
            emit,
        )
    }

    /// `Notes::open` with all it takes from the user's settings (`Opening`).
    pub fn open_with_settings(
        store: NoteStore,
        engines: Arc<dyn Engines>,
        power: Arc<dyn Power>,
        labels: Labels,
        opening: Opening,
        emit: Arc<dyn Fn(NotesEvent) + Send + Sync>,
    ) -> Notes {
        Notes::open_with(
            store,
            engines,
            power,
            labels,
            opening,
            emit,
            Recorder::start,
        )
    }

    /// `Notes::open`, whose recordings open their sources with `open`.
    fn open_with(
        store: NoteStore,
        engines: Arc<dyn Engines>,
        power: Arc<dyn Power>,
        labels: Labels,
        opening: Opening,
        emit: Arc<dyn Fn(NotesEvent) + Send + Sync>,
        open: Open,
    ) -> Notes {
        let Opening {
            retention_bytes,
            vocabulary,
            copies,
        } = opening;
        // R47: the copies a launch still owes hold their audio before any sweep.
        let mut held: HashSet<String> = copies.held.into_iter().collect();
        let listing = store.list();
        if let Some(e) = &listing.folder_error {
            log("could not read the notes folder", &[("error", e)]);
        }
        let mut unreadable = listing.unreadable.len();
        let mut queued = Vec::new();
        let mut kept = Vec::new();
        for header in listing.notes {
            if matches!(header.status, NoteStatus::Ready | NoteStatus::Failed) {
                // R31: audio in the folder of a finished note is kept under the retention budget; a failed note
                // keeps its audio for Retry.
                kept.push(Held {
                    header,
                    whole: None,
                });
                continue;
            }
            // The runner works on the notes still recording or processing, and an empty draft goes: read them whole.
            let mut note = match store.load(&header.id) {
                Ok(note) => note,
                Err(e) => {
                    log("could not read a note", &[("error", &e)]);
                    unreadable += 1;
                    continue;
                }
            };
            match note.status {
                NoteStatus::Recording | NoteStatus::Processing => {
                    // R11, R22: a call cut off while recording runs from its stop like any other, and says so while
                    // it waits its turn. A failed save keeps it recording on disk, which the next launch resumes too.
                    let mut saved = true;
                    if note.status == NoteStatus::Recording {
                        // R47: a recording cut short owes its copy, and holds its audio, before it is saved complete.
                        if (copies.owe)(&note.id, &note.title) {
                            held.insert(note.id.clone());
                        }
                        note.status = NoteStatus::Processing;
                        if let Err(e) = store.save(&note) {
                            log("could not save a note as processing", &[("error", &e)]);
                            saved = false;
                        }
                    }
                    queued.push(note.id.clone());
                    kept.push(Held::new(note, saved));
                }
                // Note R14: a draft nobody typed in is dropped; one that can't be is kept, and goes at a later launch.
                NoteStatus::Draft if note.my_notes.is_empty() => {
                    if let Err(e) = store.delete(&note.id) {
                        log("could not remove an empty draft", &[("error", &e)]);
                        kept.push(Held::new(note, true));
                    }
                }
                _ => kept.push(Held::new(note, true)), // a draft: no recording, nothing to run
            }
        }
        // R22, R31: audio left over the budget, by a failed sweep or a smaller budget, goes at launch.
        // Nothing to tell: the window reads the list once it opens.
        let headers: Vec<NoteHeader> = kept.iter().map(|n| n.header.clone()).collect();
        if let Err(e) = sweep_audio_holding(
            &store,
            &headers,
            retention_bytes,
            None,
            |_| (),
            |id| held.contains(id),
        ) {
            log("could not sweep kept audio at launch", &[("error", &e)]);
        }
        let (jobs, inbox) = mpsc::channel::<runner::Job>();
        let inner = Arc::new(Inner {
            store,
            engines,
            power,
            open,
            labels: Mutex::new(labels),
            retention: Mutex::new((retention_bytes, None)),
            vocabulary: Mutex::new(vocabulary),
            emit,
            notes: Mutex::new(kept),
            unreadable,
            recorder: Mutex::new(None),
            held: Mutex::new(held),
            owe_copy: copies.owe,
            saving: Mutex::new(None),
            ending: Mutex::new(0),
            ended: Condvar::new(),
            starting: AtomicBool::new(false),
            jobs,
            busy: Mutex::new(Vec::new()),
            idle: Condvar::new(),
            last_progress: Mutex::new(None),
            merged: Mutex::new(HashMap::new()),
            monitors: AtomicU64::new(0),
            live_takes: AtomicU64::new(0),
            decoder: Mutex::new(None),
            waiting: Mutex::new(Vec::new()),
            call: Mutex::new(false),
            call_over: Condvar::new(),
        });
        std::thread::Builder::new()
            .name("delia-notes".into())
            .spawn({
                let inner = Arc::clone(&inner);
                move || runner::serve(inner, inbox)
            })
            .expect("the notes runner thread");
        for id in queued {
            inner.queue(runner::Job::Stop(id));
        }
        Notes { inner }
    }

    /// The notes' headers newest first, never their transcripts (note R15), and how many could not be opened at
    /// launch.
    pub fn list(&self) -> (Vec<NoteHeader>, usize) {
        (self.inner.headers(), self.inner.unreadable)
    }

    pub fn get(&self, id: &str) -> Option<Note> {
        self.inner.note(id)
    }

    /// The store the launch opened, for the files beside a note, such as its summary (summary R10).
    pub fn store(&self) -> &NoteStore {
        &self.inner.store
    }

    /// Summary R14: `act` run only while `unchanged` holds for the note, both under the lock every note change takes,
    /// so no change lands between the check and `act`. `None` when the note is gone, cannot be read, or has changed.
    /// `act` must not call back into the notes.
    pub fn while_unchanged<T>(
        &self,
        id: &str,
        unchanged: impl FnOnce(&Note) -> bool,
        act: impl FnOnce() -> T,
    ) -> Option<T> {
        let notes = self.inner.notes.lock().unwrap();
        let held = notes.iter().find(|n| n.header.id == id)?;
        let note = self.inner.whole(held).ok()?;
        unchanged(&note).then(act)
    }

    /// Note R14: the draft the first run opens: the newest draft there is, else a new one, saved at once, so its
    /// folder holds its note file before the first keystroke.
    pub fn draft(&self, title: String, start_local: String) -> Result<String, String> {
        let notes = self.inner.notes.lock().unwrap();
        if let Some(draft) = notes.iter().find(|n| n.header.status == NoteStatus::Draft) {
            return Ok(draft.header.id.clone()); // newest first
        }
        self.make_draft(notes, title, start_local)
    }

    /// Note R14: New note: a new draft, saved at once, whatever drafts there are.
    pub fn new_draft(&self, title: String, start_local: String) -> Result<String, String> {
        let notes = self.inner.notes.lock().unwrap();
        self.make_draft(notes, title, start_local)
    }

    /// A new draft, saved at once and listed first, under the notes' lock already taken.
    fn make_draft(
        &self,
        mut notes: std::sync::MutexGuard<'_, Vec<Held>>,
        title: String,
        start_local: String,
    ) -> Result<String, String> {
        let start_ms = delia_store::now_ms();
        let id = self
            .inner
            .store
            .create(start_ms)
            .map_err(|e| os_detail("could not make a draft", &e))?;
        let draft = Note {
            id: id.clone(),
            title,
            start_ms,
            end_ms: None,
            start_local,
            status: NoteStatus::Draft,
            language: delia_core::note::Language::Auto,
            error: None,
            my_notes: String::new(),
            edited: false,
            sources: Vec::new(),
            speakers: Vec::new(),
            lines: Vec::new(),
        };
        if let Err(e) = self.inner.store.save(&draft) {
            let _ = self.inner.store.delete(&id);
            return Err(os_detail("could not save a draft", &e));
        }
        notes.insert(0, Held::new(draft, true));
        drop(notes);
        (self.inner.emit)(NotesEvent::Changed(id.clone()));
        Ok(id)
    }

    /// Import R3: a new note from an imported file's sound, already written to `audio`, a temp file of
    /// `NoteStore::import_temp`: its folder is made, its note saved as processing with the computer's sound as its one
    /// source, the sound moved in as that source's WAV, and it is transcribed as a stopped recording is. It takes its
    /// place in the list by its start. On any failure nothing is left behind, the temp file included, and the answer is
    /// what Windows said.
    pub fn import(
        &self,
        title: String,
        start_ms: i64,
        start_local: String,
        audio: &Path,
        length_ms: u64,
    ) -> Result<String, String> {
        let store = &self.inner.store;
        let id = match store.create(start_ms) {
            Ok(id) => id,
            Err(e) => {
                let _ = std::fs::remove_file(audio);
                return Err(os_detail("could not make an imported note", &e));
            }
        };
        let note = Note {
            id: id.clone(),
            title,
            start_ms,
            end_ms: Some(start_ms.saturating_add(i64::try_from(length_ms).unwrap_or(i64::MAX))),
            start_local,
            status: NoteStatus::Processing,
            language: delia_core::note::Language::Auto,
            error: None,
            my_notes: String::new(),
            edited: false,
            sources: vec![SourceInfo {
                kind: SourceKind::System,
                devices: Vec::new(),
                received: true,
                peak_permille: 0,
                warnings: Vec::new(),
            }],
            speakers: Vec::new(),
            lines: Vec::new(),
        };
        let placed = store
            .save(&note)
            .and_then(|()| std::fs::rename(audio, store.audio_path(&id, SourceKind::System)));
        if let Err(e) = placed {
            let _ = std::fs::remove_file(audio);
            let _ = store.delete(&id);
            return Err(os_detail("could not save an imported note", &e));
        }
        {
            let mut notes = self.inner.notes.lock().unwrap();
            // Newest first, as the store lists them (R7).
            let key = (start_ms, id.len(), id.as_str());
            let at = notes
                .iter()
                .position(|n| (n.header.start_ms, n.header.id.len(), n.header.id.as_str()) < key)
                .unwrap_or(notes.len());
            notes.insert(at, Held::new(note, true));
        }
        (self.inner.emit)(NotesEvent::Changed(id.clone()));
        self.inner.queue(runner::Job::Stop(id.clone()));
        Ok(id)
    }

    /// R25, R26: starts a recording from one click, whatever the engines are doing (R30): into the draft `into`
    /// names (note R14), else into a new note. Both sources open onto one timeline; a source that does not open
    /// records alone with `unavailable`, and when neither opens the start leaves nothing behind.
    pub fn start(
        &self,
        title: String,
        start_local: String,
        into: Option<&str>,
    ) -> Result<String, StartError> {
        if self.inner.recorder.lock().unwrap().is_some()
            || self.inner.starting.swap(true, Ordering::SeqCst)
        {
            return Err(StartError::AlreadyRecording);
        }
        let outcome = self.start_inner(title, start_local, into);
        self.inner.starting.store(false, Ordering::SeqCst);
        outcome
    }

    fn start_inner(
        &self,
        title: String,
        start_local: String,
        into: Option<&str>,
    ) -> Result<String, StartError> {
        let recording = Note {
            id: String::new(),
            title,
            start_ms: delia_store::now_ms(),
            end_ms: None,
            start_local,
            status: NoteStatus::Recording,
            language: delia_core::note::Language::Auto,
            error: None,
            my_notes: String::new(),
            edited: false,
            sources: Vec::new(),
            speakers: Vec::new(),
            lines: Vec::new(),
        };
        let (begun, recorder, awake) = self.open_note(recording, into)?;
        let id = begun.id().to_string();
        // The recording is in its slot before its watch thread starts, whose first tick would otherwise find no
        // recording and end; a Stop in between wakes the thread, which then ends at once.
        let (live, workers) = self.live_for(recorder, awake);
        *self.inner.recorder.lock().unwrap() = Some(live);
        self.spawn_workers(&id, workers);
        (self.inner.emit)(NotesEvent::Recorder(self.status()));
        Ok(id)
    }

    /// A new recording's note, `title` at the local `start_local`, begun with its devices open (R25).
    fn open_new(
        &self,
        title: String,
        start_local: String,
    ) -> Result<(Begun, Recorder, Box<dyn Send>), StartError> {
        let recording = Note {
            id: String::new(),
            title,
            start_ms: delia_store::now_ms(),
            end_ms: None,
            start_local,
            status: NoteStatus::Recording,
            language: delia_core::note::Language::Auto,
            error: None,
            my_notes: String::new(),
            edited: false,
            sources: Vec::new(),
            speakers: Vec::new(),
            lines: Vec::new(),
        };
        self.open_note(recording, None)
    }

    /// Begins `recording`'s note, into the draft `into` if any, and opens its devices; a failure leaves no note.
    fn open_note(
        &self,
        recording: Note,
        into: Option<&str>,
    ) -> Result<(Begun, Recorder, Box<dyn Send>), StartError> {
        // R38: from the click, so the PC does not sleep while the devices open; every failed start below drops it.
        let awake = self.inner.power.keep_awake();
        let begun = self.inner.begin(recording, into)?;
        let mut recorder = match (self.inner.open)(&self.inner.store, begun.id()) {
            Ok(recorder) => recorder,
            Err(e) => {
                self.inner.undo(&begun);
                return Err(StartError::Io(e.to_string()));
            }
        };
        let opened = opened_sources(&recorder.statuses())
            .and_then(|sources| self.inner.opened(&begun, sources));
        if let Err(e) = opened {
            recorder.stop_tracks(Instant::now());
            self.inner.undo(&begun);
            return Err(e);
        }
        // R30, setup R17: the engine downloads first while a note is being recorded.
        if !self.inner.engines.installed() {
            (self.inner.emit)(NotesEvent::NeedsEngine);
        }
        Ok((begun, recorder, awake))
    }

    /// The slot's entry for a recording, and what its watch and live threads take once it is in the slot.
    fn live_for(&self, recorder: Recorder, awake: Box<dyn Send>) -> (Live, Workers) {
        let (wake, wake_rx) = mpsc::sync_channel::<()>(1);
        let (live_wake, live_wake_rx) = mpsc::sync_channel::<()>(1);
        let others = Arc::<Others>::default();
        let live = Live {
            recorder,
            wake,
            monitor: None,
            live_wake,
            live: None,
            others: Arc::clone(&others),
            resuming: false,
            _awake: awake,
        };
        (
            live,
            Workers {
                wake_rx,
                live_wake_rx,
                others,
            },
        )
    }

    /// Starts the watch and live threads of the recording of `id`, now in the slot.
    fn spawn_workers(&self, id: &str, workers: Workers) {
        let monitor = self.spawn_monitor(id.to_string(), workers.wake_rx);
        let live_thread = self.spawn_live(id.to_string(), workers.live_wake_rx, workers.others);
        if let Some(live) = self
            .inner
            .recorder
            .lock()
            .unwrap()
            .as_mut()
            .filter(|live| live.recorder.id == id)
        {
            live.monitor = Some(monitor);
            live.live = Some(live_thread);
        }
    }

    /// R16, R23: every `monitorIntervalMs`, reopen what failed and report; new warnings land in the note.
    fn spawn_monitor(&self, id: String, wake_rx: mpsc::Receiver<()>) -> JoinHandle<()> {
        let inner = Arc::clone(&self.inner);
        let number = inner.monitors.fetch_add(1, Ordering::Relaxed);
        std::thread::Builder::new()
            .name(format!("delia-recorder-{number}"))
            .spawn({
                move || {
                    let interval = Duration::from_millis(audio_config().monitor_interval_ms);
                    loop {
                        match wake_rx.recv_timeout(interval) {
                            Ok(()) | Err(mpsc::RecvTimeoutError::Disconnected) => return,
                            Err(mpsc::RecvTimeoutError::Timeout) => {}
                        }
                        let (
                            seq,
                            statuses,
                            shown,
                            elapsed_ms,
                            paused,
                            paused_once,
                            others_lines,
                            resuming,
                            quiet,
                        ) = {
                            let mut slot = inner.recorder.lock().unwrap();
                            let Some(live) = slot.as_mut() else {
                                return;
                            };
                            if live.recorder.id != id {
                                return;
                            }
                            // R36: a paused source is not reopened.
                            live.recorder.refresh();
                            (
                                next_seq(),
                                live.recorder.statuses(),
                                live.recorder.shown_statuses(),
                                live.recorder.elapsed_ms(),
                                live.recorder.paused(),
                                live.recorder.paused_once,
                                live.others.lines.load(Ordering::Relaxed),
                                live.resuming,
                                others_quiet(live),
                            )
                        };
                        // R23: new warnings land in the note and are saved with it.
                        inner.update(&id, |note| {
                            let fresh: Vec<&Vec<CaptureWarning>> =
                                statuses.iter().map(|s| &s.warnings).collect();
                            let old: Vec<&Vec<CaptureWarning>> =
                                note.sources.iter().map(|s| &s.warnings).collect();
                            if fresh == old {
                                return false;
                            }
                            note.sources = statuses.iter().map(|s| s.info()).collect();
                            true
                        });
                        (inner.emit)(NotesEvent::Recorder(RecorderStatus {
                            seq,
                            recording: Some(id.clone()),
                            elapsed_ms,
                            paused,
                            paused_once,
                            others_lines,
                            sources: shown,
                            others_quiet: quiet,
                            resuming,
                            saving: false,
                        }));
                    }
                }
            })
            .expect("the recorder watch thread")
    }

    /// R34: every `live.intervalMs`, each source's newest stretch is decoded with the note's engine, and its words land
    /// in the note as a live line: the microphone as Me, the computer's sound as Others, counted in `others`
    /// (detection R5). The decoder loads here, so Record returns at once: at the start when the engine is installed,
    /// else once setup installs it (R30). A decoder that fails to load leaves the recording with no live transcript.
    fn spawn_live(
        &self,
        id: String,
        wake_rx: mpsc::Receiver<()>,
        others: Arc<Others>,
    ) -> JoinHandle<()> {
        let inner = Arc::clone(&self.inner);
        let number = inner.monitors.fetch_add(1, Ordering::Relaxed);
        std::thread::Builder::new()
            .name(format!("delia-live-{number}"))
            .spawn(move || {
                let interval = Duration::from_millis(audio_config().live.interval_ms);
                let quiet_stop_ms = audio_config().live.quiet_stop_minutes * 60_000;
                let mut quiet = QuietClock::default();
                // Detection R5: the computer's sound's own quiet, as a muted call's end waits for it.
                let mut others_clock = QuietClock::default();
                let mut others_seen = (0, None);
                let mut pauses_seen = 0;
                let mut interruptions_seen = 0;
                let mut decoder = None;
                let mut next_line = 1;
                // R34: since when a live line waits to be saved.
                let mut unsaved: Option<Instant> = None;
                loop {
                    if decoder.is_none() && inner.engines.installed() {
                        match inner.shared_decoder() {
                            Ok(found) => decoder = Some(found),
                            // The reason can name the model's files: the log holds none of it.
                            Err(_) => {
                                log("no live transcript: the decoder did not load", &[]);
                                return;
                            }
                        }
                    }
                    match wake_rx.recv_timeout(interval) {
                        Ok(()) | Err(mpsc::RecvTimeoutError::Disconnected) => return,
                        Err(mpsc::RecvTimeoutError::Timeout) => {}
                    }
                    let Some(decoder) = decoder.as_ref() else {
                        continue; // R30: no live lines before the engine is installed
                    };
                    for kind in [SourceKind::Microphone, SourceKind::System] {
                        let stretch = {
                            let slot = inner.recorder.lock().unwrap();
                            let Some(live) = slot.as_ref().filter(|live| live.recorder.id == id)
                            else {
                                return;
                            };
                            let stretch = live.recorder.take_live_chunk(kind);
                            // R34: sound that may be speech is to be decoded: a quiet stop judged before it is none,
                            // counted under the lock a stop takes, so the stop never sees the stretch gone uncounted;
                            // and the computer's quiet is vouched for again only once it is decoded (detection R5).
                            if stretch.is_some() {
                                inner.live_takes.fetch_add(1, Ordering::SeqCst);
                                if kind == SourceKind::System {
                                    *others.quiet.lock().unwrap() = None;
                                }
                            }
                            stretch
                        };
                        let Some((start, samples)) = stretch else {
                            continue;
                        };
                        // A stretch that fails to decode is left to the final run; for R34's quiet it is no quiet.
                        let Some(words) = decoder.decode(&samples, start) else {
                            let end =
                                start + samples.len() as f64 / f64::from(delia_audio::SAMPLE_RATE);
                            quiet.spoke((end * 1000.0).round() as u64);
                            if kind == SourceKind::System {
                                others_clock.spoke((end * 1000.0).round() as u64);
                            }
                            continue;
                        };
                        if let Some(last) = words.last() {
                            quiet.spoke((last.end * 1000.0).round() as u64);
                            if kind == SourceKind::System {
                                others_clock.spoke((last.end * 1000.0).round() as u64);
                            }
                        }
                        let (Some(first), Some(last)) = (words.first(), words.last()) else {
                            continue;
                        };
                        let line = Line {
                            id: format!("live-{next_line}"),
                            speaker: match kind {
                                SourceKind::Microphone => "me".into(),
                                SourceKind::System => "others".into(),
                            },
                            start_ms: (first.start * 1000.0).round() as u64,
                            end_ms: (last.end * 1000.0).round() as u64,
                            text: words.iter().fold(String::new(), |mut text, w| {
                                push_word(&mut text, &w.text);
                                text
                            }),
                        };
                        next_line += 1;
                        let labels = inner.labels();
                        if inner.live_line(&id, line, &labels) {
                            unsaved.get_or_insert_with(Instant::now);
                        }
                        if kind == SourceKind::System {
                            others.lines.fetch_add(1, Ordering::Relaxed);
                        }
                    }
                    let wait = Duration::from_secs(audio_config().live.save_seconds);
                    if unsaved.is_some_and(|since| since.elapsed() >= wait) {
                        inner.save_live(&id);
                        unsaved = None;
                    }
                    // R34: once this turn's stretches are examined, the quiet the live transcript can vouch for, judged
                    // on the microphone's examined audio, as the microphone sends audio whenever it records: none during
                    // a Pause or while a source recorded is missing or not connected, none across audio it never
                    // examined or an interruption, and none while the computer's sound waits for it longer than two
                    // stretches can. A recording quiet for `quietStopMinutes` lets the app decide whether it stops, as
                    // a meeting app holding the microphone keeps it going, with its Pauses so far, so a stop a Pause and
                    // Resume overtook is none.
                    let seen = {
                        let slot = inner.recorder.lock().unwrap();
                        let Some(live) = slot.as_ref().filter(|live| live.recorder.id == id) else {
                            return;
                        };
                        let recorder = &live.recorder;
                        (
                            recorder.pauses,
                            recorder.live_quiet(),
                            recorder.others_view(),
                            recorder.elapsed_ms(),
                        )
                    };
                    let (pauses, view, others_view, now) = seen;
                    *others.quiet.lock().unwrap() = vouch(
                        &mut others_clock,
                        &mut others_seen,
                        others_view,
                        pauses,
                        now,
                    );
                    let examined = match &view {
                        Some(view)
                            if pauses == pauses_seen
                                && view.interruptions == interruptions_seen
                                && !behind(view.others_pending) =>
                        {
                            quiet.restart(view.lost);
                            Some(view.examined)
                        }
                        _ => None,
                    };
                    pauses_seen = pauses;
                    interruptions_seen = view
                        .as_ref()
                        .map_or(interruptions_seen, |view| view.interruptions);
                    match examined {
                        // Not while a source holds sound not decoded yet, which may be speech.
                        Some(examined)
                            if quiet_stop_ms > 0
                                && quiet.quiet_ms(examined) >= quiet_stop_ms
                                && !view.as_ref().is_some_and(|view| view.audible) =>
                        {
                            let lost = view.as_ref().map_or(0, |view| view.lost);
                            (inner.emit)(NotesEvent::Quiet(
                                id.clone(),
                                QuietToken {
                                    pauses,
                                    interruptions: interruptions_seen,
                                    takes: inner.live_takes.load(Ordering::SeqCst),
                                    lost,
                                },
                            ));
                        }
                        Some(_) => {}
                        None => quiet.restart(now),
                    }
                }
            })
            .expect("the live transcript thread")
    }

    /// Stops the recording, pins its end time and final sources, and hands the note to the runner. R13: the end is
    /// when Stop is asked, read before it waits for the recorder, which a device reopening (R16) holds for up to
    /// `deviceAnswerMs`; the tracks are cut back or padded to it. The watch and live threads, which can no longer
    /// reach the tracks, are joined after, so a live engine still loading delays only the hand-over.
    pub fn stop(&self) -> Result<(), ActionError> {
        let (asked, end_ms) = (Instant::now(), delia_store::now_ms());
        let live = {
            let mut slot = self.inner.recorder.lock().unwrap();
            slot.take()
                .map(|live| (self.inner.saving_from(&live, asked), live))
        };
        let Some((_ending, live)) = live else {
            return Err(ActionError::NotRecording);
        };
        self.end(live, asked, end_ms, None);
        Ok(())
    }

    /// R22: whether a recording a Stop, a call's end or a continuation took is not saved yet, which Quit waits for.
    pub fn is_ending(&self) -> bool {
        *self.inner.ending.lock().unwrap() > 0
    }

    /// R22: waits until every recording taken out of the recorder is saved.
    pub fn wait_ended(&self) {
        let ending = self.inner.ending.lock().unwrap();
        let _ended = self.inner.ended.wait_while(ending, |n| *n > 0).unwrap();
    }

    /// Detection R5: Stop for the recording of `id` at its call's end, whose app let go of the microphone at `left`,
    /// only while it runs: one of another note, or paused, or, for an `inferred` stop, one the user ever paused, is left
    /// as it is (`Refused`), and one whose computer's sound is no longer quiet goes on (`Sounding`), its quiet told
    /// again only once the live transcript vouches for it anew. The check and the stop share the recorder's lock, so a
    /// Pause, a Resume or another Record in between is never stopped. The tracks are cut back where `rules` say (`cut_at`) and the note ends at that
    /// instant's wall clock (R13); a cut they refuse, as for a let-go before the recording, keeps it whole, ending now.
    /// Once it stopped, why is kept beside the note (note R25).
    pub fn stop_running_at(
        &self,
        id: &str,
        left: Instant,
        inferred: bool,
        rules: &Rules,
    ) -> Result<CallEndStop, ActionError> {
        let (now, now_ms) = (Instant::now(), delia_store::now_ms());
        let (_ending, live, from) = {
            let mut slot = self.inner.recorder.lock().unwrap();
            match slot.take() {
                None => return Err(ActionError::NotRecording),
                Some(live)
                    if live.recorder.id != id
                        || live.recorder.paused()
                        || (inferred && live.recorder.paused_once) =>
                {
                    *slot = Some(live);
                    return Ok(CallEndStop::Refused);
                }
                Some(live) => match quiet_cut(&live, left, rules) {
                    None => {
                        *live.others.quiet.lock().unwrap() = None;
                        let status = status_of(&live);
                        *slot = Some(live);
                        drop(slot);
                        (self.inner.emit)(NotesEvent::Recorder(status));
                        return Ok(CallEndStop::Sounding);
                    }
                    Some(from) => (self.inner.saving_from(&live, now), live, from),
                },
            }
        };
        let origin = live.recorder.origin;
        let since = now.saturating_duration_since(origin).as_millis() as u64;
        let cut = cut_at(from, since, rules);
        let asked = cut.map_or(now, |at| origin + Duration::from_millis(at));
        let end_ms = now_ms - (now - asked).as_millis() as i64;
        self.end(live, asked, end_ms, cut);
        // Note R25: only once it stopped, so a stop cut short never says it stopped by itself.
        let why = StopFile {
            reason: StopReason::CallEnded,
        };
        match self.inner.store.save_stop(id, &why) {
            Ok(()) => (self.inner.emit)(NotesEvent::Changed(id.to_string())),
            Err(e) => log("could not save why a recording stopped", &[("error", &e)]),
        }
        Ok(CallEndStop::Stopped)
    }

    /// A confirmed ended call whose continuation is not authorized or ready ends at this instant, uncut. No
    /// samples already accepted into the old recording are lost to a speculative cut or an unauthorized next note.
    /// Like the existing guarded stop, never take a different note or a recording the user paused meanwhile.
    pub fn stop_running_whole(&self, id: &str, inferred: bool) -> Result<CallEndStop, ActionError> {
        let (asked, end_ms) = (Instant::now(), delia_store::now_ms());
        let (_ending, live) = {
            let mut slot = self.inner.recorder.lock().unwrap();
            match slot.take() {
                None => return Err(ActionError::NotRecording),
                Some(live)
                    if live.recorder.id != id
                        || live.recorder.paused()
                        || (inferred && live.recorder.paused_once) =>
                {
                    *slot = Some(live);
                    return Ok(CallEndStop::Refused);
                }
                Some(live) => (self.inner.saving_from(&live, asked), live),
            }
        };
        self.end(live, asked, end_ms, None);
        let why = StopFile {
            reason: StopReason::CallEnded,
        };
        match self.inner.store.save_stop(id, &why) {
            Ok(()) => (self.inner.emit)(NotesEvent::Changed(id.to_string())),
            Err(e) => log("could not save why a recording stopped", &[("error", &e)]),
        }
        Ok(CallEndStop::Stopped)
    }

    /// R36: how often the recording of `id` was paused; `None` when it is not the one running.
    pub fn pauses(&self, id: &str) -> Option<u32> {
        let slot = self.inner.recorder.lock().unwrap();
        slot.as_ref()
            .filter(|live| live.recorder.id == id)
            .map(|live| live.recorder.pauses)
    }

    /// Detection R5's continuation: a new note titled `title` starts recording while the recording of `id` goes on in
    /// the slot, so a Stop or a Pause meanwhile still reaches it; once the new devices are open, the two swap in one
    /// step, while that recording is still the slot's, not paused, or for an `inferred` stop never paused, and it then
    /// ends whole, so no moment of the call goes unrecorded between the two notes, which share the moment the devices
    /// took to open. `Refused` when the slot does not hold that recording so, before or at the swap; then, as when the
    /// new note cannot start, the recording goes on as it was.
    pub fn hand_over(
        &self,
        id: &str,
        inferred: bool,
        title: String,
        start_local: String,
    ) -> Result<HandOver, StartError> {
        let ours = |slot: &Option<Live>| {
            slot.as_ref()
                .filter(|live| {
                    live.recorder.id == id
                        && !live.recorder.paused()
                        && !(inferred && live.recorder.paused_once)
                })
                .map(|live| live.recorder.pauses)
        };
        // R36: a Pause between here and the swap, also one resumed since, gives the handover up.
        let Some(pauses) = ours(&self.inner.recorder.lock().unwrap()) else {
            return Ok(HandOver::Refused);
        };
        if self.inner.starting.swap(true, Ordering::SeqCst) {
            return Err(StartError::AlreadyRecording);
        }
        let opened = self.open_new(title, start_local);
        self.inner.starting.store(false, Ordering::SeqCst);
        let (begun, recorder, awake) = opened?;
        let new_id = begun.id().to_string();
        let (live, workers) = self.live_for(recorder, awake);
        let old = {
            let mut slot = self.inner.recorder.lock().unwrap();
            if ours(&slot) != Some(pauses) {
                drop(slot);
                let mut live = live;
                live.recorder.stop_tracks(Instant::now());
                self.inner.undo(&begun);
                // The new note was listed as it opened: it goes from the list too.
                self.inner
                    .notes
                    .lock()
                    .unwrap()
                    .retain(|n| n.header.id != new_id);
                (self.inner.emit)(NotesEvent::Changed(new_id));
                return Ok(HandOver::Refused);
            }
            // Its end is the moment of the swap, read under the slot's lock, so a Pause or Stop right after it, which
            // reaches the new recording, never leaves the old one more than it held then.
            let at = (Instant::now(), delia_store::now_ms());
            let old = slot.take();
            *slot = Some(live);
            old.map(|old| (self.inner.ending(), old, at))
        };
        self.spawn_workers(&new_id, workers);
        let _ending = old.map(|(ending, old, (now, now_ms))| {
            self.end(old, now, now_ms, None);
            ending
        });
        // Note R25: it stopped at its call's end.
        let why = StopFile {
            reason: StopReason::CallEnded,
        };
        match self.inner.store.save_stop(id, &why) {
            Ok(()) => (self.inner.emit)(NotesEvent::Changed(id.to_string())),
            Err(e) => log("could not save why a recording stopped", &[("error", &e)]),
        }
        Ok(HandOver::Started(new_id))
    }

    /// Recording R34: the recording of `id`, while it is that note's and not paused, stops whole after a long quiet,
    /// as Stop stops it, with why in its stop file (note R25); whether it stopped.
    /// The quiet is looked at again under the recorder's lock as it stops: no Pause or interruption since it was judged,
    /// and no sound waiting for the live transcript.
    pub fn stop_after_quiet(&self, id: &str, token: QuietToken) -> Result<bool, ActionError> {
        let (_ending, live) = {
            let mut slot = self.inner.recorder.lock().unwrap();
            let still = |live: &Live| {
                self.inner.live_takes.load(Ordering::SeqCst) == token.takes
                    && live.recorder.pauses == token.pauses
                    && live.recorder.live_quiet().is_some_and(|view| {
                        view.interruptions == token.interruptions
                            && view.lost == token.lost
                            && !view.audible
                    })
            };
            match slot.take() {
                None => return Err(ActionError::NotRecording),
                Some(live) if live.recorder.id != id || live.recorder.paused() || !still(&live) => {
                    *slot = Some(live);
                    return Ok(false);
                }
                Some(live) => (self.inner.saving_from(&live, Instant::now()), live),
            }
        };
        let (now, now_ms) = (Instant::now(), delia_store::now_ms());
        self.end(live, now, now_ms, None);
        let why = StopFile {
            reason: StopReason::Quiet,
        };
        match self.inner.store.save_stop(id, &why) {
            Ok(()) => (self.inner.emit)(NotesEvent::Changed(id.to_string())),
            Err(e) => log("could not save why a recording stopped", &[("error", &e)]),
        }
        Ok(true)
    }

    /// Ends a recording taken out of the recorder's slot at Stop's instant: its devices, its watch and live threads,
    /// its note saved processing, and its transcript queued.
    /// A `cut`, in ms on the timeline, also drops the live lines that end after it (detection R5).
    fn end(&self, mut live: Live, asked: Instant, end_ms: i64, cut: Option<u64>) {
        let _ = live.wake.send(());
        let _ = live.live_wake.send(());
        // R36, R40: a Stop took it out of the slot, so the controls say so, its time stopped at the Stop, until it is
        // saved; not one a continuation ended, which records in its place (`saving_from`), nor while a recording
        // started since is in the slot, which the controls show. Said at once, never after the watch: a report the
        // watch read before the Stop is behind this one (`seq`), and the watch reads none after it.
        let saving = {
            let slot = self.inner.recorder.lock().unwrap();
            let mut saving = self.inner.saving.lock().unwrap();
            saving
                .as_mut()
                .filter(|status| {
                    slot.is_none() && status.recording.as_ref() == Some(&live.recorder.id)
                })
                .map(|status| {
                    status.elapsed_ms = elapsed_at(&live, asked);
                    RecorderStatus {
                        seq: next_seq(),
                        ..status.clone()
                    }
                })
        };
        if let Some(status) = saving {
            (self.inner.emit)(NotesEvent::Recorder(status));
        }
        let statuses = live.recorder.stop_tracks(asked);
        if let Some(monitor) = live.monitor.take() {
            let _ = monitor.join();
        }
        if let Some(live_thread) = live.live.take() {
            let _ = live_thread.join();
        }
        let id = live.recorder.id.clone();
        // Note R29: before the note is saved, so whoever is told of that save finds it. Also with no place, when a
        // warning says sound may be missing: then none noticeable is.
        let losses = live.recorder.losses(asked);
        if !losses.is_empty() || statuses.iter().any(|s| !s.warnings.is_empty()) {
            let file = LossesFile { losses };
            if let Err(e) = self.inner.store.save_losses(&id, &file) {
                log(
                    "could not save where a recording lost sound",
                    &[("error", &e)],
                );
            }
        }
        let sources = statuses.iter().map(|s| s.info()).collect();
        // R47: its copy is owed, and its audio held, before its note is saved complete; in one step, so a copy made at
        // once releases its audio only once it is held.
        let title = self
            .inner
            .note(&id)
            .map(|note| note.title)
            .unwrap_or_default();
        {
            let mut held = self.inner.held.lock().unwrap();
            if (self.inner.owe_copy)(&id, &title) {
                held.insert(id.clone());
            }
        }
        self.inner.update(&id, |note| {
            // Detection R5: a line that ends past the cut goes whole in the same save, as the WAVs no longer hold its
            // last words and a line keeps no word's time; the final run decodes what the WAVs hold.
            if let Some(cut) = cut {
                note.lines.retain(|line| line.end_ms <= cut);
            }
            pin_stop(note, end_ms, sources)
        });
        self.inner.queue(runner::Job::Stop(id));
        {
            let mut saving = self.inner.saving.lock().unwrap();
            if saving.as_ref().and_then(|s| s.recording.as_ref()) == Some(&live.recorder.id) {
                *saving = None;
            }
        }
        // The recorder as it is now: none, or the recording a continuation started before this one ended.
        (self.inner.emit)(NotesEvent::Recorder(self.status()));
    }

    /// R36: closes both devices; the recording keeps its note and its timeline, and Stop still ends it. Pause while
    /// paused changes nothing. The one Pause of the app: every control that pauses calls it.
    pub fn pause(&self) -> Result<(), ActionError> {
        let mut slot = self.inner.recorder.lock().unwrap();
        let live = slot.as_mut().ok_or(ActionError::NotRecording)?;
        live.recorder.pause();
        drop(slot);
        (self.inner.emit)(NotesEvent::Recorder(self.status()));
        Ok(())
    }

    /// R36: reopens both sources on the same note and timeline; one that does not open is `unavailable` and the other
    /// records alone (R25), and R16 tries again. When neither opens, the recording stays paused and Resume is refused.
    /// Resume while recording changes nothing. The one Resume of the app: every control that resumes calls it.
    pub fn resume(&self) -> Result<(), ActionError> {
        // The controls say the Resume was taken while the devices open, which holds the recorder: the recording says it
        // from here to the end, so a report read in between, the watch's or a status, says it too.
        let (id, resuming) = {
            let mut slot = self.inner.recorder.lock().unwrap();
            let live = slot.as_mut().ok_or(ActionError::NotRecording)?;
            live.resuming = live.recorder.paused();
            (
                live.recorder.id.clone(),
                live.resuming.then(|| status_of(live)),
            )
        };
        if let Some(status) = resuming {
            (self.inner.emit)(NotesEvent::Recorder(status));
        }
        let mut slot = self.inner.recorder.lock().unwrap();
        let Some(live) = slot.as_mut().filter(|live| live.recorder.id == id) else {
            drop(slot);
            // A Stop taken since: its reports may have gone before the one above, which is not the last word.
            (self.inner.emit)(NotesEvent::Recorder(self.status()));
            return Err(ActionError::NotRecording);
        };
        let mut outcome = Ok(());
        if live.recorder.paused() {
            live.recorder.resume();
            if opened_sources(&live.recorder.statuses()).is_err() {
                live.recorder.pause();
                outcome = Err(ActionError::NoAudio);
            }
        }
        live.resuming = false;
        drop(slot);
        (self.inner.emit)(NotesEvent::Recorder(self.status()));
        outcome
    }

    /// Note R11: the user's My notes, in any state of the note. The note is saved before memory takes them, so a failed
    /// save keeps the note as it was. Every other writer changes only its own fields, so none undoes them.
    pub fn set_my_notes(&self, id: &str, text: String) -> Result<(), ActionError> {
        if self.inner.status(id).is_none() {
            return Err(ActionError::NoNote);
        }
        self.inner
            .update_saved(id, |note| {
                note.my_notes = text;
                true
            })
            .map_err(ActionError::SaveFailed)
    }

    /// Note R18: the note's title, in any state of the note, without its leading and trailing whitespace; a blank one
    /// changes nothing. Only the title changes, saved before memory takes it, so no other writer undoes it.
    pub fn rename(&self, id: &str, title: String) -> Result<(), ActionError> {
        if self.inner.status(id).is_none() {
            return Err(ActionError::NoNote);
        }
        let title = title.trim();
        if title.is_empty() {
            return Ok(());
        }
        self.inner
            .update_saved(id, |note| {
                let changed = note.title != title;
                note.title = title.to_string();
                changed
            })
            .map_err(ActionError::SaveFailed)
    }

    /// Note R18: `rename` made only while the note's title is still `expected`, compared and saved under the lock every
    /// change of the note takes, so a title the user typed meanwhile stays. Whether it changed the title.
    pub fn rename_if(&self, id: &str, expected: &str, title: String) -> Result<bool, ActionError> {
        if self.inner.status(id).is_none() {
            return Err(ActionError::NoNote);
        }
        let title = title.trim();
        let mut renamed = false;
        self.inner
            .update_saved(id, |note| {
                renamed = !title.is_empty() && note.title == expected && note.title != title;
                if renamed {
                    note.title = title.to_string();
                }
                renamed
            })
            .map_err(ActionError::SaveFailed)?;
        Ok(renamed)
    }

    /// Note R19: the name of one speaker of a ready note, in that note only, without its leading and trailing
    /// whitespace; an empty one is the name Delia gives by itself. No voice print and no other note changes.
    pub fn rename_speaker(&self, id: &str, speaker: &str, name: String) -> Result<(), ActionError> {
        let labels = self.inner.labels();
        self.edit_transcript(id, |note| {
            let speaker = note.speakers.iter_mut().find(|s| s.id == speaker)?;
            let name = match name.trim() {
                "" => automatic_name(speaker, &labels),
                typed => typed.to_string(),
            };
            let changed = speaker.name != name;
            speaker.name = name;
            Some(changed)
        })
    }

    /// Note R19: `from` and `into` are one person: `from`'s lines are `into`'s, and Undo is kept until the note's next
    /// merge, its next transcript or the quit.
    pub fn merge_speakers(&self, id: &str, from: &str, into: &str) -> Result<(), ActionError> {
        let labels = self.inner.labels();
        let mut undo = None;
        self.edit_transcript(id, |note| {
            let merged = merge(note, from, into, |s| named_by_delia(s, &labels))?;
            let name = note.speakers.iter().find(|s| s.id == into)?.name.clone();
            undo = Some((merged, name));
            Some(true)
        })?;
        if let Some(undo) = undo {
            self.inner.merged.lock().unwrap().insert(id.into(), undo);
        }
        Ok(())
    }

    /// Note R19: takes back the note's last merge, when it was of `from`: an earlier one's Undo takes back nothing.
    pub fn unmerge_speakers(&self, id: &str, from: &str) -> Result<(), ActionError> {
        let last = {
            let mut all = self.inner.merged.lock().unwrap();
            match all.get(id) {
                Some((merged, _)) if merged.gone() == from => all.remove(id),
                _ => None,
            }
        };
        let Some((merged, name)) = last else {
            return Err(ActionError::Changed);
        };
        let done = self.edit_transcript(id, |note| {
            unmerge(note, &merged, &name)?;
            Some(true)
        });
        if matches!(done, Err(ActionError::SaveFailed(_))) {
            // The note is as it was, so Undo can be asked for again.
            self.inner
                .merged
                .lock()
                .unwrap()
                .entry(id.into())
                .or_insert((merged, name));
        }
        done
    }

    /// Note R20: the words of one line of a ready note, the line with that id and start, without their leading and
    /// trailing whitespace; blank words keep the old ones. Only its text changes.
    pub fn edit_line(
        &self,
        id: &str,
        line: &str,
        start_ms: u64,
        text: String,
    ) -> Result<(), ActionError> {
        self.edit_transcript(id, |note| {
            let line = note
                .lines
                .iter_mut()
                .find(|l| l.id == line && l.start_ms == start_ms)?;
            let text = text.trim();
            let changed = !text.is_empty() && line.text != text;
            if changed {
                line.text = text.to_string();
            }
            Some(changed)
        })
    }

    /// Note R19, R20: a change of the transcript, taken only while the note is ready and no run of it is queued or
    /// running, both checked under the lock every change of the note takes, as the run builds the transcript again.
    /// `change` answers whether it changed anything, or `None` when the note has no speaker or line it names; either
    /// refusal is `Changed`. A change sets the note's edited, saved with it before memory takes it.
    fn edit_transcript(
        &self,
        id: &str,
        change: impl FnOnce(&mut Note) -> Option<bool>,
    ) -> Result<(), ActionError> {
        if self.inner.status(id).is_none() {
            return Err(ActionError::NoNote);
        }
        let mut refused = false;
        self.inner
            .update_saved(id, |note| {
                let open = note.status == NoteStatus::Ready && !self.inner.queued(id);
                match open.then(|| change(note)).flatten() {
                    Some(changed) => {
                        note.edited |= changed;
                        changed
                    }
                    None => {
                        refused = true;
                        false
                    }
                }
            })
            .map_err(ActionError::SaveFailed)?;
        if refused {
            return Err(ActionError::Changed);
        }
        Ok(())
    }

    /// Note R17: moves the note's whole folder away with `move_folder`, the Recycle Bin, under the lock every note change
    /// takes, so no save lands in it afterwards; the note then leaves the list. Refused for a note that records, that a
    /// recording is starting into, that is being transcribed or waits for a run; a move that fails keeps the note.
    pub fn trash(
        &self,
        id: &str,
        move_folder: impl FnOnce(&Path) -> io::Result<()>,
    ) -> Result<(), TrashError> {
        let recording = self
            .inner
            .recorder
            .lock()
            .unwrap()
            .as_ref()
            .map(|live| live.recorder.id.clone());
        let mut notes = self.inner.notes.lock().unwrap();
        let at = notes
            .iter()
            .position(|n| n.header.id == id)
            .ok_or(TrashError::NoNote)?;
        match notes[at].header.status {
            NoteStatus::Recording => return Err(TrashError::Recording),
            NoteStatus::Processing => return Err(TrashError::Writing),
            _ => {}
        }
        if recording.as_deref() == Some(id) || self.inner.starting.load(Ordering::SeqCst) {
            return Err(TrashError::Recording);
        }
        if self.inner.queued(id) {
            return Err(TrashError::Writing);
        }
        let folder = self
            .inner
            .store
            .note_folder(id)
            .map_err(TrashError::Failed)?;
        move_folder(&folder).map_err(TrashError::Failed)?;
        notes.remove(at);
        drop(notes);
        (self.inner.emit)(NotesEvent::Changed(id.to_string()));
        Ok(())
    }

    /// Recording R31: a ready note's audio, both of its files that are there, moved by `move_file`, as to the Recycle
    /// Bin, while nothing records or writes the note, which stays ready with its transcript; the app hears the note
    /// changed. A move that fails stops there: a file moved before it stays moved, as a sweep's deletion does.
    pub fn recycle_audio(
        &self,
        id: &str,
        mut move_file: impl FnMut(&Path) -> io::Result<()>,
    ) -> Result<(), TrashError> {
        let recording = self
            .inner
            .recorder
            .lock()
            .unwrap()
            .as_ref()
            .map(|live| live.recorder.id.clone());
        // Held while the files move, so no run of the note starts meanwhile.
        let notes = self.inner.notes.lock().unwrap();
        let note = notes
            .iter()
            .find(|n| n.header.id == id)
            .ok_or(TrashError::NoNote)?;
        match note.header.status {
            NoteStatus::Ready => {}
            NoteStatus::Recording | NoteStatus::Draft => return Err(TrashError::Recording),
            NoteStatus::Processing | NoteStatus::Failed => return Err(TrashError::Writing),
        }
        if recording.as_deref() == Some(id) {
            return Err(TrashError::Recording);
        }
        if self.inner.queued(id) {
            return Err(TrashError::Writing);
        }
        let mut outcome = Ok(());
        for kind in [SourceKind::Microphone, SourceKind::System] {
            let moved = self
                .inner
                .store
                .audio_entry(id, kind)
                .and_then(|entry| match entry {
                    AudioEntry::File(_) => move_file(&self.inner.store.audio_path(id, kind)),
                    _ => Ok(()),
                });
            if let Err(e) = moved {
                outcome = Err(TrashError::Failed(e));
                break;
            }
        }
        drop(notes);
        (self.inner.emit)(NotesEvent::Changed(id.to_string()));
        outcome
    }

    /// R31, R43: the audio budget and the days a ready note's audio is kept, as the user set them; the audio over
    /// either goes by a sweep on the runner, after the run under way, and the app hears of each note whose audio went.
    pub fn set_retention(&self, budget: u64, keep_days: Option<u32>) {
        *self.inner.retention.lock().unwrap() = (budget, keep_days);
        self.inner.queue(runner::Job::Sweep);
    }

    /// R47: the audio of these notes goes to the sweeps again, as their copies are made or no longer owed; a sweep
    /// follows when one was held.
    /// Never called while the settings or the copies' own state are locked: Stop holds the notes held while it owes a
    /// copy, which locks them.
    pub fn release_audio(&self, ids: &[String]) {
        let released = {
            let mut held = self.inner.held.lock().unwrap();
            // Every one is released, so no short cut.
            ids.iter().filter(|id| held.remove(id.as_str())).count() > 0
        };
        if released {
            self.inner.queue(runner::Job::Sweep);
        }
    }

    /// Setup R24: the names Delia gives in the language it shows from now on, to a speaker saved empty, a recording's
    /// live lines, a run's speakers and a draft's title; the names notes have are kept.
    pub fn set_labels(&self, labels: Labels) {
        *self.inner.labels.lock().unwrap() = labels;
    }

    /// Vocabulary R3: the user's vocabulary, which every run saving a note ready from now on writes its lines by.
    pub fn set_vocabulary(&self, entries: Vec<(String, String)>) {
        *self.inner.vocabulary.lock().unwrap() = entries;
    }

    /// R32: whether the note's audio is still in its folder, every source of it, ready to be transcribed again.
    pub fn audio_kept(&self, id: &str) -> bool {
        self.inner.audio_kept(id)
    }

    /// R31: whether any of the note's audio files is in its folder, as one a move or a sweep left of two.
    pub fn audio_left(&self, id: &str) -> bool {
        [SourceKind::Microphone, SourceKind::System]
            .into_iter()
            .any(|kind| {
                matches!(
                    self.inner.store.audio_entry(id, kind),
                    Ok(AudioEntry::File(_))
                )
            })
    }

    /// R32: transcribes a ready note again from its kept audio.
    pub fn retranscribe(&self, id: &str) -> Result<(), ActionError> {
        match self.inner.status(id) {
            // A second click while its first run waits or runs would decode the whole recording again.
            Some(NoteStatus::Ready) if self.inner.queued(id) => Err(ActionError::Changed),
            Some(NoteStatus::Ready) if self.audio_kept(id) => {
                if !self.inner.engines.installed() {
                    return Err(ActionError::ModelMissing);
                }
                self.inner.queue(runner::Job::Retranscribe(id.to_string()));
                Ok(())
            }
            Some(_) => Err(ActionError::Changed),
            None => Err(ActionError::NoNote),
        }
    }

    /// Runs a failed note again from its audio.
    pub fn retry(&self, id: &str) -> Result<(), ActionError> {
        match self.inner.status(id) {
            Some(NoteStatus::Failed) => {
                self.inner.queue(runner::Job::Retry(id.to_string()));
                Ok(())
            }
            Some(_) => Err(ActionError::Changed),
            None => Err(ActionError::NoNote),
        }
    }

    /// The newest line of a note held whole in memory, as a recording's newest live line, never waiting: `None` while
    /// another thread holds the notes, as a save does, and `Some(None)` with no line or for a note not held whole.
    pub fn newest_line(&self, id: &str) -> Option<Option<String>> {
        let notes = self.inner.notes.try_lock().ok()?;
        Some(
            notes
                .iter()
                .find(|n| n.header.id == id)
                .and_then(|held| held.whole.as_ref()?.lines.last())
                .map(|line| line.text.clone()),
        )
    }

    /// A note's status, from memory: `None` for no such note.
    pub fn note_status(&self, id: &str) -> Option<NoteStatus> {
        self.inner.status(id)
    }

    /// Whether a Record is under way, from the click until the start returns, after its recording's first report, or
    /// fails; never waits.
    pub fn starting(&self) -> bool {
        self.inner.starting.load(Ordering::SeqCst)
    }

    /// The louder source's level now, never waiting: `None` with no recording, and while the recorder is busy, as
    /// while a device reopens for up to `deviceAnswerMs` (R16). The pill's wave reads it on the window's thread.
    pub fn louder_level(&self) -> Option<f32> {
        let slot = self.inner.recorder.try_lock().ok()?;
        let live = slot.as_ref()?;
        Some(
            live.recorder
                .statuses()
                .iter()
                .fold(0.0_f32, |louder, source| louder.max(source.level)),
        )
    }

    pub fn status(&self) -> RecorderStatus {
        let slot = self.inner.recorder.lock().unwrap();
        match slot.as_ref() {
            Some(live) => status_of(live),
            // R36, R40: a recording whose Stop was taken, until it is saved, as it is now; else none.
            None => RecorderStatus {
                seq: next_seq(),
                ..self
                    .inner
                    .saving
                    .lock()
                    .unwrap()
                    .clone()
                    .unwrap_or_default()
            },
        }
    }

    /// R30: whether a note waits for the engine.
    pub fn waiting(&self, id: &str) -> bool {
        self.inner
            .waiting
            .lock()
            .unwrap()
            .iter()
            .any(|waiting| waiting == id)
    }

    /// R30: setup changed a model step. Once the engine is installed, every note waiting for it runs again from
    /// `stop`, in the order the notes began to wait.
    pub fn engines_changed(&self) {
        let ready: Vec<String> = {
            let mut waiting = self.inner.waiting.lock().unwrap();
            match self.inner.engines.installed() {
                true => waiting.drain(..).collect(),
                false => Vec::new(),
            }
        };
        for id in ready {
            (self.inner.emit)(NotesEvent::Changed(id.clone()));
            self.inner.queue(runner::Job::Stop(id));
        }
    }

    /// R45: a call started or ended; the run waits before its next chunk while one is on.
    pub fn set_call(&self, on: bool) {
        *self.inner.call.lock().unwrap() = on;
        self.inner.call_over.notify_all();
    }

    /// The runner's last progress report, for the note being transcribed.
    pub fn progress(&self) -> Option<Progress> {
        self.inner.last_progress.lock().unwrap().clone()
    }

    /// Waits until no note is queued or running. For tests and shutdown.
    pub fn wait_idle(&self, timeout: Duration) -> bool {
        let mut busy = self.inner.busy.lock().unwrap();
        let deadline = Instant::now() + timeout;
        while !busy.is_empty() {
            let now = Instant::now();
            if now >= deadline {
                return false;
            }
            let (guard, _) = self.inner.idle.wait_timeout(busy, deadline - now).unwrap();
            busy = guard;
        }
        true
    }
}

#[cfg(test)]
mod tests {
    use super::{
        ActionError, Begun, CallEndStop, Copies, Decoder, Engines, HandOver, Held, Labels, Live,
        Notes, Open, Opening, Power, Recorder, SpeechEngines, StartError, TrashError, Vouched,
        add_live_line, opened_sources, pin_stop, quiet_from, recorder, runner, vouch,
    };
    use delia_audio::{TrackStatus, WavWriter};
    use delia_core::clock::Instant;
    use delia_core::detection::Rules;
    use delia_core::note::{CaptureWarning, Language, Line, Note, NoteStatus, SourceKind};
    use delia_core::quiet::QuietClock;
    use delia_core::transcript::{TimedWord, Turn};
    use delia_store::note_file::parse_note;
    use delia_store::notes::NoteStore;
    use delia_store::stop_file::{StopFile, StopReason};
    use std::sync::atomic::{AtomicBool, AtomicUsize, Ordering};
    use std::sync::{Arc, mpsc};
    use std::time::Duration;

    /// R38: counts the power requests taken and ended, and holds none.
    #[derive(Default)]
    struct Counted {
        taken: AtomicUsize,
        ended: Arc<AtomicUsize>,
    }

    struct Ends(Arc<AtomicUsize>);

    impl Drop for Ends {
        fn drop(&mut self) {
            self.0.fetch_add(1, Ordering::SeqCst);
        }
    }

    impl Power for Counted {
        fn keep_awake(&self) -> Box<dyn Send> {
            self.taken.fetch_add(1, Ordering::SeqCst);
            Box::new(Ends(Arc::clone(&self.ended)))
        }
    }

    impl Counted {
        /// (taken, ended).
        fn counts(&self) -> (usize, usize) {
            (
                self.taken.load(Ordering::SeqCst),
                self.ended.load(Ordering::SeqCst),
            )
        }
    }

    fn track(kind: SourceKind, connected: bool) -> TrackStatus {
        TrackStatus {
            kind,
            connected,
            device: String::new(),
            devices: Vec::new(),
            level: 0.0,
            received: false,
            peak_seen: 0.0,
            warnings: if connected {
                Vec::new()
            } else {
                vec![CaptureWarning::Unavailable]
            },
            stand_in: None,
        }
    }

    // spec: recording R25
    #[test]
    fn a_recording_needs_one_source_open_and_keeps_the_other_as_unavailable() {
        let neither = [
            track(SourceKind::Microphone, false),
            track(SourceKind::System, false),
        ];
        assert_eq!(opened_sources(&neither), Err(StartError::NoAudio));
        let mic_only = [
            track(SourceKind::Microphone, true),
            track(SourceKind::System, false),
        ];
        let sources = opened_sources(&mic_only).unwrap();
        assert_eq!(sources.len(), 2);
        assert!(sources[0].warnings.is_empty());
        assert_eq!(sources[1].warnings, [CaptureWarning::Unavailable]);
    }

    // spec: recording R11
    #[test]
    fn a_stopped_note_is_processing_while_it_waits_for_the_runner() {
        let mut note = Note {
            id: "1".into(),
            title: "Call".into(),
            start_ms: 1000,
            end_ms: None,
            start_local: "2026-11-03 10:00".into(),
            status: NoteStatus::Recording,
            language: Language::Auto,
            error: None,
            my_notes: String::new(),
            edited: false,
            sources: Vec::new(),
            speakers: Vec::new(),
            lines: Vec::new(),
        };
        assert!(pin_stop(&mut note, 5000, Vec::new()));
        assert_eq!(note.status, NoteStatus::Processing);
        assert_eq!(note.end_ms, Some(5000));
    }

    // spec: recording R34 R35
    #[test]
    fn live_lines_go_in_by_their_start_and_only_while_recording() {
        let labels = Labels {
            me: "Me".into(),
            person: "Person {0}".into(),
            others: "Others".into(),
            call: vec!["Call · {0}".into()],
            names: vec![],
        };
        let line = |id: &str, speaker: &str, start_ms: u64| Line {
            id: id.into(),
            speaker: speaker.into(),
            start_ms,
            end_ms: start_ms + 500,
            text: "hello".into(),
        };
        let mut note = Note {
            id: "1".into(),
            title: "Call".into(),
            start_ms: 1000,
            end_ms: None,
            start_local: "2026-11-03 10:00".into(),
            status: NoteStatus::Recording,
            language: Language::Auto,
            error: None,
            my_notes: String::new(),
            edited: false,
            sources: Vec::new(),
            speakers: Vec::new(),
            lines: Vec::new(),
        };
        // The computer's stretch ended on a pause at 3 s; the microphone's, from 0 s, reached the limit later.
        assert!(add_live_line(
            &mut note,
            line("live-1", "others", 3000),
            &labels
        ));
        assert!(add_live_line(&mut note, line("live-2", "me", 0), &labels));
        assert!(add_live_line(
            &mut note,
            line("live-3", "others", 3000),
            &labels
        ));
        let order: Vec<&str> = note.lines.iter().map(|l| l.id.as_str()).collect();
        assert_eq!(order, ["live-2", "live-1", "live-3"]);
        let speakers: Vec<(&str, &str, bool)> = note
            .speakers
            .iter()
            .map(|s| (s.id.as_str(), s.name.as_str(), s.is_me))
            .collect();
        assert_eq!(speakers, [("me", "Me", true), ("others", "Others", false)]);

        note.status = NoteStatus::Processing;
        assert!(!add_live_line(
            &mut note,
            line("live-4", "me", 9000),
            &labels
        ));
        assert_eq!(note.lines.len(), 3, "no live line once the note is stopped");
    }

    // spec: note R11
    #[test]
    fn my_notes_typed_while_recording_survive_live_lines_and_stop() {
        let root = std::env::temp_dir().join(format!("delia-notes-lib-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&root);
        let labels = Labels {
            me: "Me".into(),
            person: "Person {0}".into(),
            others: "Others".into(),
            call: vec!["Call · {0}".into()],
            names: vec![],
        };
        let notes = Notes::open(
            NoteStore::at(root.join("notes")).unwrap(),
            Arc::new(SpeechEngines {
                models_dir: root.join("models"),
            }),
            Arc::new(Counted::default()),
            labels.clone(),
            u64::MAX,
            Arc::new(|_| ()),
        );
        // A recording as `start` makes it, without opening devices: saved, then first in the list.
        let inner = &notes.inner;
        let id = inner.store.create(1000).unwrap();
        let recording = Note {
            id: id.clone(),
            title: "Call".into(),
            start_ms: 1000,
            end_ms: None,
            start_local: "2026-11-03 10:00".into(),
            status: NoteStatus::Recording,
            language: Language::Auto,
            error: None,
            my_notes: String::new(),
            edited: false,
            sources: Vec::new(),
            speakers: Vec::new(),
            lines: Vec::new(),
        };
        inner.store.save(&recording).unwrap();
        inner
            .notes
            .lock()
            .unwrap()
            .insert(0, Held::new(recording, true));

        // Typing, the live transcript and Stop take turns on the note.
        notes.set_my_notes(&id, "Agenda".into()).unwrap();
        let line = Line {
            id: "live-1".into(),
            speaker: "me".into(),
            start_ms: 0,
            end_ms: 900,
            text: "hello".into(),
        };
        inner.update(&id, |note| add_live_line(note, line, &labels));
        notes
            .set_my_notes(&id, "Agenda\n- Привет 😀".into())
            .unwrap();
        inner.update(&id, |note| pin_stop(note, 5000, Vec::new()));

        let note = notes.get(&id).unwrap();
        assert_eq!(note.my_notes, "Agenda\n- Привет 😀");
        assert_eq!(note.lines.len(), 1, "the live line stays");
        assert_eq!(note.status, NoteStatus::Processing, "Stop pinned");
        let file = std::fs::read(root.join("notes").join(&id).join("note.json")).unwrap();
        assert_eq!(parse_note(&file).unwrap(), note, "disk holds all three");
        drop(notes);
        let _ = std::fs::remove_dir_all(root);
    }

    /// Parakeet, installed or not as the switch says, and no diarizer; its decoder hears no words.
    struct Parakeet(AtomicBool);

    impl Engines for Parakeet {
        fn installed(&self) -> bool {
            self.0.load(Ordering::SeqCst)
        }
        fn decoder(&self) -> Result<Arc<dyn Decoder>, String> {
            Ok(Arc::new(NoWords))
        }
        fn diarizer_installed(&self) -> bool {
            false
        }
        fn diarize(&self, _: &[f32]) -> Result<Vec<Turn>, String> {
            Err("no diarizer".into())
        }
        fn embedding_model(&self) -> String {
            String::new()
        }
    }

    struct NoWords;

    impl Decoder for NoWords {
        fn decode(&self, _: &[f32], _: f64) -> Option<Vec<TimedWord>> {
            Some(Vec::new())
        }
    }

    fn notes_at(name: &str, engines: Arc<Parakeet>) -> (std::path::PathBuf, Notes) {
        let (root, notes, _) = counted_notes(name, engines, Recorder::start);
        (root, notes)
    }

    /// The notes with a power request that counts (R38), whose recordings open their sources with `open`.
    fn counted_notes(
        name: &str,
        engines: Arc<Parakeet>,
        open: Open,
    ) -> (std::path::PathBuf, Notes, Arc<Counted>) {
        let root = std::env::temp_dir().join(format!("delia-notes-{name}-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&root);
        let power = Arc::new(Counted::default());
        let notes = Notes::open_with(
            NoteStore::at(root.clone()).unwrap(),
            engines,
            Arc::clone(&power) as Arc<dyn Power>,
            Labels {
                me: "Me".into(),
                person: "Person {0}".into(),
                others: "Others".into(),
                call: vec!["Call · {0}".into(), "Llamada · {0}".into()],
                names: vec![],
            },
            Opening {
                retention_bytes: u64::MAX,
                vocabulary: Vec::new(),
                copies: Copies::default(),
            },
            Arc::new(|_| ()),
            open,
        );
        (root, notes, power)
    }

    /// What `start` leaves in the recorder's slot once a device opened, with no device opened and no watch or live
    /// thread (R25, R38).
    fn recording_in_slot(notes: &Notes) -> String {
        let inner = &notes.inner;
        let begun = inner.begin(recording(1_000), None).unwrap();
        let recorder = Recorder::start_with(&inner.store, begun.id(), |_| None).unwrap();
        inner.opened(&begun, Vec::new()).unwrap();
        let (wake, _) = mpsc::sync_channel(1);
        let (live_wake, _) = mpsc::sync_channel(1);
        *inner.recorder.lock().unwrap() = Some(Live {
            recorder,
            wake,
            monitor: None,
            live_wake,
            live: None,
            others: Arc::default(),
            resuming: false,
            _awake: inner.power.keep_awake(),
        });
        begun.id().to_string()
    }

    /// Record, as the window calls it.
    fn record(notes: &Notes) -> Result<String, StartError> {
        notes.start("Call".into(), "2026-11-07 10:00".into(), None)
    }

    // spec: recording R25 R38
    #[test]
    fn a_start_that_fails_ends_its_power_request() {
        // The note's WAV can't be created.
        let (root, notes, power) = counted_notes(
            "power-io",
            Arc::new(Parakeet(AtomicBool::new(false))),
            |_, _| Err(std::io::Error::other("no WAV")),
        );
        assert!(matches!(record(&notes), Err(StartError::Io(_))));
        assert_eq!(power.counts(), (1, 1), "a failed start");
        assert_eq!(notes.list().0.len(), 0);
        drop(notes);
        let _ = std::fs::remove_dir_all(root);
    }

    // spec: recording R25 R38
    #[test]
    fn a_start_with_neither_device_ends_its_power_request() {
        let (root, notes, power) = counted_notes(
            "power-no-audio",
            Arc::new(Parakeet(AtomicBool::new(false))),
            |store, id| Recorder::start_with(store, id, |_| None),
        );
        assert_eq!(record(&notes), Err(StartError::NoAudio));
        assert_eq!(power.counts(), (1, 1), "both devices failing");
        assert_eq!(notes.list().0.len(), 0);
        drop(notes);
        let _ = std::fs::remove_dir_all(root);
    }

    // spec: recording R38 note R25. Quit is the shell's `notes.stop()` on ExitRequested (apps/windows/shell/src/lib.rs).
    #[test]
    fn stop_and_quit_while_recording_end_the_power_request_once() {
        let (root, notes, power) = counted_notes(
            "power-stop",
            Arc::new(Parakeet(AtomicBool::new(false))),
            |store, id| Recorder::start_with(store, id, |_| None),
        );
        let id = recording_in_slot(&notes);
        assert_eq!(power.counts(), (1, 0), "held while recording");
        assert_eq!(record(&notes), Err(StartError::AlreadyRecording));
        assert_eq!(power.counts(), (1, 0), "Record while recording takes none");

        // A live line whose last word ends a moment past Stop's instant, as its rounding can give.
        let labels = notes.inner.labels();
        let late = Line {
            id: "live-1".into(),
            speaker: "me".into(),
            start_ms: 0,
            end_ms: 3_600_000,
            text: "hello".into(),
        };
        notes
            .inner
            .update(&id, |note| add_live_line(note, late, &labels));
        notes.stop().unwrap();
        assert_eq!(
            notes.get(&id).unwrap().lines.len(),
            1,
            "a Stop by hand cuts no live line"
        );
        assert_eq!(power.counts(), (1, 1), "Stop, as Quit while recording");
        assert_eq!(
            notes.store().read_stop(&id).unwrap(),
            None,
            "note R25: Stop by hand keeps no reason"
        );
        assert_eq!(notes.stop(), Err(ActionError::NotRecording));
        assert_eq!(power.counts(), (1, 1), "a second Stop ends nothing more");
        assert_eq!(notes.get(&id).unwrap().status, NoteStatus::Processing);
        assert!(notes.wait_idle(Duration::from_secs(30)));
        drop(notes);
        let _ = std::fs::remove_dir_all(root);
    }

    // spec: note R29
    #[test]
    fn a_recording_with_no_device_keeps_that_both_sources_missed_all_of_it() {
        let (root, notes, _) = counted_notes(
            "losses",
            Arc::new(Parakeet(AtomicBool::new(false))),
            |store, id| Recorder::start_with(store, id, |_| None),
        );
        let id = recording_in_slot(&notes);
        assert_eq!(notes.store().read_losses(&id).unwrap(), None);
        std::thread::sleep(Duration::from_millis(300));
        notes.stop().unwrap();
        let losses = notes.store().read_losses(&id).unwrap().unwrap().losses;
        let sources: Vec<SourceKind> = losses.iter().map(|loss| loss.source).collect();
        assert_eq!(sources, [SourceKind::Microphone, SourceKind::System]);
        assert!(losses.iter().all(|l| l.length_ms >= 200), "{losses:?}");
        assert!(notes.wait_idle(Duration::from_secs(30)));
        drop(notes);
        let _ = std::fs::remove_dir_all(root);
    }

    // spec: detection R5
    #[test]
    fn detections_stop_ends_only_its_own_recording_while_it_runs() {
        let (root, notes, _) = counted_notes(
            "stop-running",
            Arc::new(Parakeet(AtomicBool::new(false))),
            |store, id| Recorder::start_with(store, id, |_| None),
        );
        let rules = call_end(0, 0);
        assert_eq!(
            notes.stop_running_at("n1", Instant::now(), false, &rules),
            Err(ActionError::NotRecording)
        );
        let id = recording_in_slot(&notes);
        assert_eq!(
            notes.stop_running_at("another", Instant::now(), false, &rules),
            Ok(CallEndStop::Refused),
            "another note's recording"
        );
        notes.pause().unwrap();
        assert_eq!(
            notes.stop_running_at(&id, Instant::now(), false, &rules),
            Ok(CallEndStop::Refused),
            "a paused one"
        );
        assert_eq!(notes.status().recording.as_deref(), Some(id.as_str()));
        notes.stop().unwrap();
        assert!(notes.wait_idle(Duration::from_secs(30)));
        let id = recording_in_slot(&notes);
        assert_eq!(
            notes.stop_running_at(&id, Instant::now(), false, &rules),
            Ok(CallEndStop::Stopped)
        );
        assert_eq!(notes.status().recording, None);
        assert_eq!(notes.get(&id).unwrap().status, NoteStatus::Processing);
        assert!(notes.wait_idle(Duration::from_secs(30)));
        drop(notes);
        let _ = std::fs::remove_dir_all(root);
    }

    // spec: detection R5
    #[test]
    fn an_unapproved_continuation_finishes_only_the_old_unpaused_note_uncut() {
        let (root, notes, _) = counted_notes(
            "stop-whole-unapproved-continuation",
            Arc::new(Parakeet(AtomicBool::new(false))),
            |store, id| Recorder::start_with(store, id, |_| None),
        );
        assert_eq!(
            notes.stop_running_whole("none", false),
            Err(ActionError::NotRecording)
        );
        let id = recording_in_slot(&notes);
        notes.set_my_notes(&id, "Keep the agenda".into()).unwrap();
        assert_eq!(notes.pauses("other"), None);
        assert_eq!(notes.pauses(&id), Some(0));
        assert_eq!(
            notes.stop_running_whole("other", false),
            Ok(CallEndStop::Refused)
        );
        notes.pause().unwrap();
        assert_eq!(notes.pauses(&id), Some(1));
        assert_eq!(
            notes.stop_running_whole(&id, false),
            Ok(CallEndStop::Refused)
        );
        notes.stop().unwrap();
        assert!(notes.wait_idle(Duration::from_secs(30)));
        let id = recording_in_slot(&notes);
        notes.set_my_notes(&id, "Keep the agenda".into()).unwrap();
        notes
            .inner
            .recorder
            .lock()
            .unwrap()
            .as_mut()
            .unwrap()
            .recorder
            .paused_once = true;
        assert_eq!(
            notes.stop_running_whole(&id, true),
            Ok(CallEndStop::Refused)
        );
        assert_eq!(
            notes.stop_running_whole(&id, false),
            Ok(CallEndStop::Stopped)
        );
        assert_eq!(notes.status().recording, None);
        assert_eq!(notes.get(&id).unwrap().status, NoteStatus::Processing);
        assert_eq!(notes.get(&id).unwrap().my_notes, "Keep the agenda");
        assert!(notes.wait_idle(Duration::from_secs(30)));
        drop(notes);
        let _ = std::fs::remove_dir_all(root);
    }

    // spec: detection R5. A continuation takes over only the slot's unpaused recording of its note, and one whose new
    // note cannot start leaves that recording in the slot, going on as it was. Its swap itself needs devices: the
    // owner checks it on the PC.
    #[test]
    fn a_continuation_leaves_the_recording_going_on_when_it_is_refused_or_cannot_start() {
        let (root, notes, _) = counted_notes(
            "hand-over",
            Arc::new(Parakeet(AtomicBool::new(false))),
            |store, id| Recorder::start_with(store, id, |_| None),
        );
        let take = |id: &str, inferred| {
            notes.hand_over(
                id,
                inferred,
                "Chrome · 11-30 10:00".into(),
                "2026-11-30 10:00".into(),
            )
        };
        assert_eq!(take("n1", false), Ok(HandOver::Refused), "no recording");
        let id = recording_in_slot(&notes);
        let listed = notes.list().0.len();
        assert_eq!(
            take("another", false),
            Ok(HandOver::Refused),
            "another note's"
        );
        notes
            .inner
            .recorder
            .lock()
            .unwrap()
            .as_mut()
            .unwrap()
            .recorder
            .paused_once = true;
        assert_eq!(
            take(&id, true),
            Ok(HandOver::Refused),
            "an inferred stop of one paused once"
        );
        // No device opens here, so the new note cannot start: none is left, and the recording goes on.
        assert_eq!(take(&id, false), Err(StartError::NoAudio));
        assert_eq!(notes.status().recording.as_deref(), Some(id.as_str()));
        assert_eq!(notes.list().0.len(), listed, "the new note is undone");
        assert!(notes.store().read_stop(&id).unwrap().is_none());
        notes.pause().unwrap();
        assert_eq!(take(&id, false), Ok(HandOver::Refused), "a paused one");
        notes.stop().unwrap();
        assert!(notes.wait_idle(Duration::from_secs(30)));
        drop(notes);
        let _ = std::fs::remove_dir_all(root);
    }

    /// The milliseconds a source's WAV of `id` holds.
    fn wav_ms(notes: &Notes, id: &str) -> u64 {
        let wav = notes.inner.store.audio_path(id, SourceKind::Microphone);
        delia_audio::wav_len(&wav).unwrap() as u64 * 1000 / u64::from(delia_audio::SAMPLE_RATE)
    }

    // spec: detection R5 recording R13 R35 note R25
    #[test]
    fn a_stop_at_the_calls_end_cuts_the_note_back_and_drops_the_live_lines_after_it() {
        let (root, notes, _) = counted_notes(
            "stop-at",
            Arc::new(Parakeet(AtomicBool::new(false))),
            |store, id| Recorder::start_with(store, id, |_| None),
        );
        let id = recording_in_slot(&notes);
        let origin = notes
            .inner
            .recorder
            .lock()
            .unwrap()
            .as_ref()
            .unwrap()
            .recorder
            .origin;
        // The wall clock of the origin, read once: the note's end is pinned to it, not to how long this test took.
        let origin_ms =
            delia_store::now_ms() - Instant::now().duration_since(origin).as_millis() as i64;
        let line = |n: u32, start_ms: u64| Line {
            id: format!("live-{n}"),
            speaker: "others".into(),
            start_ms,
            end_ms: start_ms + 100,
            text: "hello".into(),
        };
        let labels = notes.inner.labels();
        notes
            .inner
            .update(&id, |note| add_live_line(note, line(1, 100), &labels));
        notes
            .inner
            .update(&id, |note| add_live_line(note, line(2, 500), &labels));
        // A line from 250 to 350 ms, across the cut: its words past the cut are gone from the WAV too.
        notes
            .inner
            .update(&id, |note| add_live_line(note, line(3, 250), &labels));
        notes
            .set_my_notes(&id, "typed after the call".into())
            .unwrap();
        std::thread::sleep(Duration::from_millis(900));
        assert_eq!(
            notes.stop_running_at(
                &id,
                origin + Duration::from_millis(300),
                false,
                &call_end(0, 0)
            ),
            Ok(CallEndStop::Stopped)
        );
        let note = notes.get(&id).unwrap();
        let lines: Vec<&str> = note.lines.iter().map(|l| l.id.as_str()).collect();
        assert_eq!(
            lines,
            ["live-1"],
            "the live lines after the cut and across it are gone"
        );
        assert_eq!(note.my_notes, "typed after the call", "My notes stay");
        let off = note.end_ms.unwrap() - (origin_ms + 300);
        assert!(off.abs() <= 50, "the note ends at the cut, {off} ms off");
        let wav = wav_ms(&notes, &id);
        assert!((250..=350).contains(&wav), "the WAV runs {wav} ms");
        assert_eq!(
            notes.store().read_stop(&id).unwrap(),
            Some(StopFile {
                reason: StopReason::CallEnded
            }),
            "note R25: why it stopped is kept beside the note"
        );
        assert!(notes.wait_idle(Duration::from_secs(30)));
        drop(notes);
        let _ = std::fs::remove_dir_all(root);
    }

    /// Detection R5's cut with `margin_ms` and a floor of `floor_ms`.
    fn call_end(margin_ms: u64, floor_ms: u64) -> Rules {
        Rules {
            sustain_ms: 0,
            grace_ms: 0,
            margin_ms,
            floor_ms,
            call_min_ms: 0,
            call_end_quiet_ms: 0,
            apps: Vec::new(),
        }
    }

    /// The recorder's origin of the recording in the slot.
    fn origin(notes: &Notes) -> Instant {
        notes
            .inner
            .recorder
            .lock()
            .unwrap()
            .as_ref()
            .unwrap()
            .recorder
            .origin
    }

    // spec: detection R5
    #[test]
    fn a_let_go_before_the_recording_keeps_it_whole_also_when_the_margin_ends_inside_it() {
        let (root, notes, _) = counted_notes(
            "stop-before",
            Arc::new(Parakeet(AtomicBool::new(false))),
            |store, id| Recorder::start_with(store, id, |_| None),
        );
        let id = recording_in_slot(&notes);
        // The app let go 50 ms before Record; its let-go plus the margin falls 250 ms into the recording.
        let left = origin(&notes) - Duration::from_millis(50);
        std::thread::sleep(Duration::from_millis(400));
        assert_eq!(
            notes.stop_running_at(&id, left, false, &call_end(300, 0)),
            Ok(CallEndStop::Stopped)
        );
        let wav = wav_ms(&notes, &id);
        assert!(
            wav >= 350,
            "the WAV runs {wav} ms: the recording is kept whole"
        );
        assert!(notes.wait_idle(Duration::from_secs(30)));
        drop(notes);
        let _ = std::fs::remove_dir_all(root);
    }

    // spec: detection R5
    #[test]
    fn a_cut_that_would_keep_less_than_the_floor_keeps_the_recording_whole() {
        let (root, notes, _) = counted_notes(
            "stop-floor",
            Arc::new(Parakeet(AtomicBool::new(false))),
            |store, id| Recorder::start_with(store, id, |_| None),
        );
        let id = recording_in_slot(&notes);
        // Record a moment after the app let go: the cut would keep 200 ms, under the floor of 500.
        let left = origin(&notes) + Duration::from_millis(100);
        std::thread::sleep(Duration::from_millis(800));
        assert_eq!(
            notes.stop_running_at(&id, left, false, &call_end(100, 500)),
            Ok(CallEndStop::Stopped)
        );
        let wav = wav_ms(&notes, &id);
        assert!(
            wav >= 750,
            "the WAV runs {wav} ms: the recording is kept whole"
        );
        assert!(notes.wait_idle(Duration::from_secs(30)));
        drop(notes);
        let _ = std::fs::remove_dir_all(root);
    }

    // spec: detection R2 R5
    #[test]
    fn the_computers_quiet_is_vouched_only_while_none_of_its_sound_waits_to_be_decoded() {
        let view = |examined, audible, breaks| {
            Some(recorder::OthersView {
                examined,
                lost: 0,
                pending: 0,
                audible,
                breaks,
            })
        };
        let (mut clock, mut seen) = (QuietClock::default(), (0, Some(1)));
        clock.spoke(1_000);
        let mut look = |view, pauses, now| {
            vouch(&mut clock, &mut seen, view, pauses, now)
                .map(|vouched| (vouched.since, vouched.examined))
        };
        assert_eq!(
            look(view(70_000, false, Some(1)), 0, 71_000),
            Some((1_000, 70_000))
        );
        assert_eq!(
            look(view(70_000, true, Some(1)), 0, 71_000),
            None,
            "speech may wait to be decoded"
        );
        // Its source goes, as turned off: the quiet starts there, and goes on however long it stays gone.
        assert_eq!(look(view(72_000, false, None), 0, 72_000), None);
        assert_eq!(
            look(view(140_000, false, None), 0, 140_000),
            Some((72_000, 140_000))
        );
        // Back: again from there. A Pause too, from its last look.
        assert_eq!(look(view(141_000, false, Some(2)), 0, 141_000), None);
        assert_eq!(look(None, 1, 150_000), None);
        assert_eq!(look(view(160_000, false, Some(3)), 1, 160_000), None);
        assert_eq!(
            look(view(170_000, false, Some(3)), 1, 170_000),
            Some((160_000, 170_000))
        );
    }

    // spec: detection R2 R5
    #[test]
    fn a_source_gone_never_holds_a_calls_end_for_ever() {
        let (root, notes, _) = counted_notes(
            "others-gone",
            Arc::new(Parakeet(AtomicBool::new(false))),
            |store, id| Recorder::start_with(store, id, |_| None),
        );
        recording_in_slot(&notes);
        std::thread::sleep(Duration::from_millis(50));
        {
            let mut slot = notes.inner.recorder.lock().unwrap();
            let recorder = &mut slot.as_mut().unwrap().recorder;
            assert!(recorder.live_quiet().is_none(), "R34 keeps its own rule");
            let view = recorder.others_view().unwrap();
            assert!(view.examined >= 50 && !view.audible && view.breaks.is_none());
            recorder.set_call_sound(false);
            assert_eq!(recorder.others_view().unwrap().breaks, None, "turned off");
            recorder.pause();
            assert!(recorder.others_view().is_none(), "a Pause");
        }
        notes.stop().unwrap();
        assert!(notes.wait_idle(Duration::from_secs(30)));
        drop(notes);
        let _ = std::fs::remove_dir_all(root);
    }

    // spec: detection R2 R5
    #[test]
    fn a_stop_takes_the_computers_quiet_only_as_last_vouched_and_cuts_after_its_newest_speech() {
        let view = recorder::OthersView {
            examined: 191_000,
            lost: 0,
            pending: 0,
            audible: false,
            breaks: Some(1),
        };
        let vouched = Vouched {
            since: 100_000,
            examined: 170_000,
            pauses: 0,
            breaks: Some(1),
        };
        assert_eq!(
            quiet_from(&view, vouched, 0, 100_000, 60_000),
            Some(100_000)
        );
        // Speech decoded since the stop was decided ended at 130 s, quiet to 191 s: cut after it, never at the let-go.
        let newer = Vouched {
            since: 130_000,
            examined: 191_000,
            ..vouched
        };
        assert_eq!(quiet_from(&view, newer, 0, 60_000, 60_000), Some(130_000));
        // A let-go before the recording cuts from the quiet's start.
        assert_eq!(quiet_from(&view, vouched, 0, -5_000, 60_000), Some(100_000));
        assert_eq!(
            quiet_from(&view, vouched, 0, 111_000, 60_000),
            None,
            "not yet quiet so long after the let-go"
        );
        assert_eq!(
            quiet_from(&view, vouched, 1, 100_000, 60_000),
            None,
            "a Pause since"
        );
        let interrupted = recorder::OthersView {
            breaks: None,
            ..view
        };
        assert_eq!(
            quiet_from(&interrupted, vouched, 0, 100_000, 60_000),
            None,
            "its source gone since"
        );
        let lost = recorder::OthersView {
            lost: 150_000,
            ..view
        };
        assert_eq!(
            quiet_from(&lost, vouched, 0, 100_000, 60_000),
            None,
            "audio never examined since"
        );
        let waiting = recorder::OthersView {
            audible: true,
            ..view
        };
        assert_eq!(
            quiet_from(&waiting, vouched, 0, 100_000, 60_000),
            None,
            "its sound waits to be decoded"
        );
    }

    // spec: detection R2 R5
    #[test]
    fn a_stop_that_waited_for_the_computers_quiet_looks_at_it_again_as_it_takes_the_recording() {
        let (root, notes, _) = counted_notes(
            "stop-quiet-again",
            Arc::new(Parakeet(AtomicBool::new(false))),
            |store, id| Recorder::start_with(store, id, |_| None),
        );
        let id = recording_in_slot(&notes);
        {
            let slot = notes.inner.recorder.lock().unwrap();
            let live = slot.as_ref().unwrap();
            live.others.lines.store(2, Ordering::Relaxed);
            *live.others.quiet.lock().unwrap() = Some(Vouched {
                since: 1_000,
                examined: 70_000,
                pauses: 0,
                breaks: Some(1),
            });
        }
        let rules = Rules {
            call_end_quiet_ms: 60_000,
            ..call_end(0, 0)
        };
        // The live transcript cannot vouch for the quiet now, as with no device: the call may go on, and its quiet is
        // told again only once vouched for anew.
        assert_eq!(
            notes.stop_running_at(&id, origin(&notes), false, &rules),
            Ok(CallEndStop::Sounding)
        );
        assert_eq!(notes.status().recording.as_deref(), Some(id.as_str()));
        assert_eq!(notes.status().others_quiet, None);
        assert_eq!(notes.store().read_stop(&id).unwrap(), None);
        // A recording with no line of the computer's sound stops at the let-go, as before.
        notes
            .inner
            .recorder
            .lock()
            .unwrap()
            .as_ref()
            .unwrap()
            .others
            .lines
            .store(0, Ordering::Relaxed);
        assert_eq!(
            notes.stop_running_at(&id, origin(&notes), false, &rules),
            Ok(CallEndStop::Stopped)
        );
        assert!(notes.wait_idle(Duration::from_secs(30)));
        drop(notes);
        let _ = std::fs::remove_dir_all(root);
    }

    // spec: detection R5
    #[test]
    fn an_inferred_stop_leaves_a_recording_the_user_ever_paused_and_an_owned_one_stops() {
        let (root, notes, _) = counted_notes(
            "stop-paused-once",
            Arc::new(Parakeet(AtomicBool::new(false))),
            |store, id| Recorder::start_with(store, id, |_| None),
        );
        let id = recording_in_slot(&notes);
        // Paused and resumed after the detector decided, before its stop took the recorder.
        notes
            .inner
            .recorder
            .lock()
            .unwrap()
            .as_mut()
            .unwrap()
            .recorder
            .paused_once = true;
        let rules = call_end(0, 0);
        assert_eq!(
            notes.stop_running_at(&id, Instant::now(), true, &rules),
            Ok(CallEndStop::Refused),
            "a stop inferred from a call"
        );
        assert_eq!(notes.status().recording.as_deref(), Some(id.as_str()));
        assert_eq!(notes.store().read_stop(&id).unwrap(), None);
        assert_eq!(
            notes.stop_running_at(&id, Instant::now(), false, &rules),
            Ok(CallEndStop::Stopped),
            "the stop of a recording detection started"
        );
        assert!(notes.wait_idle(Duration::from_secs(30)));
        drop(notes);
        let _ = std::fs::remove_dir_all(root);
    }

    // spec: detection R5 note R25
    #[test]
    fn a_stop_at_the_calls_end_racing_a_pause_or_a_stop_by_hand_does_one_or_the_other() {
        let (root, notes, _) = counted_notes(
            "stop-race",
            Arc::new(Parakeet(AtomicBool::new(false))),
            |store, id| Recorder::start_with(store, id, |_| None),
        );
        let rules = call_end(0, 0);
        let call_ended = Some(StopFile {
            reason: StopReason::CallEnded,
        });
        // Each race starts with the recorder held, as a device reopening holds it, so both wait for it.
        for _ in 0..3 {
            let id = recording_in_slot(&notes);
            let left = origin(&notes) + Duration::from_millis(50);
            std::thread::sleep(Duration::from_millis(100));
            let held = notes.inner.recorder.lock().unwrap();
            let (stopped, paused) = std::thread::scope(|scope| {
                let stopping = scope.spawn(|| notes.stop_running_at(&id, left, false, &rules));
                let pausing = scope.spawn(|| notes.pause());
                std::thread::sleep(Duration::from_millis(50));
                drop(held);
                (stopping.join().unwrap(), pausing.join().unwrap())
            });
            match stopped {
                Ok(CallEndStop::Stopped) => {
                    assert_eq!(paused, Err(ActionError::NotRecording), "Pause found none");
                    assert_eq!(notes.status().recording, None);
                    assert_eq!(notes.store().read_stop(&id).unwrap(), call_ended);
                }
                Ok(CallEndStop::Refused) => {
                    assert_eq!(paused, Ok(()), "the Pause came first and the stop left it");
                    assert!(notes.status().paused);
                    assert_eq!(notes.store().read_stop(&id).unwrap(), None);
                    notes.stop().unwrap();
                }
                Ok(CallEndStop::Sounding) => panic!("no computer's sound to wait for"),
                Err(e) => panic!("the stop found no recording: {e:?}"),
            }
            assert!(notes.wait_idle(Duration::from_secs(30)));

            let id = recording_in_slot(&notes);
            let left = origin(&notes) + Duration::from_millis(50);
            std::thread::sleep(Duration::from_millis(100));
            let held = notes.inner.recorder.lock().unwrap();
            let (stopped, by_hand) = std::thread::scope(|scope| {
                let stopping = scope.spawn(|| notes.stop_running_at(&id, left, false, &rules));
                let stopping_by_hand = scope.spawn(|| notes.stop());
                std::thread::sleep(Duration::from_millis(50));
                drop(held);
                (stopping.join().unwrap(), stopping_by_hand.join().unwrap())
            });
            match (stopped, by_hand) {
                (Ok(CallEndStop::Stopped), Err(ActionError::NotRecording)) => {
                    assert_eq!(notes.store().read_stop(&id).unwrap(), call_ended);
                }
                (Err(ActionError::NotRecording), Ok(())) => {
                    assert_eq!(
                        notes.store().read_stop(&id).unwrap(),
                        None,
                        "a stop by hand keeps no reason"
                    );
                }
                other => panic!("both or neither stopped: {other:?}"),
            }
            assert_eq!(notes.status().recording, None);
            assert!(notes.wait_idle(Duration::from_secs(30)));
        }
        drop(notes);
        let _ = std::fs::remove_dir_all(root);
    }

    // spec: detection R5
    // spec: recording R34 detection R5
    #[test]
    fn the_recorder_reports_a_pause_once_made_and_the_computers_live_lines_and_quiet() {
        let (root, notes, _) = counted_notes(
            "reports",
            Arc::new(Parakeet(AtomicBool::new(false))),
            |store, id| Recorder::start_with(store, id, |_| None),
        );
        let id = recording_in_slot(&notes);
        let status = notes.status();
        assert!(!status.paused_once);
        assert_eq!(status.others_lines, 0);
        assert_eq!(status.others_quiet, None, "nothing vouched for yet");
        // Two live lines of the computer's sound, as the live thread counts them, and its quiet from 1 s, the
        // recording examined to 61 s.
        let others = Arc::clone(
            &notes
                .inner
                .recorder
                .lock()
                .unwrap()
                .as_ref()
                .unwrap()
                .others,
        );
        others.lines.fetch_add(2, Ordering::Relaxed);
        *others.quiet.lock().unwrap() = Some(Vouched {
            since: 1_000,
            examined: 61_000,
            pauses: 0,
            breaks: Some(1),
        });
        // A Pause; a Resume would open the default devices, which no test does.
        notes.pause().unwrap();
        let status = notes.status();
        assert!(status.paused_once, "a pause made once stays told");
        assert_eq!(status.others_lines, 2);
        let origin = origin(&notes);
        assert_eq!(
            status.others_quiet,
            Some((
                origin + Duration::from_secs(1),
                origin + Duration::from_secs(61)
            ))
        );
        assert_eq!(status.recording.as_deref(), Some(id.as_str()));
        notes.stop().unwrap();
        assert!(notes.wait_idle(Duration::from_secs(30)));
        drop(notes);
        let _ = std::fs::remove_dir_all(root);
    }

    // spec: recording R34
    #[test]
    fn a_live_line_is_told_alone_and_saved_with_the_ones_after_it() {
        let root = std::env::temp_dir().join(format!("delia-notes-line-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&root);
        let labels = || Labels {
            me: "Me".into(),
            person: "Person {0}".into(),
            others: "Others".into(),
            call: vec!["Call · {0}".into()],
            names: vec![],
        };
        let told = Arc::new(std::sync::Mutex::new(Vec::new()));
        let notes = Notes::open_with(
            NoteStore::at(root.clone()).unwrap(),
            Arc::new(Parakeet(AtomicBool::new(false))),
            Arc::new(Counted::default()) as Arc<dyn Power>,
            labels(),
            Opening {
                retention_bytes: u64::MAX,
                vocabulary: Vec::new(),
                copies: Copies::default(),
            },
            Arc::new({
                let told = Arc::clone(&told);
                move |event| match event {
                    super::NotesEvent::Changed(_) => told.lock().unwrap().push("changed".into()),
                    super::NotesEvent::Line(_, line) => told.lock().unwrap().push(line.id),
                    _ => {}
                }
            }),
            |store, id| Recorder::start_with(store, id, |_| None),
        );
        let id = recording_in_slot(&notes);
        told.lock().unwrap().clear();
        let on_disk = || notes.store().load(&id).unwrap().lines.len();
        for (n, start_ms) in [(1, 0), (2, 5_000), (3, 2_000)] {
            let line = Line {
                id: format!("live-{n}"),
                speaker: "me".into(),
                start_ms,
                end_ms: start_ms + 500,
                text: "Ship on Friday.".into(),
            };
            assert!(notes.inner.live_line(&id, line, &labels()));
        }
        // The first one brings the note's speakers, so the note is read again; the rest come alone.
        assert_eq!(*told.lock().unwrap(), ["changed", "live-2", "live-3"]);
        let ids: Vec<String> = notes
            .get(&id)
            .unwrap()
            .lines
            .into_iter()
            .map(|l| l.id)
            .collect();
        assert_eq!(ids, ["live-1", "live-3", "live-2"]);
        assert_eq!(on_disk(), 0, "no write at each line");
        notes.inner.save_live(&id);
        assert_eq!(on_disk(), 3);
        notes.stop().unwrap();
        assert!(notes.wait_idle(Duration::from_secs(30)));
        drop(notes);
        let _ = std::fs::remove_dir_all(root);
    }

    // spec: recording R22
    #[test]
    fn quit_waits_for_a_recording_a_stop_already_took() {
        let (root, notes, _) = counted_notes(
            "quit-saving",
            Arc::new(Parakeet(AtomicBool::new(false))),
            |store, id| Recorder::start_with(store, id, |_| None),
        );
        let id = recording_in_slot(&notes);
        assert!(!notes.is_ending());
        // The Stop is held while it saves, as by a slow device.
        let held = notes.inner.held.lock().unwrap();
        std::thread::scope(|scope| {
            let stopping = scope.spawn(|| notes.stop());
            while notes.status().recording.is_some() && !notes.status().saving {
                std::thread::sleep(Duration::from_millis(5));
            }
            assert_eq!(notes.stop(), Err(ActionError::NotRecording), "Quit's own");
            assert!(notes.is_ending());
            let waiting = scope.spawn(|| {
                notes.wait_ended();
                notes.get(&id).unwrap().status
            });
            std::thread::sleep(Duration::from_millis(50));
            assert!(!waiting.is_finished(), "it is not saved yet");
            drop(held);
            stopping.join().unwrap().unwrap();
            assert_ne!(waiting.join().unwrap(), NoteStatus::Recording);
        });
        assert!(!notes.is_ending());
        assert!(notes.wait_idle(Duration::from_secs(30)));
        drop(notes);
        let _ = std::fs::remove_dir_all(root);
    }

    // spec: recording R36 R40
    #[test]
    fn a_stop_says_the_recording_is_saving_with_its_time_stopped_until_it_ends() {
        let root = std::env::temp_dir().join(format!("delia-notes-saving-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&root);
        let told = Arc::new(std::sync::Mutex::new(Vec::new()));
        let notes = Notes::open_with(
            NoteStore::at(root.clone()).unwrap(),
            Arc::new(Parakeet(AtomicBool::new(false))),
            Arc::new(Counted::default()) as Arc<dyn Power>,
            Labels {
                me: "Me".into(),
                person: "Person {0}".into(),
                others: "Others".into(),
                call: vec!["Call · {0}".into()],
                names: vec![],
            },
            Opening {
                retention_bytes: u64::MAX,
                vocabulary: Vec::new(),
                copies: Copies::default(),
            },
            Arc::new({
                let told = Arc::clone(&told);
                move |event| {
                    if let super::NotesEvent::Recorder(status) = event {
                        told.lock().unwrap().push(status);
                    }
                }
            }),
            |store, id| Recorder::start_with(store, id, |_| None),
        );
        let id = recording_in_slot(&notes);
        notes.stop().unwrap();
        let told = told.lock().unwrap().clone();
        let [saving, ended] = told.as_slice() else {
            panic!("two reports, saving then ended: {told:?}");
        };
        assert_eq!(saving.recording.as_deref(), Some(id.as_str()));
        assert!(saving.saving && !saving.resuming);
        assert_eq!(ended.recording, None);
        assert!(!ended.saving);
        assert!(notes.wait_idle(Duration::from_secs(30)));
        drop(notes);
        let _ = std::fs::remove_dir_all(root);
    }

    /// Notes whose reports go to `told`, the app itself reachable from them through `app` once it is set.
    fn notes_telling(
        root: &std::path::Path,
        told: impl Fn(&Notes, super::RecorderStatus) + Send + Sync + 'static,
    ) -> Notes {
        let app = Arc::new(std::sync::OnceLock::<std::sync::Weak<super::Inner>>::new());
        let notes = Notes::open_with(
            NoteStore::at(root.to_path_buf()).unwrap(),
            Arc::new(Parakeet(AtomicBool::new(false))),
            Arc::new(Counted::default()) as Arc<dyn Power>,
            Labels {
                me: "Me".into(),
                person: "Person {0}".into(),
                others: "Others".into(),
                call: vec!["Call · {0}".into()],
                names: vec![],
            },
            Opening {
                retention_bytes: u64::MAX,
                vocabulary: Vec::new(),
                copies: Copies::default(),
            },
            Arc::new({
                let app = Arc::clone(&app);
                move |event| {
                    if let super::NotesEvent::Recorder(status) = event
                        && let Some(inner) = app.get().and_then(std::sync::Weak::upgrade)
                    {
                        told(&Notes { inner }, status);
                    }
                }
            }),
            |store, id| Recorder::start_with(store, id, |_| None),
        );
        app.set(Arc::downgrade(&notes.inner)).unwrap();
        notes
    }

    // spec: recording R36 R40
    #[test]
    fn a_saving_recording_keeps_the_time_of_its_stop_and_says_so_until_it_is_saved() {
        let root =
            std::env::temp_dir().join(format!("delia-notes-saving-time-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&root);
        let seen = Arc::new(std::sync::Mutex::new(Vec::new()));
        let notes = notes_telling(&root, {
            let seen = Arc::clone(&seen);
            // What the app says of the recorder while each report is told, as the window reads it at a note's change.
            move |notes, status| {
                let now = notes.status();
                seen.lock().unwrap().push((status, now));
            }
        });
        let id = recording_in_slot(&notes);
        // A Stop at 5 ms takes it out of the slot.
        let (live, asked) = {
            let mut slot = notes.inner.recorder.lock().unwrap();
            let live = slot.take().unwrap();
            let asked = live.recorder.origin + Duration::from_millis(5);
            notes.inner.saving_from(&live, asked);
            (live, asked)
        };
        // The recorder was busy well past the Stop's instant.
        std::thread::sleep(Duration::from_millis(40));
        notes.end(live, asked, delia_store::now_ms(), None);
        let seen = seen.lock().unwrap().clone();
        let [(saving, during), (ended, after)] = seen.as_slice() else {
            panic!("two reports, saving then ended: {seen:?}");
        };
        assert_eq!(saving.recording.as_deref(), Some(id.as_str()));
        assert!(saving.saving);
        assert_eq!(saving.elapsed_ms, 5);
        assert_eq!(during.recording.as_deref(), Some(id.as_str()));
        assert!(during.saving);
        assert_eq!(during.elapsed_ms, 5);
        assert_eq!((ended.recording.as_ref(), ended.saving), (None, false));
        assert_eq!((after.recording.as_ref(), after.saving), (None, false));
        assert!(notes.wait_idle(Duration::from_secs(30)));
        drop(notes);
        let _ = std::fs::remove_dir_all(root);
    }

    // spec: recording R36 R40
    #[test]
    fn a_recording_a_continuation_ended_never_says_it_is_saving_in_place_of_one_stopped() {
        let root =
            std::env::temp_dir().join(format!("delia-notes-saving-swap-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&root);
        let told = Arc::new(std::sync::Mutex::new(Vec::new()));
        let notes = notes_telling(&root, {
            let told = Arc::clone(&told);
            move |_, status| told.lock().unwrap().push(status)
        });
        let ended = recording_in_slot(&notes);
        // A continuation takes it out of the slot, and its new recording is stopped before the old one's end.
        let old = notes.inner.recorder.lock().unwrap().take().unwrap();
        let stopped = recording_in_slot(&notes);
        let live = {
            let mut slot = notes.inner.recorder.lock().unwrap();
            let live = slot.take().unwrap();
            notes.inner.saving_from(&live, Instant::now());
            live
        };
        notes.end(old, Instant::now(), delia_store::now_ms(), None);
        let during = notes.status();
        assert_eq!(during.recording.as_deref(), Some(stopped.as_str()));
        assert!(during.saving);
        assert!(
            told.lock()
                .unwrap()
                .iter()
                .all(|status| !(status.saving
                    && status.recording.as_deref() == Some(ended.as_str()))),
            "{told:?}"
        );
        notes.end(live, Instant::now(), delia_store::now_ms(), None);
        let last = told.lock().unwrap().last().cloned().unwrap();
        assert_eq!((last.recording, last.saving), (None, false));
        assert!(notes.wait_idle(Duration::from_secs(30)));
        drop(notes);
        let _ = std::fs::remove_dir_all(root);
    }

    // spec: recording R36 R40
    #[test]
    fn a_stop_says_saving_without_waiting_for_the_recorders_watch() {
        let root =
            std::env::temp_dir().join(format!("delia-notes-saving-first-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&root);
        let (saw, seen) = mpsc::channel();
        let notes = notes_telling(&root, move |_, status| {
            if status.saving {
                let _ = saw.send(());
            }
        });
        recording_in_slot(&notes);
        // The watch held up, as behind a slow save, until the Stop said Saving.
        let waited = Arc::new(AtomicBool::new(false));
        let watch = std::thread::spawn({
            let waited = Arc::clone(&waited);
            move || {
                let told = seen.recv_timeout(Duration::from_secs(10)).is_ok();
                waited.store(told, Ordering::SeqCst);
            }
        });
        notes
            .inner
            .recorder
            .lock()
            .unwrap()
            .as_mut()
            .unwrap()
            .monitor = Some(watch);
        notes.stop().unwrap();
        assert!(waited.load(Ordering::SeqCst));
        assert!(notes.wait_idle(Duration::from_secs(30)));
        drop(notes);
        let _ = std::fs::remove_dir_all(root);
    }

    // spec: recording R36 R40
    #[test]
    fn reports_are_ordered_as_read_under_the_recorders_lock() {
        let root =
            std::env::temp_dir().join(format!("delia-notes-report-order-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&root);
        let told = Arc::new(std::sync::Mutex::new(Vec::new()));
        let notes = notes_telling(&root, {
            let told = Arc::clone(&told);
            move |_, status| told.lock().unwrap().push(status)
        });
        recording_in_slot(&notes);
        notes.pause().unwrap();
        // A report read before the Resume, as a watch tick's, is behind every report the Resume makes.
        let before = notes.status();
        let _ = notes.resume();
        notes.stop().unwrap();
        let told = told.lock().unwrap().clone();
        let resuming = told.iter().find(|status| status.resuming).unwrap();
        assert!(before.seq < resuming.seq);
        assert!(
            told.windows(2).all(|pair| pair[0].seq < pair[1].seq),
            "{told:?}"
        );
        assert!(notes.wait_idle(Duration::from_secs(30)));
        drop(notes);
        let _ = std::fs::remove_dir_all(root);
    }

    // spec: recording R36 R40
    #[test]
    fn every_report_read_while_a_resume_opens_the_devices_says_so() {
        let root =
            std::env::temp_dir().join(format!("delia-notes-resume-held-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&root);
        let read = Arc::new(std::sync::Mutex::new(Vec::new()));
        let notes = notes_telling(&root, {
            let read = Arc::clone(&read);
            // A status read between the Resume's report and its devices opening, as the window's or a watch tick's.
            move |notes, status| {
                if status.resuming {
                    read.lock().unwrap().push(notes.status());
                }
            }
        });
        recording_in_slot(&notes);
        notes.pause().unwrap();
        // The test's recorder has no device to open again: the Resume is refused once it tried.
        assert_eq!(notes.resume(), Err(ActionError::NoAudio));
        let read = read.lock().unwrap().clone();
        assert_eq!(read.len(), 1, "{read:?}");
        assert!(read[0].resuming && read[0].paused, "{read:?}");
        assert!(!notes.status().resuming, "the Resume ended");
        notes.stop().unwrap();
        assert!(notes.wait_idle(Duration::from_secs(30)));
        drop(notes);
        let _ = std::fs::remove_dir_all(root);
    }

    // spec: recording R36 R40
    #[test]
    fn a_stopped_recording_never_says_it_is_saving_over_one_started_since() {
        let root =
            std::env::temp_dir().join(format!("delia-notes-saving-over-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&root);
        let told = Arc::new(std::sync::Mutex::new(Vec::new()));
        let notes = notes_telling(&root, {
            let told = Arc::clone(&told);
            move |_, status| told.lock().unwrap().push(status)
        });
        let stopped = recording_in_slot(&notes);
        // A Stop takes it out of the slot, and a Record starts another before the first one's end reports.
        let live = {
            let mut slot = notes.inner.recorder.lock().unwrap();
            let live = slot.take().unwrap();
            notes.inner.saving_from(&live, Instant::now());
            live
        };
        let started = recording_in_slot(&notes);
        notes.end(live, Instant::now(), delia_store::now_ms(), None);
        assert!(
            told.lock().unwrap().iter().all(|status| !status.saving),
            "{told:?}"
        );
        let last = told.lock().unwrap().last().cloned().unwrap();
        assert_eq!(last.recording.as_deref(), Some(started.as_str()));
        assert_ne!(stopped, started);
        notes.stop().unwrap();
        assert!(notes.wait_idle(Duration::from_secs(30)));
        drop(notes);
        let _ = std::fs::remove_dir_all(root);
    }

    // spec: recording R36
    #[test]
    fn a_resume_overtaken_by_a_stop_never_leaves_its_report_last() {
        let root =
            std::env::temp_dir().join(format!("delia-notes-resume-stop-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&root);
        let told = Arc::new(std::sync::Mutex::new(Vec::new()));
        let notes = notes_telling(&root, {
            let told = Arc::clone(&told);
            // A Stop taken and ended between the Resume's look at the recorder and its report.
            move |notes, status| {
                if status.resuming {
                    notes.stop().unwrap();
                }
                told.lock().unwrap().push(status);
            }
        });
        recording_in_slot(&notes);
        notes.pause().unwrap();
        assert_eq!(notes.resume(), Err(ActionError::NotRecording));
        let told = told.lock().unwrap().clone();
        assert!(told.iter().any(|status| status.resuming), "{told:?}");
        let last = told.last().unwrap();
        assert_eq!(
            (last.recording.as_ref(), last.resuming, last.saving),
            (None, false, false)
        );
        assert!(notes.wait_idle(Duration::from_secs(30)));
        drop(notes);
        let _ = std::fs::remove_dir_all(root);
    }

    // spec: recording R47
    #[test]
    fn a_stop_owes_the_calls_copy_and_holds_its_audio_before_its_note_is_saved_complete() {
        let root =
            std::env::temp_dir().join(format!("delia-notes-copy-owed-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&root);
        let asked = Arc::new(std::sync::Mutex::new(Vec::new()));
        let notes = Notes::open_with(
            NoteStore::at(root.clone()).unwrap(),
            Arc::new(Parakeet(AtomicBool::new(false))),
            Arc::new(Counted::default()) as Arc<dyn Power>,
            Labels {
                me: "Me".into(),
                person: "Person {0}".into(),
                others: "Others".into(),
                call: vec!["Call · {0}".into()],
                names: vec![],
            },
            Opening {
                retention_bytes: u64::MAX,
                vocabulary: Vec::new(),
                copies: Copies {
                    held: Vec::new(),
                    owe: Arc::new({
                        let (asked, root) = (Arc::clone(&asked), root.clone());
                        move |id, _| {
                            // Its note on the disk still says it records.
                            let file =
                                std::fs::read_to_string(root.join(id).join("note.json")).unwrap();
                            asked
                                .lock()
                                .unwrap()
                                .push((id.to_string(), file.contains("\"recording\"")));
                            true
                        }
                    }),
                },
            },
            Arc::new(|_| ()),
            |store, id| Recorder::start_with(store, id, |_| None),
        );
        let id = recording_in_slot(&notes);
        notes.stop().unwrap();
        assert_eq!(*asked.lock().unwrap(), vec![(id.clone(), true)]);
        assert!(notes.inner.held.lock().unwrap().contains(&id));
        notes.release_audio(std::slice::from_ref(&id));
        assert!(!notes.inner.held.lock().unwrap().contains(&id));
        assert!(notes.wait_idle(Duration::from_secs(30)));
        drop(notes);
        let _ = std::fs::remove_dir_all(root);
    }

    // spec: recording R47
    #[test]
    fn a_copy_made_as_soon_as_it_is_owed_never_leaves_its_audio_held() {
        let root =
            std::env::temp_dir().join(format!("delia-notes-copy-at-once-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&root);
        let app = Arc::new(std::sync::OnceLock::<std::sync::Weak<super::Inner>>::new());
        let copier = Arc::new(std::sync::Mutex::new(None));
        let notes = Notes::open_with(
            NoteStore::at(root.clone()).unwrap(),
            Arc::new(Parakeet(AtomicBool::new(false))),
            Arc::new(Counted::default()) as Arc<dyn Power>,
            Labels {
                me: "Me".into(),
                person: "Person {0}".into(),
                others: "Others".into(),
                call: vec!["Call · {0}".into()],
                names: vec![],
            },
            Opening {
                retention_bytes: u64::MAX,
                vocabulary: Vec::new(),
                copies: Copies {
                    held: Vec::new(),
                    owe: Arc::new({
                        let (app, copier) = (Arc::clone(&app), Arc::clone(&copier));
                        move |id, _| {
                            // The copier makes the copy and releases its audio while Stop is still owing it.
                            let inner = app.get().and_then(std::sync::Weak::upgrade).unwrap();
                            let id = id.to_string();
                            *copier.lock().unwrap() = Some(std::thread::spawn(move || {
                                Notes { inner }.release_audio(&[id]);
                            }));
                            std::thread::sleep(Duration::from_millis(200));
                            true
                        }
                    }),
                },
            },
            Arc::new(|_| ()),
            |store, id| Recorder::start_with(store, id, |_| None),
        );
        app.set(Arc::downgrade(&notes.inner)).unwrap();
        let id = recording_in_slot(&notes);
        notes.stop().unwrap();
        let release = copier.lock().unwrap().take().unwrap();
        release.join().unwrap();
        assert!(!notes.inner.held.lock().unwrap().contains(&id));
        assert!(notes.wait_idle(Duration::from_secs(30)));
        drop(notes);
        let _ = std::fs::remove_dir_all(root);
    }

    // spec: recording R13
    #[test]
    fn stop_takes_its_time_when_it_is_asked_not_when_the_recorder_is_free() {
        let (root, notes, _) = counted_notes(
            "stop-time",
            Arc::new(Parakeet(AtomicBool::new(false))),
            |store, id| Recorder::start_with(store, id, |_| None),
        );
        let before_origin = Instant::now();
        let id = recording_in_slot(&notes);
        // A device reopening (R16) holds the recorder when Stop is asked.
        let reopening = notes.inner.recorder.lock().unwrap();
        let (asked, asked_ms) = (Instant::now(), delia_store::now_ms());
        std::thread::scope(|scope| {
            let stopping = scope.spawn(|| notes.stop());
            std::thread::sleep(Duration::from_millis(400));
            drop(reopening);
            stopping.join().unwrap().unwrap();
        });
        let late_ms = notes.get(&id).unwrap().end_ms.unwrap() - asked_ms;
        assert!(
            late_ms < 200,
            "the note ends {late_ms} ms after Stop was asked"
        );
        let wav = notes.inner.store.audio_path(&id, SourceKind::Microphone);
        let wav_ms = delia_audio::wav_len(&wav).unwrap() as u128 * 1000
            / u128::from(delia_audio::SAMPLE_RATE);
        let asked_on_timeline = (asked - before_origin).as_millis();
        assert!(
            wav_ms < asked_on_timeline + 200,
            "the WAV runs {wav_ms} ms; Stop was asked at most {asked_on_timeline} ms in"
        );
        assert!(notes.wait_idle(Duration::from_secs(30)));
        drop(notes);
        let _ = std::fs::remove_dir_all(root);
    }

    // spec: recording R36 R38. Quit is the shell's `notes.stop()` on ExitRequested (apps/windows/shell/src/lib.rs).
    #[test]
    fn quit_while_paused_ends_the_power_request_once() {
        let (root, notes, power) = counted_notes(
            "power-paused",
            Arc::new(Parakeet(AtomicBool::new(false))),
            |store, id| Recorder::start_with(store, id, |_| None),
        );
        recording_in_slot(&notes);
        notes.pause().unwrap();
        assert!(notes.status().paused);
        assert_eq!(
            power.counts(),
            (1, 0),
            "a paused recording keeps the PC awake"
        );

        notes.stop().unwrap();
        assert_eq!(power.counts(), (1, 1), "Quit while paused");
        assert!(notes.wait_idle(Duration::from_secs(30)));
        drop(notes);
        let _ = std::fs::remove_dir_all(root);
    }

    /// The note Record starts with, as `start` makes it before `begin`.
    fn recording(start_ms: i64) -> Note {
        Note {
            id: String::new(),
            title: "Call · 11-06 10:30".into(),
            start_ms,
            end_ms: None,
            start_local: "2026-11-06 10:30".into(),
            status: NoteStatus::Recording,
            language: Language::Auto,
            error: None,
            my_notes: String::new(),
            edited: false,
            sources: Vec::new(),
            speakers: Vec::new(),
            lines: Vec::new(),
        }
    }

    fn on_disk(root: &std::path::Path, id: &str) -> Note {
        parse_note(&std::fs::read(root.join(id).join("note.json")).unwrap()).unwrap()
    }

    // spec: note R13 R14
    #[test]
    fn new_note_makes_a_draft_beside_the_first_runs_which_takes_the_newest() {
        let (root, notes) = notes_at("new-note", Arc::new(Parakeet(AtomicBool::new(false))));
        let first = notes
            .draft("Call · 11-06 09:00".into(), "2026-11-06 09:00".into())
            .unwrap();
        notes.set_my_notes(&first, "Agenda".into()).unwrap();
        let made = notes
            .new_draft("Call · 11-06 09:05".into(), "2026-11-06 09:05".into())
            .unwrap();
        assert_ne!(made, first, "a new draft, whatever drafts there are");
        let saved = on_disk(&root, &made);
        assert_eq!(saved.status, NoteStatus::Draft, "saved at once");
        assert_eq!(saved.title, "Call · 11-06 09:05");
        assert!(saved.my_notes.is_empty());
        assert_eq!(
            on_disk(&root, &first).my_notes,
            "Agenda",
            "the other draft keeps its text"
        );
        assert_eq!(
            notes
                .draft("Call · 11-06 09:10".into(), "2026-11-06 09:10".into())
                .unwrap(),
            made,
            "the first run's draft is the newest one"
        );
        let _ = std::fs::remove_dir_all(&root);
    }

    // spec: note R14, recording R25
    #[test]
    fn record_on_a_draft_records_into_it_and_keeps_its_my_notes() {
        let (root, notes) = notes_at("attach", Arc::new(Parakeet(AtomicBool::new(false))));
        let older = notes.inner.begin(recording(500), None).unwrap();
        notes.inner.opened(&older, Vec::new()).unwrap();
        let draft = notes
            .draft("Call · 11-06 09:00".into(), "2026-11-06 09:00".into())
            .unwrap();
        notes.set_my_notes(&draft, "Agenda 😀".into()).unwrap();
        // The draft is not first: a newer call came in meanwhile.
        let newer = notes.inner.begin(recording(i64::MAX / 2), None).unwrap();
        notes.inner.opened(&newer, Vec::new()).unwrap();
        notes
            .inner
            .update(newer.id(), |note| pin_stop(note, 1, Vec::new()));

        let begun = notes.inner.begin(recording(9_000), Some(&draft)).unwrap();
        assert_eq!(begun.id(), draft, "the draft's own id");
        let saved = on_disk(&root, &draft);
        assert_eq!(
            saved.status,
            NoteStatus::Recording,
            "saved before the devices open"
        );
        assert_eq!(saved.my_notes, "Agenda 😀");
        assert_eq!(
            (
                saved.start_ms,
                saved.title.as_str(),
                saved.start_local.as_str()
            ),
            (9_000, "Call · 11-06 10:30", "2026-11-06 10:30"),
            "the recording's start and title"
        );
        notes.inner.opened(&begun, Vec::new()).unwrap();
        let ids: Vec<String> = notes.list().0.into_iter().map(|n| n.id).collect();
        assert_eq!(ids[0], draft, "a new recording leads the list");
        assert_eq!(ids.len(), 3, "no new note");

        // Record on a note that is not a draft, or on none, makes a new note.
        let ready = newer.id().to_string();
        let again = notes.inner.begin(recording(9_500), Some(&ready)).unwrap();
        assert!(
            matches!(again, Begun::New(_)),
            "a note with a recording is never recorded into"
        );
        assert_ne!(again.id(), ready);
        notes.inner.undo(&again);
        assert!(
            !root.join(again.id()).exists(),
            "a failed new note leaves no folder"
        );
        assert_eq!(
            on_disk(&root, &ready).status,
            NoteStatus::Processing,
            "untouched"
        );
        drop(notes);
        let _ = std::fs::remove_dir_all(root);
    }

    // spec: summary R14
    #[test]
    fn an_act_runs_only_while_the_note_is_as_the_check_says() {
        let (root, notes) = notes_at(
            "while-unchanged",
            Arc::new(Parakeet(AtomicBool::new(false))),
        );
        let draft = notes
            .draft("Call · 11-17 09:00".into(), "2026-11-17 09:00".into())
            .unwrap();
        let mut ran = false;
        assert_eq!(
            notes.while_unchanged(
                &draft,
                |n| n.status == NoteStatus::Draft,
                || {
                    ran = true;
                    7
                }
            ),
            Some(7)
        );
        assert!(ran);
        assert_eq!(
            notes.while_unchanged(&draft, |_| false, || panic!("ran")),
            None::<()>
        );
        assert_eq!(
            notes.while_unchanged("1", |_| true, || panic!("ran")),
            None::<()>
        );
        drop(notes);
        let _ = std::fs::remove_dir_all(root);
    }

    // spec: note R14, recording R25
    #[test]
    fn a_start_into_a_draft_that_fails_leaves_the_draft_with_its_text() {
        let (root, notes) = notes_at("attach-fails", Arc::new(Parakeet(AtomicBool::new(false))));
        let draft = notes
            .draft("Call · 11-06 09:00".into(), "2026-11-06 09:00".into())
            .unwrap();
        notes.set_my_notes(&draft, "Agenda".into()).unwrap();
        let before = notes.get(&draft).unwrap();

        let begun = notes.inner.begin(recording(9_000), Some(&draft)).unwrap();
        // Typed while the devices were opening, which then failed.
        notes
            .set_my_notes(&draft, "Agenda, then more".into())
            .unwrap();
        notes.inner.undo(&begun);

        let after = notes.get(&draft).unwrap();
        assert_eq!(after.status, NoteStatus::Draft);
        assert_eq!(after.my_notes, "Agenda, then more", "nothing typed is lost");
        assert_eq!(
            (after.start_ms, &after.title),
            (before.start_ms, &before.title)
        );
        assert_eq!(on_disk(&root, &draft), after);
        drop(notes);
        let _ = std::fs::remove_dir_all(root);
    }

    // spec: note R14 R18, calendar R4
    #[test]
    fn a_draft_the_user_named_keeps_its_name_through_record_and_a_start_undone() {
        let (root, notes) = notes_at("attach-named", Arc::new(Parakeet(AtomicBool::new(false))));
        let draft = notes
            .draft("Call · 11-06 09:00".into(), "2026-11-06 09:00".into())
            .unwrap();
        notes.rename(&draft, "Budget review".into()).unwrap();
        let begun = notes.inner.begin(recording(9_000), Some(&draft)).unwrap();
        let attached = on_disk(&root, &draft);
        assert_eq!(attached.title, "Budget review", "a typed name stays");
        assert_eq!(attached.start_ms, 9_000, "the recording's start");
        notes.inner.undo(&begun);
        assert_eq!(on_disk(&root, &draft).title, "Budget review");

        // A draft with the title it was made with takes the recording's; one typed while the devices open stays.
        notes.rename(&draft, "Call · 11-06 09:00".into()).unwrap();
        let begun = notes.inner.begin(recording(9_000), Some(&draft)).unwrap();
        assert_eq!(on_disk(&root, &draft).title, "Call · 11-06 10:30");
        notes.rename(&draft, "Typed meanwhile".into()).unwrap();
        notes.inner.undo(&begun);
        let undone = on_disk(&root, &draft);
        assert_eq!(undone.status, NoteStatus::Draft);
        assert_eq!(undone.title, "Typed meanwhile", "an undone start keeps it");
        drop(notes);
        let _ = std::fs::remove_dir_all(root);
    }

    // spec: note R14 calendar R4 setup R24
    #[test]
    fn a_draft_with_the_title_it_was_made_with_in_another_language_takes_the_recordings() {
        let (root, notes) = notes_at(
            "attach-language",
            Arc::new(Parakeet(AtomicBool::new(false))),
        );
        let draft = notes
            .draft("Llamada · 11-06 09:00".into(), "2026-11-06 09:00".into())
            .unwrap();
        notes.inner.begin(recording(9_000), Some(&draft)).unwrap();
        assert_eq!(on_disk(&root, &draft).title, "Call · 11-06 10:30");
        drop(notes);
        let _ = std::fs::remove_dir_all(root);
    }

    // spec: note R11 R18
    #[test]
    fn a_title_changes_in_every_status_and_only_the_title_changes() {
        let (root, notes) = notes_at("rename", Arc::new(Parakeet(AtomicBool::new(false))));
        let id = recording_in_slot(&notes);
        notes.set_my_notes(&id, "Agenda".into()).unwrap();
        notes.rename(&id, "Weekly sync 😀".into()).unwrap();
        // The live transcript and Stop take their turns after it, and undo none of it.
        let line = Line {
            id: "live-microphone-0".into(),
            speaker: "me".into(),
            start_ms: 0,
            end_ms: 900,
            text: "hello".into(),
        };
        notes
            .inner
            .update(&id, |note| add_live_line(note, line, &notes.inner.labels()));
        notes
            .inner
            .update(&id, |note| pin_stop(note, 5_000, Vec::new()));
        notes.rename(&id, "Weekly sync, Monday".into()).unwrap();
        let note = notes.get(&id).unwrap();
        assert_eq!(note.title, "Weekly sync, Monday");
        assert_eq!(
            (note.status, note.lines.len(), note.my_notes.as_str()),
            (NoteStatus::Processing, 1, "Agenda")
        );
        assert!(!note.edited, "a title is not a change of the transcript");
        assert_eq!(on_disk(&root, &id), note);
        assert_eq!(notes.list().0[0].title, "Weekly sync, Monday", "the list");
        // A blank title changes nothing; a note gone takes none.
        notes.rename(&id, " \t".into()).unwrap();
        assert_eq!(notes.get(&id).unwrap().title, "Weekly sync, Monday");
        assert_eq!(notes.rename("1", "x".into()), Err(ActionError::NoNote));
        notes.stop().unwrap();
        assert!(notes.wait_idle(Duration::from_secs(30)));
        drop(notes);
        let _ = std::fs::remove_dir_all(root);
    }

    // spec: note R18
    #[test]
    fn a_title_given_only_while_the_note_has_the_one_read_leaves_a_typed_one() {
        let (root, notes) = notes_at("rename-if", Arc::new(Parakeet(AtomicBool::new(false))));
        let id = notes
            .draft("Call · 11-25 10:01".into(), "2026-11-25 10:01".into())
            .unwrap();
        assert_eq!(
            notes.rename_if(&id, "Call · 11-25 10:01", " Budget review ".into()),
            Ok(true)
        );
        assert_eq!(on_disk(&root, &id).title, "Budget review", "saved, trimmed");
        // The user typed a title meanwhile: it stays.
        notes.rename(&id, "Typed by hand".into()).unwrap();
        assert_eq!(
            notes.rename_if(&id, "Budget review", "Q3 plans".into()),
            Ok(false)
        );
        assert_eq!(on_disk(&root, &id).title, "Typed by hand");
        // A blank title changes nothing; a note gone takes none.
        assert_eq!(
            notes.rename_if(&id, "Typed by hand", " \t".into()),
            Ok(false)
        );
        assert_eq!(notes.get(&id).unwrap().title, "Typed by hand");
        assert_eq!(
            notes.rename_if("1", "x", "y".into()),
            Err(ActionError::NoNote)
        );
        drop(notes);
        let _ = std::fs::remove_dir_all(root);
    }

    // spec: note R14, recording R30
    #[test]
    fn a_draft_recorded_during_setup_waits_for_its_engine_and_one_recorded_after_runs() {
        for during_setup in [true, false] {
            let engines = Arc::new(Parakeet(AtomicBool::new(!during_setup)));
            let (root, notes) =
                notes_at(&format!("attach-run-{during_setup}"), Arc::clone(&engines));
            let draft = notes
                .draft("Call".into(), "2026-11-06 09:00".into())
                .unwrap();
            notes.set_my_notes(&draft, "Agenda".into()).unwrap();
            // What `start` and `stop` do around the devices: one second of the microphone, then Stop.
            let begun = notes.inner.begin(recording(9_000), Some(&draft)).unwrap();
            let mut wav = WavWriter::create(&root.join(&draft).join("mic.wav")).unwrap();
            wav.write(&[0.0; 16_000]).unwrap();
            wav.finish().unwrap();
            notes.inner.opened(&begun, Vec::new()).unwrap();
            notes
                .inner
                .update(&draft, |note| pin_stop(note, 10_000, Vec::new()));
            notes.inner.queue(runner::Job::Stop(draft.clone()));
            assert!(notes.wait_idle(Duration::from_secs(30)));

            if during_setup {
                assert!(notes.waiting(&draft), "R30");
                assert_eq!(notes.get(&draft).unwrap().status, NoteStatus::Processing);
                engines.0.store(true, Ordering::SeqCst); // setup installs it
                notes.engines_changed();
                assert!(notes.wait_idle(Duration::from_secs(30)));
            }
            let done = notes.get(&draft).unwrap();
            assert_eq!(
                done.status,
                NoteStatus::Ready,
                "{during_setup}: {:?}",
                done.error
            );
            assert_eq!(done.my_notes, "Agenda", "{during_setup}");
            assert_eq!(on_disk(&root, &draft), done);
            assert_eq!(notes.list().0.len(), 1, "one note: the draft, recorded");
            drop(notes);
            let _ = std::fs::remove_dir_all(root);
        }
    }

    // spec: recording R31
    #[test]
    fn a_ready_notes_audio_goes_to_the_recycle_bin_and_the_note_stays() {
        let (root, notes) = notes_at("audio-bin", Arc::new(Parakeet(AtomicBool::new(false))));
        let id = notes
            .draft("Call · 11-17 09:00".into(), "2026-11-17 09:00".into())
            .unwrap();
        let mic = root.join(&id).join("mic.wav");
        let system = root.join(&id).join("system.wav");
        std::fs::write(&mic, b"RIFF").unwrap();
        // A draft, a recording, a note written or failed: refused, and nothing moves.
        for (status, refused) in [
            (NoteStatus::Draft, TrashError::Recording),
            (NoteStatus::Recording, TrashError::Recording),
            (NoteStatus::Processing, TrashError::Writing),
            (NoteStatus::Failed, TrashError::Writing),
        ] {
            notes.inner.update(&id, |note| {
                note.status = status;
                true
            });
            let got = notes.recycle_audio(&id, |_| panic!("moved"));
            assert_eq!(format!("{got:?}"), format!("{:?}", Err::<(), _>(refused)));
        }
        notes.inner.update(&id, |note| {
            note.status = NoteStatus::Ready;
            true
        });
        // A move that fails keeps the file.
        assert!(matches!(
            notes.recycle_audio(&id, |_| Err(std::io::Error::other("held"))),
            Err(TrashError::Failed(_))
        ));
        assert!(mic.is_file());
        assert!(notes.audio_left(&id), "a file is there");
        // Only the files that are there move; the note stays ready, with its folder.
        let mut moved = Vec::new();
        notes
            .recycle_audio(&id, |path| {
                moved.push(path.to_path_buf());
                std::fs::remove_file(path)
            })
            .unwrap();
        assert_eq!(moved, vec![mic.clone()]);
        assert!(!mic.exists() && !system.exists());
        assert!(!notes.audio_left(&id), "none left");
        assert_eq!(notes.get(&id).unwrap().status, NoteStatus::Ready);
        assert!(root.join(&id).join("note.json").is_file());
        // With no audio left, nothing moves.
        notes.recycle_audio(&id, |_| panic!("moved")).unwrap();
        assert!(matches!(
            notes.recycle_audio("none", |_| panic!("moved")),
            Err(TrashError::NoNote)
        ));
        drop(notes);
        let _ = std::fs::remove_dir_all(root);
    }

    // spec: note R17
    #[test]
    fn a_note_goes_to_the_recycle_bin_whole_and_only_while_nothing_writes_it() {
        let (root, notes) = notes_at("trash", Arc::new(Parakeet(AtomicBool::new(false))));
        let draft = notes
            .draft("Call · 11-17 09:00".into(), "2026-11-17 09:00".into())
            .unwrap();
        let bin = root.with_extension("bin");
        let _ = std::fs::remove_dir_all(&bin);
        // A move that fails keeps the note and its folder.
        assert!(matches!(
            notes.trash(&draft, |_| Err(std::io::Error::other("held"))),
            Err(TrashError::Failed(_))
        ));
        assert!(notes.get(&draft).is_some());
        assert!(root.join(&draft).join("note.json").is_file());
        // A note that records or is written is refused, and nothing moves.
        for (status, refused) in [
            (NoteStatus::Recording, TrashError::Recording),
            (NoteStatus::Processing, TrashError::Writing),
        ] {
            notes.inner.update(&draft, |note| {
                note.status = status;
                true
            });
            let got = notes.trash(&draft, |_| panic!("moved"));
            assert_eq!(format!("{got:?}"), format!("{:?}", Err::<(), _>(refused)));
        }
        notes.inner.update(&draft, |note| {
            note.status = NoteStatus::Ready;
            true
        });
        assert!(
            notes
                .trash(&draft, |folder| std::fs::rename(folder, &bin))
                .is_ok()
        );
        assert!(notes.get(&draft).is_none());
        assert!(notes.list().0.is_empty());
        assert!(bin.join("note.json").is_file(), "the whole folder moved");
        assert!(!root.join(&draft).exists());
        // My notes typed after the move find no note, and nothing makes the folder again.
        assert_eq!(
            notes.set_my_notes(&draft, "late".into()),
            Err(ActionError::NoNote)
        );
        assert!(!root.join(&draft).exists());
        assert!(matches!(
            notes.trash(&draft, |_| panic!("moved")),
            Err(TrashError::NoNote)
        ));
        drop(notes);
        let _ = std::fs::remove_dir_all(root);
        let _ = std::fs::remove_dir_all(bin);
    }
}
