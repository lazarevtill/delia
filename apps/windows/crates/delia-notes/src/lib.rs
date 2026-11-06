// Spec: docs/specs/recording.md
// Ported from Coucou windows/src-tauri/src/notes/mod.rs (77cca6f). MIT License, Copyright (c) 2026 Louis Raillé.
//! The Windows `notes` module (design 6.2, 7.3): the recorder started from one click (R22 to R26), the note list in
//! memory with every change saved, and the pipeline runner behind them. `Track::start`, `refresh` and `stop` block
//! on a driver, so the monitor and the stop run on their own threads, never the UI thread.

mod engines;
mod recorder;
mod runner;

use delia_audio::TrackStatus;
use delia_audio::config as audio_config;
use delia_core::note::{
    CaptureWarning, ErrorCode, Line, Note, NoteError, NoteStatus, SourceInfo, SourceKind, Speaker,
};
use delia_core::retention::{KeptAudio, next_to_sweep};
use delia_store::notes::NoteStore;
use recorder::Recorder;
use std::sync::atomic::{AtomicBool, AtomicU64, Ordering};
use std::sync::mpsc::{self, Sender, SyncSender};
use std::sync::{Arc, Condvar, Mutex, Weak};
use std::thread::JoinHandle;
use std::time::{Duration, Instant};

pub use engines::{Decoder, Engines, SpeechEngines};
pub use runner::Progress;
pub use runner::ProgressStage;

/// The speaker names of a note: `person` holds `{0}` for the number; `others` names the computer's sound in the live
/// transcript (R34).
#[derive(Clone, Debug)]
pub struct Labels {
    pub me: String,
    pub person: String,
    pub others: String,
}

/// What the recorder reports while it runs: the note, the elapsed time on its timeline, which counts a pause (R36),
/// whether it is paused and each source's state.
#[derive(Clone, Debug, Default)]
pub struct RecorderStatus {
    pub recording: Option<String>,
    pub elapsed_ms: u64,
    pub paused: bool,
    pub sources: Vec<TrackStatus>,
}

/// What the app is told: a note changed on disk, the runner moved, the recorder reported, or a note records or waits
/// with an engine that is not installed, whose download then goes first (R30, setup R17).
pub enum NotesEvent {
    Changed(String),
    Progress(Progress),
    Recorder(RecorderStatus),
    NeedsEngine(delia_speech::EngineKind),
}

/// Why a recording did not start (R25). A missing engine is never one (R30).
#[derive(Debug, PartialEq, Eq)]
pub enum StartError {
    AlreadyRecording,
    NoAudio,
    Io(String),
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
    /// with its audio, a language change a recording or failed note.
    Changed,
    /// R32: the engine of the chosen language is not installed.
    ModelMissing(delia_speech::EngineKind),
    /// The note could not be saved and stays as it was; what Windows said, or empty.
    SaveFailed(String),
}

/// One open recording, its watch thread and its live transcript thread (R34).
struct Live {
    recorder: Recorder,
    wake: SyncSender<()>,
    monitor: Option<JoinHandle<()>>,
    live_wake: SyncSender<()>,
    live: Option<JoinHandle<()>>,
}

/// Everything the threads share. Lock order: `notes` before `recorder`, never the other way.
struct Inner {
    store: NoteStore,
    engines: Arc<dyn Engines>,
    labels: Labels,
    /// R31: the most kept audio of finished notes, in bytes.
    retention_bytes: u64,
    emit: Arc<dyn Fn(NotesEvent) + Send + Sync>,
    /// Every note, newest first; the list and each note are served from here.
    notes: Mutex<Vec<Note>>,
    /// How many note files could not be opened at launch.
    unreadable: usize,
    recorder: Mutex<Option<Live>>,
    starting: AtomicBool,
    jobs: Sender<runner::Job>,
    /// Notes queued or running, with `idle` to wait for zero.
    busy: Mutex<usize>,
    idle: Condvar,
    last_progress: Mutex<Option<Progress>>,
    /// Counts watch threads, so each gets its own name.
    monitors: AtomicU64,
    /// One decoder per engine, shared by the runner and the live transcript while either holds it, so a recording
    /// made while another note is processing never loads a model twice.
    decoders: Mutex<Vec<(delia_speech::EngineKind, Weak<dyn Decoder>)>>,
    /// R30: the notes waiting for an engine, in the order they began to wait, each with whether it waits only while the
    /// engine downloads (Auto's switch to GigaAM, R29). Memory only: at launch R22 runs each again, and it waits again
    /// while its engine is missing.
    waiting: Mutex<Vec<(String, delia_speech::EngineKind, bool)>>,
}

/// Whether a run has its engine (R29, R30).
#[derive(PartialEq, Eq)]
pub(crate) enum EngineState {
    Installed,
    /// The note waits for it, and the run ends.
    Waiting,
    /// Not installed and not downloading: Auto stays on Parakeet.
    Missing,
}

impl Inner {
    /// R30: whether the engine is installed; when it is not, the note waits for it, still processing and with its
    /// audio. With `while_downloading` (R29) it waits only while the engine downloads. The check and the wait share
    /// the lock `Notes::engines_changed` takes, so an engine that lands between the two still runs the note.
    fn engine_or_wait(
        &self,
        id: &str,
        kind: delia_speech::EngineKind,
        while_downloading: bool,
    ) -> EngineState {
        let mut waiting = self.waiting.lock().unwrap();
        if self.engines.installed(kind) {
            return EngineState::Installed;
        }
        if while_downloading && !self.engines.downloading(kind) {
            return EngineState::Missing;
        }
        if !waiting.iter().any(|(waiting, ..)| waiting == id) {
            waiting.push((id.to_string(), kind, while_downloading));
        }
        drop(waiting);
        (self.emit)(NotesEvent::Changed(id.to_string()));
        (self.emit)(NotesEvent::NeedsEngine(kind));
        EngineState::Waiting
    }

    fn note(&self, id: &str) -> Option<Note> {
        self.notes
            .lock()
            .unwrap()
            .iter()
            .find(|n| n.id == id)
            .cloned()
    }

    /// Changes the note under the list lock, so two writers never undo each other's fields, then saves it and
    /// tells the app. `change` answers whether it changed anything; nothing is saved when it did not. A failed save
    /// is logged and memory keeps the change.
    fn update(&self, id: &str, change: impl FnOnce(&mut Note) -> bool) {
        let mut notes = self.notes.lock().unwrap();
        let Some(note) = notes.iter_mut().find(|n| n.id == id) else {
            return;
        };
        if !change(note) {
            return;
        }
        if let Err(e) = self.store.save(note) {
            eprintln!("could not save note {id}: {e}");
        }
        drop(notes);
        (self.emit)(NotesEvent::Changed(id.to_string()));
    }

    /// R6: like `update`, but the changed note is saved before memory takes it: a failed save keeps the note as it
    /// was and answers why, as a note's error detail.
    fn update_saved(&self, id: &str, change: impl FnOnce(&mut Note)) -> Result<(), String> {
        let mut notes = self.notes.lock().unwrap();
        let Some(note) = notes.iter_mut().find(|n| n.id == id) else {
            eprintln!("could not save note {id}: it is gone");
            return Err(String::new());
        };
        let mut changed = note.clone();
        change(&mut changed);
        self.store
            .save(&changed)
            .map_err(|e| os_detail(&format!("could not save note {id}"), &e))?;
        *note = changed;
        drop(notes);
        (self.emit)(NotesEvent::Changed(id.to_string()));
        Ok(())
    }

    /// R32: whether the note's audio is still in its folder.
    fn audio_kept(&self, id: &str) -> bool {
        [SourceKind::Microphone, SourceKind::System]
            .iter()
            .any(|kind| self.store.audio_path(id, *kind).exists())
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

    /// The engine's decoder: the one in use if any, else a newly loaded one, kept while someone holds it.
    fn shared_decoder(&self, kind: delia_speech::EngineKind) -> Result<Arc<dyn Decoder>, String> {
        let mut decoders = self.decoders.lock().unwrap();
        decoders.retain(|(_, weak)| weak.strong_count() > 0);
        if let Some(decoder) = decoders
            .iter()
            .find(|(k, _)| *k == kind)
            .and_then(|(_, weak)| weak.upgrade())
        {
            return Ok(decoder);
        }
        let decoder = self.engines.decoder(kind)?;
        decoders.push((kind, Arc::downgrade(&decoder)));
        Ok(decoder)
    }

    fn queue(&self, job: runner::Job) {
        *self.busy.lock().unwrap() += 1;
        let _ = self.jobs.send(job);
    }

    fn job_done(&self) {
        let mut busy = self.busy.lock().unwrap();
        *busy = busy.saturating_sub(1);
        self.idle.notify_all();
    }
}

/// R31: keeps the finished notes' audio while its total stays under the budget, sweeping the oldest notes' audio
/// until it does. Audio of notes still recording, processing or failed is not counted and never swept. A file that
/// can't be deleted is skipped and the sweep goes on; the first such error, naming its note, is returned (R8).
/// `swept` hears each note whose audio was deleted, which can no longer be transcribed again (R32).
pub fn sweep_audio(
    store: &NoteStore,
    notes: &[delia_core::note::Note],
    budget: u64,
    mut swept: impl FnMut(&str),
) -> std::io::Result<()> {
    let size = |id: &str| {
        [SourceKind::Microphone, SourceKind::System]
            .iter()
            .map(|kind| {
                std::fs::metadata(store.audio_path(id, *kind))
                    .map(|m| m.len())
                    .unwrap_or(0)
            })
            .sum::<u64>()
    };
    let mut kept: Vec<KeptAudio> = notes
        .iter()
        .map(|n| KeptAudio {
            id: n.id.clone(),
            start_ms: n.start_ms,
            ready: n.status == NoteStatus::Ready,
            bytes: size(&n.id),
            stuck: false,
        })
        .collect();
    let mut first_error = None;
    while let Some(id) = next_to_sweep(&kept, budget).map(str::to_string) {
        let result = store.delete_audio(&id);
        let note = kept
            .iter_mut()
            .find(|n| n.id == id)
            .expect("swept from the list");
        note.bytes = size(&id);
        match result {
            Ok(()) => swept(&id),
            Err(e) => {
                eprintln!("could not sweep the audio of note {id}: {e}");
                note.stuck = true;
                first_error.get_or_insert(std::io::Error::new(e.kind(), format!("note {id}: {e}")));
            }
        }
    }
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

/// A note's error detail from an I/O error, which goes to the log in full: what Windows said, in the user's language,
/// or empty when the text is Delia's own, which the window words from the error's code instead.
pub(crate) fn os_detail(context: &str, e: &std::io::Error) -> String {
    eprintln!("{context}: {e}");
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
    /// recording or processing again from stop (R22).
    pub fn open(
        store: NoteStore,
        engines: Arc<dyn Engines>,
        labels: Labels,
        retention_bytes: u64,
        emit: Arc<dyn Fn(NotesEvent) + Send + Sync>,
    ) -> Notes {
        let listing = store.list();
        let (jobs, inbox) = mpsc::channel::<runner::Job>();
        let inner = Arc::new(Inner {
            store,
            engines,
            labels,
            retention_bytes,
            emit,
            notes: Mutex::new(Vec::new()),
            unreadable: listing.unreadable.len(),
            recorder: Mutex::new(None),
            starting: AtomicBool::new(false),
            jobs,
            busy: Mutex::new(0),
            idle: Condvar::new(),
            last_progress: Mutex::new(None),
            monitors: AtomicU64::new(0),
            decoders: Mutex::new(Vec::new()),
            waiting: Mutex::new(Vec::new()),
        });
        std::thread::Builder::new()
            .name("delia-notes".into())
            .spawn({
                let inner = Arc::clone(&inner);
                move || runner::serve(inner, inbox)
            })
            .expect("the notes runner thread");
        let mut queued = Vec::new();
        let mut kept = Vec::new();
        for mut note in listing.notes {
            match note.status {
                NoteStatus::Ready => {
                    // R31: audio in the folder of a finished note is kept under the retention budget.
                    kept.push(note);
                }
                NoteStatus::Recording | NoteStatus::Processing => {
                    // R11, R22: a call cut off while recording runs from its stop like any other, and says so while
                    // it waits its turn. A failed save keeps it recording on disk, which the next launch resumes too.
                    if note.status == NoteStatus::Recording {
                        note.status = NoteStatus::Processing;
                        if let Err(e) = inner.store.save(&note) {
                            eprintln!("could not save note {} as processing: {e}", note.id);
                        }
                    }
                    queued.push(note.id.clone());
                    kept.push(note);
                }
                NoteStatus::Failed => kept.push(note), // keeps its audio for Retry
                NoteStatus::Draft => kept.push(note),  // no recording, nothing to run
            }
        }
        // R22, R31: audio left over the budget, by a failed sweep or a smaller budget, goes at launch.
        // Nothing to tell: the window reads the list once it opens.
        if let Err(e) = sweep_audio(&inner.store, &kept, inner.retention_bytes, |_| ()) {
            eprintln!("could not sweep kept audio at launch: {e}");
        }
        *inner.notes.lock().unwrap() = kept;
        for id in queued {
            inner.queue(runner::Job::Stop(id));
        }
        Notes { inner }
    }

    /// The notes newest first, and how many could not be opened at launch.
    pub fn list(&self) -> (Vec<Note>, usize) {
        (
            self.inner.notes.lock().unwrap().clone(),
            self.inner.unreadable,
        )
    }

    pub fn get(&self, id: &str) -> Option<Note> {
        self.inner.note(id)
    }

    /// R25, R26: starts a recording from one click, whatever the engines are doing (R30). Both sources open onto one
    /// timeline; a source that does not open records alone with `unavailable`, and when neither opens nothing is saved.
    pub fn start(
        &self,
        title: String,
        start_local: String,
        language: delia_core::note::Language,
    ) -> Result<String, StartError> {
        if self.inner.recorder.lock().unwrap().is_some()
            || self.inner.starting.swap(true, Ordering::SeqCst)
        {
            return Err(StartError::AlreadyRecording);
        }
        let outcome = self.start_inner(title, start_local, language);
        self.inner.starting.store(false, Ordering::SeqCst);
        outcome
    }

    fn start_inner(
        &self,
        title: String,
        start_local: String,
        language: delia_core::note::Language,
    ) -> Result<String, StartError> {
        let start_ms = delia_store::now_ms();
        let id = self
            .inner
            .store
            .create(start_ms)
            .map_err(|e| StartError::Io(e.to_string()))?;
        // The note is saved before the devices open, which can take seconds: a crash meanwhile leaves a recording
        // note that the next launch resumes (R22), never a folder without its note file.
        let mut note = Note {
            id: id.clone(),
            title,
            start_ms,
            end_ms: None,
            start_local,
            status: NoteStatus::Recording,
            language,
            error: None,
            my_notes: String::new(),
            sources: Vec::new(),
            speakers: Vec::new(),
            lines: Vec::new(),
        };
        if let Err(e) = self.inner.store.save(&note) {
            let _ = self.inner.store.delete(&id);
            return Err(StartError::Io(e.to_string()));
        }
        let mut recorder = match Recorder::start(&self.inner.store, &id) {
            Ok(recorder) => recorder,
            Err(e) => {
                let _ = self.inner.store.delete(&id);
                return Err(StartError::Io(e.to_string()));
            }
        };
        note.sources = match opened_sources(&recorder.statuses()) {
            Ok(sources) => sources,
            Err(e) => {
                recorder.stop_tracks();
                let _ = self.inner.store.delete(&id);
                return Err(e);
            }
        };
        if let Err(e) = self.inner.store.save(&note) {
            recorder.stop_tracks();
            let _ = self.inner.store.delete(&id);
            return Err(StartError::Io(e.to_string()));
        }
        let mut notes = self.inner.notes.lock().unwrap();
        notes.insert(0, note); // newest first
        drop(notes);
        (self.inner.emit)(NotesEvent::Changed(id.clone()));
        // R30, setup R17: the engine of the note being recorded downloads first.
        let kind = delia_speech::EngineKind::for_language(language);
        if !self.inner.engines.installed(kind) {
            (self.inner.emit)(NotesEvent::NeedsEngine(kind));
        }
        // The recording is in its slot before its watch thread starts, whose first tick would otherwise find no
        // recording and end; a Stop in between wakes the thread, which then ends at once.
        let (wake, wake_rx) = mpsc::sync_channel::<()>(1);
        let (live_wake, live_wake_rx) = mpsc::sync_channel::<()>(1);
        *self.inner.recorder.lock().unwrap() = Some(Live {
            recorder,
            wake,
            monitor: None,
            live_wake,
            live: None,
        });
        let monitor = self.spawn_monitor(id.clone(), wake_rx);
        let live_thread = self.spawn_live(id.clone(), language, live_wake_rx);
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
        (self.inner.emit)(NotesEvent::Recorder(self.status()));
        Ok(id)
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
                        let (statuses, elapsed_ms, paused) = {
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
                                live.recorder.statuses(),
                                live.recorder.elapsed_ms(),
                                live.recorder.paused(),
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
                            recording: Some(id.clone()),
                            elapsed_ms,
                            paused,
                            sources: statuses,
                        }));
                    }
                }
            })
            .expect("the recorder watch thread")
    }

    /// R34: every `live.intervalMs`, each source's newest stretch is decoded with the note's engine, and its words land
    /// in the note as a live line: the microphone as Me, the computer's sound as Others. The decoder loads here, so
    /// Record returns at once: at the start when the engine is installed, else once setup installs it (R30). A decoder
    /// that fails to load leaves the recording with no live transcript.
    fn spawn_live(
        &self,
        id: String,
        language: delia_core::note::Language,
        wake_rx: mpsc::Receiver<()>,
    ) -> JoinHandle<()> {
        let inner = Arc::clone(&self.inner);
        let number = inner.monitors.fetch_add(1, Ordering::Relaxed);
        std::thread::Builder::new()
            .name(format!("delia-live-{number}"))
            .spawn(move || {
                let engine = delia_speech::EngineKind::for_language(language);
                let interval = Duration::from_millis(audio_config().live.interval_ms);
                let mut decoder = None;
                let mut next_line = 1;
                loop {
                    if decoder.is_none() && inner.engines.installed(engine) {
                        match inner.shared_decoder(engine) {
                            Ok(found) => decoder = Some(found),
                            Err(e) => {
                                eprintln!("no live transcript for note {id}: {e}");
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
                    for (index, kind) in [SourceKind::Microphone, SourceKind::System]
                        .into_iter()
                        .enumerate()
                    {
                        let stretch = {
                            let slot = inner.recorder.lock().unwrap();
                            let Some(live) = slot.as_ref().filter(|live| live.recorder.id == id)
                            else {
                                return;
                            };
                            live.recorder.take_live_chunk(index)
                        };
                        let Some((start, samples)) = stretch else {
                            continue;
                        };
                        // A stretch that fails to decode is left to the final run.
                        let Some(words) = decoder.decode(&samples, start) else {
                            continue;
                        };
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
                            text: words
                                .iter()
                                .map(|w| w.text.as_str())
                                .collect::<Vec<_>>()
                                .join(" "),
                        };
                        next_line += 1;
                        inner.update(&id, |note| add_live_line(note, line, &inner.labels));
                    }
                }
            })
            .expect("the live transcript thread")
    }

    /// Stops the recording, pins its end time and final sources, and hands the note to the runner. The tracks stop and
    /// the end is taken at once; the watch and live threads, which can no longer reach the tracks, are joined after,
    /// so a live engine still loading delays only the hand-over.
    pub fn stop(&self) -> Result<(), ActionError> {
        let live = {
            let mut slot = self.inner.recorder.lock().unwrap();
            slot.take()
        };
        let Some(mut live) = live else {
            return Err(ActionError::NotRecording);
        };
        let _ = live.wake.send(());
        let _ = live.live_wake.send(());
        let end_ms = delia_store::now_ms();
        let statuses = live.recorder.stop_tracks();
        if let Some(monitor) = live.monitor.take() {
            let _ = monitor.join();
        }
        if let Some(live_thread) = live.live.take() {
            let _ = live_thread.join();
        }
        let id = live.recorder.id.clone();
        let sources = statuses.iter().map(|s| s.info()).collect();
        self.inner
            .update(&id, |note| pin_stop(note, end_ms, sources));
        self.inner.queue(runner::Job::Stop(id));
        (self.inner.emit)(NotesEvent::Recorder(RecorderStatus::default()));
        Ok(())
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
        let mut slot = self.inner.recorder.lock().unwrap();
        let live = slot.as_mut().ok_or(ActionError::NotRecording)?;
        let mut outcome = Ok(());
        if live.recorder.paused() {
            live.recorder.resume();
            if opened_sources(&live.recorder.statuses()).is_err() {
                live.recorder.pause();
                outcome = Err(ActionError::NoAudio);
            }
        }
        drop(slot);
        (self.inner.emit)(NotesEvent::Recorder(self.status()));
        outcome
    }

    /// R29: changes a note's language while it is recording or failed; the next run uses the new engine, which must
    /// be installed (R30).
    pub fn set_language(
        &self,
        id: &str,
        language: delia_core::note::Language,
    ) -> Result<(), ActionError> {
        let kind = delia_speech::EngineKind::for_language(language);
        let mut outcome = Err(ActionError::NoNote);
        self.inner.update(id, |note| {
            if !matches!(note.status, NoteStatus::Recording | NoteStatus::Failed) {
                outcome = Err(ActionError::Changed);
                return false;
            }
            if !self.inner.engines.installed(kind) {
                outcome = Err(ActionError::ModelMissing(kind));
                return false;
            }
            outcome = Ok(());
            let changed = note.language != language;
            note.language = language;
            changed
        });
        outcome
    }

    /// Note R11: the user's My notes, in any state of the note. The note is saved before memory takes them, so a failed
    /// save keeps the note as it was. Every other writer changes only its own fields, so none undoes them.
    pub fn set_my_notes(&self, id: &str, text: String) -> Result<(), ActionError> {
        if self.inner.note(id).is_none() {
            return Err(ActionError::NoNote);
        }
        self.inner
            .update_saved(id, |note| note.my_notes = text)
            .map_err(ActionError::SaveFailed)
    }

    /// R32: whether the note's audio is still in its folder, ready for another engine.
    pub fn audio_kept(&self, id: &str) -> bool {
        self.inner.audio_kept(id)
    }

    /// R32: transcribes a ready note again with the engine of `language`, from its kept audio.
    pub fn retranscribe(
        &self,
        id: &str,
        language: delia_core::note::Language,
    ) -> Result<(), ActionError> {
        let kind = delia_speech::EngineKind::for_language(language);
        match self.inner.note(id).map(|n| n.status) {
            Some(NoteStatus::Ready) if self.audio_kept(id) => {
                if !self.inner.engines.installed(kind) {
                    return Err(ActionError::ModelMissing(kind));
                }
                self.inner
                    .queue(runner::Job::Retranscribe(id.to_string(), language));
                Ok(())
            }
            Some(_) => Err(ActionError::Changed),
            None => Err(ActionError::NoNote),
        }
    }

    /// Runs a failed note again from its audio.
    pub fn retry(&self, id: &str) -> Result<(), ActionError> {
        match self.inner.note(id).map(|n| n.status) {
            Some(NoteStatus::Failed) => {
                self.inner.queue(runner::Job::Retry(id.to_string()));
                Ok(())
            }
            Some(_) => Err(ActionError::Changed),
            None => Err(ActionError::NoNote),
        }
    }

    pub fn status(&self) -> RecorderStatus {
        let slot = self.inner.recorder.lock().unwrap();
        match slot.as_ref() {
            Some(live) => RecorderStatus {
                recording: Some(live.recorder.id.clone()),
                elapsed_ms: live.recorder.elapsed_ms(),
                paused: live.recorder.paused(),
                sources: live.recorder.statuses(),
            },
            None => RecorderStatus::default(),
        }
    }

    /// R30: the engine a note waits for, while it does.
    pub fn waiting(&self, id: &str) -> Option<delia_speech::EngineKind> {
        self.inner
            .waiting
            .lock()
            .unwrap()
            .iter()
            .find(|(waiting, ..)| waiting == id)
            .map(|(_, kind, _)| *kind)
    }

    /// R30: setup changed a model step. Every note waiting for an engine that is now installed runs again from
    /// `stop`, in the order the notes began to wait; so does an Auto note waiting for GigaAM once GigaAM no longer
    /// downloads (R29).
    pub fn engines_changed(&self) {
        let engines = &self.inner.engines;
        let ready: Vec<String> = {
            let mut waiting = self.inner.waiting.lock().unwrap();
            let (ready, still): (Vec<_>, Vec<_>) =
                waiting.drain(..).partition(|(_, kind, while_downloading)| {
                    engines.installed(*kind) || (*while_downloading && !engines.downloading(*kind))
                });
            *waiting = still;
            ready.into_iter().map(|(id, ..)| id).collect()
        };
        for id in ready {
            (self.inner.emit)(NotesEvent::Changed(id.clone()));
            self.inner.queue(runner::Job::Stop(id));
        }
    }

    /// The runner's last progress report, for the note being transcribed.
    pub fn progress(&self) -> Option<Progress> {
        self.inner.last_progress.lock().unwrap().clone()
    }

    /// Waits until no note is queued or running. For tests and shutdown.
    pub fn wait_idle(&self, timeout: Duration) -> bool {
        let mut busy = self.inner.busy.lock().unwrap();
        let deadline = Instant::now() + timeout;
        while *busy > 0 {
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
        Labels, Notes, SpeechEngines, StartError, add_live_line, opened_sources, pin_stop,
    };
    use delia_audio::TrackStatus;
    use delia_core::note::{CaptureWarning, Language, Line, Note, NoteStatus, SourceKind};
    use delia_store::note_file::parse_note;
    use delia_store::notes::NoteStore;
    use std::sync::Arc;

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
        };
        let notes = Notes::open(
            NoteStore::at(root.join("notes")).unwrap(),
            Arc::new(SpeechEngines {
                models_dir: root.join("models"),
                downloading: Box::new(|_| false),
            }),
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
            sources: Vec::new(),
            speakers: Vec::new(),
            lines: Vec::new(),
        };
        inner.store.save(&recording).unwrap();
        inner.notes.lock().unwrap().insert(0, recording);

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
}
