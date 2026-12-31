// Spec: docs/specs/recording.md
// The runner and the recorder over a real note store: launch resumes unfinished notes (R22), warnings survive
// (R23), silence still saves (R24), and failures keep the audio for Retry (R6, R7, R9).

use delia_audio::{SAMPLE_RATE, WavWriter};
use delia_core::note::{
    CaptureWarning, ErrorCode, Language, Line, Note, NoteError, NoteStatus, SourceInfo, SourceKind,
    Speaker, VoicePrint,
};
use delia_core::transcript::{TimedWord, Turn};
use delia_notes::{
    ActionError, Copies, Decoder, Engines, Labels, Notes, NotesEvent, Opening, Progress,
    ProgressStage, SystemRequired,
};
use delia_store::notes::NoteStore;
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicBool, AtomicUsize, Ordering};
use std::sync::{Arc, Mutex, Weak, mpsc};
use std::time::Duration;

/// What a decoder runs after each chunk, with where it ends in seconds.
type AfterDecode = Arc<Mutex<Option<Box<dyn Fn(f64) + Send>>>>;

/// A decoder that returns one word per chunk, and none for a chunk that only holds quiet noise (below 0.05), as a
/// recognizer hears no words in it. The word is Cyrillic for audio up to 0.15 and Latin above. It can fail on its
/// n-th call.
struct FakeDecoder {
    fail_on: Option<usize>,
    calls: AtomicUsize,
    /// Every chunk any decoder of the engines decoded.
    decodes: Arc<AtomicUsize>,
    /// Run after each chunk with where it ends, in seconds.
    after: AfterDecode,
}

impl Decoder for FakeDecoder {
    fn decode(&self, chunk: &[f32], offset_seconds: f64) -> Option<Vec<TimedWord>> {
        let call = self.calls.fetch_add(1, Ordering::Relaxed) + 1;
        self.decodes.fetch_add(1, Ordering::Relaxed);
        if let Some(after) = self.after.lock().unwrap().as_ref() {
            after(offset_seconds + chunk.len() as f64 / f64::from(SAMPLE_RATE));
        }
        if Some(call) == self.fail_on {
            return None;
        }
        let loudest = chunk.iter().fold(0.0f32, |m, s| m.max(s.abs()));
        if loudest < 0.05 {
            return Some(Vec::new());
        }
        let text: String = if loudest > 0.15 {
            "hello".into()
        } else {
            "привет".into()
        };
        Some(vec![TimedWord {
            text,
            start: offset_seconds,
            end: offset_seconds + chunk.len() as f64 / f64::from(SAMPLE_RATE),
        }])
    }
}

/// Engines that need no model: installed on demand, the next decoder failing on its n-th call once, and a
/// closure run before the decoder is built.
struct FakeEngines {
    installed: AtomicBool,
    fail_next: Mutex<Option<usize>>,
    before: Mutex<Option<Box<dyn Fn() + Send>>>,
    /// How many decoders were built.
    loads: AtomicUsize,
    decodes: Arc<AtomicUsize>,
    /// The diarizer: not installed while `None`, else what every call answers.
    diarizer: Mutex<Option<Result<Vec<Turn>, String>>>,
    /// The sample count of each recording the diarizer was given.
    diarized: Mutex<Vec<usize>>,
    /// Every decoder built, to tell whether one is still loaded.
    built: Mutex<Vec<Weak<dyn Decoder>>>,
    /// How many decoders were still loaded at each diarizer call.
    loaded_at_diarize: Mutex<Vec<usize>>,
    /// What every decoder runs after each chunk.
    after_decode: AfterDecode,
}

impl FakeEngines {
    fn new() -> Arc<FakeEngines> {
        Self::with_installed(true)
    }

    fn with_installed(installed: bool) -> Arc<FakeEngines> {
        Arc::new(FakeEngines {
            installed: AtomicBool::new(installed),
            fail_next: Mutex::new(None),
            before: Mutex::new(None),
            loads: AtomicUsize::new(0),
            decodes: Arc::new(AtomicUsize::new(0)),
            diarizer: Mutex::new(None),
            diarized: Mutex::new(Vec::new()),
            built: Mutex::new(Vec::new()),
            loaded_at_diarize: Mutex::new(Vec::new()),
            after_decode: Arc::default(),
        })
    }
}

impl Engines for FakeEngines {
    fn installed(&self) -> bool {
        self.installed.load(Ordering::Relaxed)
    }

    fn decoder(&self) -> Result<Arc<dyn Decoder>, String> {
        if let Some(before) = self.before.lock().unwrap().take() {
            before();
        }
        self.loads.fetch_add(1, Ordering::Relaxed);
        let fail_on = self.fail_next.lock().unwrap().take();
        let decoder: Arc<dyn Decoder> = Arc::new(FakeDecoder {
            fail_on,
            calls: AtomicUsize::new(0),
            decodes: Arc::clone(&self.decodes),
            after: Arc::clone(&self.after_decode),
        });
        self.built.lock().unwrap().push(Arc::downgrade(&decoder));
        Ok(decoder)
    }

    fn diarizer_installed(&self) -> bool {
        self.diarizer.lock().unwrap().is_some()
    }

    fn diarize(&self, samples: &[f32]) -> Result<Vec<Turn>, String> {
        self.diarized.lock().unwrap().push(samples.len());
        let loaded = self
            .built
            .lock()
            .unwrap()
            .iter()
            .filter(|decoder| decoder.strong_count() > 0)
            .count();
        self.loaded_at_diarize.lock().unwrap().push(loaded);
        self.diarizer
            .lock()
            .unwrap()
            .clone()
            .unwrap_or_else(|| Err("not installed".into()))
    }

    fn embedding_model(&self) -> String {
        "fake-embedding".into()
    }
}

fn temp_store(name: &str) -> (PathBuf, NoteStore) {
    let root = std::env::temp_dir().join(format!("delia-notes-{}-{name}", std::process::id()));
    let _ = std::fs::remove_dir_all(&root);
    let store = NoteStore::at(root.clone()).unwrap();
    (root, store)
}

fn write_wav(path: &Path, seconds: f64, sample: f32) {
    if let Some(folder) = path.parent() {
        std::fs::create_dir_all(folder).unwrap();
    }
    let mut writer = WavWriter::create(path).unwrap();
    let count = (seconds * f64::from(SAMPLE_RATE)) as usize;
    writer.write(&vec![sample; count]).unwrap();
    writer.finish().unwrap();
}

/// A WAV made of stretches of one sample value each, as (seconds, value).
fn write_wav_parts(path: &Path, parts: &[(f64, f32)]) {
    if let Some(folder) = path.parent() {
        std::fs::create_dir_all(folder).unwrap();
    }
    let mut writer = WavWriter::create(path).unwrap();
    for &(seconds, sample) in parts {
        let count = (seconds * f64::from(SAMPLE_RATE)) as usize;
        writer.write(&vec![sample; count]).unwrap();
    }
    writer.finish().unwrap();
}

fn me_speaker() -> Speaker {
    Speaker {
        id: "me".into(),
        name: "Me".into(),
        color: 0,
        is_me: true,
        voice_print: None,
    }
}

fn note(id: &str, status: NoteStatus) -> Note {
    Note {
        id: id.to_string(),
        title: format!("Call {id}"),
        start_ms: id.parse().unwrap_or(1_000),
        end_ms: None,
        start_local: "2026-11-02 10:00".into(),
        status,
        language: Language::Auto,
        error: None,
        my_notes: String::new(),
        edited: false,
        sources: vec![SourceInfo {
            kind: SourceKind::Microphone,
            devices: vec!["Microphone".into()],
            received: true,
            peak_permille: 10,
            warnings: Vec::new(),
        }],
        speakers: Vec::new(),
        lines: Vec::new(),
    }
}

fn open(store: NoteStore, engines: Arc<FakeEngines>) -> Notes {
    open_with_budget(store, engines, u64::MAX)
}

fn open_with_budget(store: NoteStore, engines: Arc<FakeEngines>, retention_bytes: u64) -> Notes {
    Notes::open(
        store,
        engines,
        Arc::new(SystemRequired::new("Delia test")),
        Labels {
            me: "Me".into(),
            person: "Person {0}".into(),
            others: "Others".into(),
            call: vec!["Call · {0}".into()],
            names: vec![],
        },
        retention_bytes,
        Arc::new(|_| ()),
    )
}

/// The notes, and how many times they asked for the engine to download first (setup R17).
fn open_hearing_needs(store: NoteStore, engines: Arc<FakeEngines>) -> (Notes, Arc<AtomicUsize>) {
    let needs = Arc::new(AtomicUsize::new(0));
    let heard = Arc::clone(&needs);
    let notes = Notes::open(
        store,
        engines,
        Arc::new(SystemRequired::new("Delia test")),
        Labels {
            me: "Me".into(),
            person: "Person {0}".into(),
            others: "Others".into(),
            call: vec!["Call · {0}".into()],
            names: vec![],
        },
        u64::MAX,
        Arc::new(move |event| {
            if let NotesEvent::NeedsEngine = event {
                heard.fetch_add(1, Ordering::Relaxed);
            }
        }),
    );
    (notes, needs)
}

const IDLE: Duration = Duration::from_secs(30);

// spec: recording R22
#[test]
fn launch_resumes_unfinished_notes_and_keeps_audio_under_the_budget() {
    let (root, store) = temp_store("resume");
    // Unfinished, no end time, with a 2 s microphone WAV: it becomes ready, its end is start + 2000.
    let unfinished = store.create(1000).unwrap();
    let mut processing = note(&unfinished, NoteStatus::Processing);
    processing.sources = vec![SourceInfo {
        kind: SourceKind::Microphone,
        devices: vec!["Microphone".into()],
        received: true,
        peak_permille: 10,
        warnings: Vec::new(),
    }];
    store.save(&processing).unwrap();
    write_wav(
        &store.audio_path(&unfinished, SourceKind::Microphone),
        2.0,
        0.1,
    );
    // Ready, with its audio kept: under the budget it stays.
    let ready = store.create(2000).unwrap();
    let mut done = note(&ready, NoteStatus::Ready);
    done.speakers = vec![me_speaker()];
    done.lines = vec![Line {
        id: "l1".into(),
        speaker: "me".into(),
        start_ms: 0,
        end_ms: 500,
        text: "ready already".into(),
    }];
    store.save(&done).unwrap();
    write_wav(&store.audio_path(&ready, SourceKind::Microphone), 1.0, 0.1);
    // Failed: untouched, audio kept for Retry.
    let failed = store.create(3000).unwrap();
    store.save(&note(&failed, NoteStatus::Failed)).unwrap();
    write_wav(&store.audio_path(&failed, SourceKind::Microphone), 1.0, 0.1);

    let notes = open(store, FakeEngines::new());
    assert!(notes.wait_idle(IDLE), "the runner finished");

    let resumed = notes.get(&unfinished).unwrap();
    assert_eq!(resumed.status, NoteStatus::Ready, "{resumed:?}");
    assert_eq!(resumed.end_ms, Some(1000 + 2000));
    assert!(
        root.join(&unfinished).join("mic.wav").exists(),
        "kept under the budget (R31)"
    );
    assert_eq!(notes.get(&ready).unwrap().lines[0].text, "ready already");
    assert!(
        root.join(&ready).join("mic.wav").exists(),
        "kept under the budget (R31)"
    );
    let kept = notes.get(&failed).unwrap();
    assert_eq!(kept.status, NoteStatus::Failed);
    assert!(root.join(&failed).join("mic.wav").exists());
    let _ = std::fs::remove_dir_all(root);
}

// spec: recording R23
#[test]
fn final_note_keeps_capture_warnings() {
    let (root, store) = temp_store("warnings");
    let id = store.create(1000).unwrap();
    let mut recording = note(&id, NoteStatus::Recording);
    recording.sources = vec![
        SourceInfo {
            kind: SourceKind::Microphone,
            devices: vec!["Microphone".into()],
            received: true,
            peak_permille: 10,
            warnings: Vec::new(),
        },
        SourceInfo {
            kind: SourceKind::System,
            devices: vec!["Speakers".into()],
            received: true,
            peak_permille: 8,
            warnings: vec![CaptureWarning::Interrupted],
        },
    ];
    store.save(&recording).unwrap();
    write_wav(&store.audio_path(&id, SourceKind::Microphone), 1.0, 0.1);

    let notes = open(store, FakeEngines::new());
    assert!(notes.wait_idle(IDLE));
    let done = notes.get(&id).unwrap();
    assert_eq!(done.status, NoteStatus::Ready);
    assert_eq!(
        done.sources[1].warnings,
        vec![CaptureWarning::Interrupted],
        "the warning survives the run and the audio sweep"
    );
    let _ = std::fs::remove_dir_all(root);
}

// spec: recording R24
#[test]
fn no_words_give_a_ready_note_with_no_lines() {
    let (root, store) = temp_store("silent");
    let id = store.create(1000).unwrap();
    store.save(&note(&id, NoteStatus::Processing)).unwrap();
    write_wav(&store.audio_path(&id, SourceKind::Microphone), 2.0, 0.0);
    write_wav(&store.audio_path(&id, SourceKind::System), 2.0, 0.0);

    let notes = open(store, FakeEngines::new());
    assert!(notes.wait_idle(IDLE));
    let done = notes.get(&id).unwrap();
    assert_eq!(done.status, NoteStatus::Ready);
    assert_eq!(done.speakers.len(), 1);
    assert!(done.speakers[0].is_me);
    assert!(done.lines.is_empty());
    let _ = std::fs::remove_dir_all(root);
}

/// The calling thread's priority, and whether it runs with EcoQoS.
#[cfg(windows)]
fn thread_power() -> (i32, bool) {
    use windows_sys::Win32::System::Threading::{
        GetCurrentThread, GetThreadInformation, GetThreadPriority,
        THREAD_POWER_THROTTLING_CURRENT_VERSION, THREAD_POWER_THROTTLING_EXECUTION_SPEED,
        THREAD_POWER_THROTTLING_STATE, ThreadPowerThrottling,
    };
    let mut state = THREAD_POWER_THROTTLING_STATE {
        Version: THREAD_POWER_THROTTLING_CURRENT_VERSION,
        ..Default::default()
    };
    // SAFETY: the pseudo-handle names the calling thread, and the state is the size the call is told.
    unsafe {
        assert_ne!(
            GetThreadInformation(
                GetCurrentThread(),
                ThreadPowerThrottling,
                (&raw mut state).cast(),
                size_of::<THREAD_POWER_THROTTLING_STATE>() as u32,
            ),
            0,
            "{}",
            std::io::Error::last_os_error()
        );
        (
            GetThreadPriority(GetCurrentThread()),
            state.StateMask & THREAD_POWER_THROTTLING_EXECUTION_SPEED != 0,
        )
    }
}

// spec: recording R38
#[cfg(windows)]
#[test]
fn the_run_after_stop_goes_at_low_priority() {
    use windows_sys::Win32::System::Threading::{
        THREAD_PRIORITY_BELOW_NORMAL, THREAD_PRIORITY_NORMAL,
    };
    let (root, store) = temp_store("low-priority");
    let id = store.create(1000).unwrap();
    store.save(&note(&id, NoteStatus::Processing)).unwrap();
    write_wav(&store.audio_path(&id, SourceKind::Microphone), 1.0, 0.1);
    let engines = FakeEngines::new();
    // The decoder loads on the thread that runs the note, and the engine's worker threads start there.
    let seen = Arc::new(Mutex::new(None));
    let heard = Arc::clone(&seen);
    *engines.before.lock().unwrap() = Some(Box::new(move || {
        let worker = std::thread::spawn(thread_power).join().unwrap();
        *heard.lock().unwrap() = Some((thread_power(), worker));
    }));

    let notes = open(store, engines);
    assert!(notes.wait_idle(IDLE));
    assert_eq!(notes.get(&id).unwrap().status, NoteStatus::Ready);
    let (runner, worker) = seen.lock().unwrap().expect("the decoder loaded");
    assert_eq!(
        runner,
        (THREAD_PRIORITY_BELOW_NORMAL, true),
        "below normal, with EcoQoS"
    );
    assert_eq!(
        worker,
        (THREAD_PRIORITY_NORMAL, false),
        "a thread the runner starts, as the engine's workers, inherits neither"
    );
    assert_eq!(
        thread_power(),
        (THREAD_PRIORITY_NORMAL, false),
        "only the runner's own thread"
    );
    let _ = std::fs::remove_dir_all(root);
}

// spec: recording R7 R9
#[test]
fn a_failed_chunk_fails_the_run_and_retry_finishes_it() {
    let (root, store) = temp_store("retry");
    let id = store.create(1000).unwrap();
    store.save(&note(&id, NoteStatus::Processing)).unwrap();
    // 60 s: three chunks. The first decoder fails on its second call.
    write_wav(&store.audio_path(&id, SourceKind::Microphone), 60.0, 0.1);
    let engines = FakeEngines::new();
    *engines.fail_next.lock().unwrap() = Some(2);

    let notes = open(store, engines.clone());
    assert!(notes.wait_idle(IDLE));
    let failed = notes.get(&id).unwrap();
    assert_eq!(failed.status, NoteStatus::Failed);
    assert_eq!(
        failed.error.as_ref().map(|e| e.code),
        Some(ErrorCode::DecodeFailed)
    );
    assert!(root.join(&id).join("mic.wav").exists(), "the audio is kept");

    notes.retry(&id).unwrap();
    assert!(notes.wait_idle(IDLE));
    let done = notes.get(&id).unwrap();
    assert_eq!(done.status, NoteStatus::Ready);
    assert!(
        done.lines.iter().any(|l| l.text.contains("привет")),
        "{:?}",
        done.lines
    );
    assert!(
        root.join(&id).join("mic.wav").exists(),
        "kept under the budget (R31)"
    );
    let _ = std::fs::remove_dir_all(root);
}

// spec: recording R6 R35
#[test]
fn failed_save_keeps_audio_and_previous_lines() {
    let (root, store) = temp_store("save-failed");
    let id = store.create(1000).unwrap();
    let mut processing = note(&id, NoteStatus::Processing);
    processing.speakers = vec![me_speaker()];
    processing.lines = vec![Line {
        id: "l1".into(),
        speaker: "me".into(),
        start_ms: 0,
        end_ms: 400,
        text: "the earlier lines".into(),
    }];
    store.save(&processing).unwrap();
    write_wav(&store.audio_path(&id, SourceKind::Microphone), 1.0, 0.1);
    write_wav(&store.audio_path(&id, SourceKind::System), 1.0, 0.1);
    let engines = FakeEngines::new();
    let note_json = root.join(&id).join("note.json");
    *engines.before.lock().unwrap() = Some(Box::new(move || {
        // The save of the ready note cannot write: its file became a folder.
        let _ = std::fs::remove_file(&note_json);
        std::fs::create_dir(&note_json).unwrap();
    }));

    let notes = open(store, engines);
    assert!(notes.wait_idle(IDLE));
    let failed = notes.get(&id).unwrap();
    assert_eq!(failed.status, NoteStatus::Failed);
    assert_eq!(
        failed.error.as_ref().map(|e| e.code),
        Some(ErrorCode::SaveFailed)
    );
    assert_eq!(failed.lines[0].text, "the earlier lines");
    let (list, _) = notes.list();
    assert_eq!(
        list.iter().find(|n| n.id == id).map(|n| n.status),
        Some(NoteStatus::Failed),
        "the list says what the note says, though its file could not be written"
    );
    assert!(root.join(&id).join("mic.wav").exists());
    assert!(root.join(&id).join("system.wav").exists());
    let _ = std::fs::remove_dir_all(root);
}

/// Asserts that the note waits for the engine: still processing, with no error, its audio kept and nothing decoded.
fn assert_waits(notes: &Notes, root: &Path, id: &str) {
    let waiting = notes.get(id).unwrap();
    assert_eq!(waiting.status, NoteStatus::Processing, "{waiting:?}");
    assert_eq!(waiting.error, None, "a missing engine is not a failure");
    assert!(notes.waiting(id));
    assert!(root.join(id).join("mic.wav").exists(), "the audio is kept");
}

// spec: recording R30
#[test]
fn a_note_whose_engine_is_missing_waits_and_runs_when_the_engine_lands() {
    let (root, store) = temp_store("waits-for-engine");
    let id = store.create(1000).unwrap();
    store.save(&note(&id, NoteStatus::Processing)).unwrap();
    let audio = store.audio_path(&id, SourceKind::Microphone);
    write_wav(&audio, 1.0, 0.1);
    let captured = std::fs::read(&audio).unwrap();
    let engines = FakeEngines::with_installed(false);

    let notes = open(store, engines.clone());
    assert!(
        notes.wait_idle(IDLE),
        "a waiting note does not hold the runner"
    );
    assert_waits(&notes, &root, &id);
    assert_eq!(std::fs::read(&audio).unwrap(), captured);
    assert_eq!(engines.decodes.load(Ordering::Relaxed), 0);

    // Setup installs Parakeet and says so.
    engines.installed.store(true, Ordering::Relaxed);
    notes.engines_changed();
    assert!(notes.wait_idle(IDLE));
    let done = notes.get(&id).unwrap();
    assert_eq!(done.status, NoteStatus::Ready, "{done:?}");
    assert!(!notes.waiting(&id));
    assert!(!done.lines.is_empty());
    assert_eq!(std::fs::read(&audio).unwrap(), captured);
    let _ = std::fs::remove_dir_all(root);
}

// spec: recording R30
#[test]
fn a_failed_download_keeps_the_note_waiting_and_retry_download_runs_it() {
    let (root, store) = temp_store("download-failed");
    let id = store.create(1000).unwrap();
    store.save(&note(&id, NoteStatus::Processing)).unwrap();
    write_wav(&store.audio_path(&id, SourceKind::Microphone), 1.0, 0.1);
    let engines = FakeEngines::with_installed(false);
    let notes = open(store, engines.clone());
    assert!(notes.wait_idle(IDLE));

    // The download fails: setup reports its step changed, and the engine is still missing.
    notes.engines_changed();
    assert!(notes.wait_idle(IDLE));
    assert_waits(&notes, &root, &id);
    assert_eq!(engines.decodes.load(Ordering::Relaxed), 0);

    // Retry download lands it.
    engines.installed.store(true, Ordering::Relaxed);
    notes.engines_changed();
    assert!(notes.wait_idle(IDLE));
    assert_eq!(notes.get(&id).unwrap().status, NoteStatus::Ready);
    let _ = std::fs::remove_dir_all(root);
}

// spec: recording R22 R30
#[test]
fn a_skipped_download_keeps_the_note_until_a_later_launch_finds_the_engine() {
    let (root, store) = temp_store("download-skipped");
    let id = store.create(1000).unwrap();
    store.save(&note(&id, NoteStatus::Processing)).unwrap();
    write_wav(&store.audio_path(&id, SourceKind::Microphone), 1.0, 0.1);
    let notes = open(store, FakeEngines::with_installed(false));
    assert!(notes.wait_idle(IDLE));
    // The user skips the download, then quits.
    notes.engines_changed();
    assert!(notes.wait_idle(IDLE));
    assert_waits(&notes, &root, &id);
    drop(notes);

    // The engine is installed later, and the next launch transcribes the note.
    let notes = open(NoteStore::at(root.clone()).unwrap(), FakeEngines::new());
    assert!(notes.wait_idle(IDLE));
    assert_eq!(notes.get(&id).unwrap().status, NoteStatus::Ready);
    assert!(!notes.waiting(&id));
    let _ = std::fs::remove_dir_all(root);
}

// spec: recording R22 R30
#[test]
fn a_launch_with_a_waiting_note_waits_again_and_never_fails_it() {
    let (root, store) = temp_store("launch-waiting");
    let id = store.create(1000).unwrap();
    // A call cut off while recording, with no engine installed yet.
    store.save(&note(&id, NoteStatus::Recording)).unwrap();
    write_wav(&store.audio_path(&id, SourceKind::Microphone), 1.0, 0.1);
    let notes = open(store, FakeEngines::with_installed(false));
    assert!(notes.wait_idle(IDLE));
    assert_waits(&notes, &root, &id);
    drop(notes);
    let saved = std::fs::read_to_string(root.join(&id).join("note.json")).unwrap();
    assert!(saved.contains("\"status\": \"processing\""), "{saved}");

    // Launched again before the engine came: it waits again.
    let notes = open(
        NoteStore::at(root.clone()).unwrap(),
        FakeEngines::with_installed(false),
    );
    assert!(notes.wait_idle(IDLE));
    assert_waits(&notes, &root, &id);
    let _ = std::fs::remove_dir_all(root);
}

// spec: recording R22 R30 setup R17
#[test]
fn a_note_waiting_at_launch_asks_for_its_engine_first() {
    let (root, store) = temp_store("needs-engine");
    let mut ids = Vec::new();
    for start in [1000, 2000] {
        let id = store.create(start).unwrap();
        store.save(&note(&id, NoteStatus::Processing)).unwrap();
        write_wav(&store.audio_path(&id, SourceKind::Microphone), 1.0, 0.1);
        ids.push(id);
    }
    let engines = FakeEngines::with_installed(false);

    let (notes, needs) = open_hearing_needs(store, engines);
    assert!(notes.wait_idle(IDLE));
    for id in &ids {
        assert_waits(&notes, &root, id);
    }
    assert_eq!(
        needs.load(Ordering::Relaxed),
        2,
        "each waiting note asks for the engine"
    );
    let _ = std::fs::remove_dir_all(root);
}

// spec: recording R30
#[test]
fn two_notes_waiting_on_one_engine_both_run_when_it_lands() {
    let (root, store) = temp_store("two-waiting");
    let older = store.create(1000).unwrap();
    store.save(&note(&older, NoteStatus::Processing)).unwrap();
    write_wav(&store.audio_path(&older, SourceKind::Microphone), 1.0, 0.1);
    let newer = store.create(2000).unwrap();
    store.save(&note(&newer, NoteStatus::Processing)).unwrap();
    write_wav(&store.audio_path(&newer, SourceKind::Microphone), 1.0, 0.2);
    let engines = FakeEngines::with_installed(false);
    let notes = open(store, engines.clone());
    assert!(notes.wait_idle(IDLE));
    assert_waits(&notes, &root, &older);
    assert_waits(&notes, &root, &newer);

    engines.installed.store(true, Ordering::Relaxed);
    notes.engines_changed();
    assert!(notes.wait_idle(IDLE));
    for id in [&older, &newer] {
        assert_eq!(notes.get(id).unwrap().status, NoteStatus::Ready);
        assert!(!notes.waiting(id));
    }
    assert_eq!(
        engines.decodes.load(Ordering::Relaxed),
        2,
        "each note's one chunk is decoded once"
    );
    let _ = std::fs::remove_dir_all(root);
}

// R25 through the public start path: with no device at all, nothing is saved.
// (Delia's recorder opens real devices; start_outcome itself is pinned in recorder.rs.)
#[test]
fn retry_of_a_missing_note_or_a_ready_note_is_refused() {
    let (root, store) = temp_store("retry-refused");
    let id = store.create(1000).unwrap();
    let mut ready = note(&id, NoteStatus::Ready);
    ready.end_ms = Some(2000);
    store.save(&ready).unwrap();
    drop(store);

    let notes = open(NoteStore::at(root.clone()).unwrap(), FakeEngines::new());
    assert!(notes.wait_idle(IDLE));
    assert_eq!(
        notes.retry(&id),
        Err(ActionError::Changed),
        "a ready note cannot be retried"
    );
    assert_eq!(
        notes.retry("999999"),
        Err(ActionError::NoNote),
        "a missing note cannot be retried"
    );
    assert_eq!(notes.stop(), Err(ActionError::NotRecording));
    let _ = std::fs::remove_dir_all(root);
}

// spec: recording R36
#[test]
fn pause_and_resume_with_no_recording_are_refused() {
    let (root, store) = temp_store("pause-idle");
    let notes = open(store, FakeEngines::new());
    assert_eq!(notes.pause(), Err(ActionError::NotRecording));
    assert_eq!(notes.resume(), Err(ActionError::NotRecording));
    assert!(!notes.status().paused);
    let _ = std::fs::remove_dir_all(root);
}

// spec: recording R3 R33 R36
#[test]
fn a_paused_stretch_is_never_decoded_and_the_voices_keep_their_times() {
    let (root, store) = temp_store("pause-runner");
    let id = store.create(1000).unwrap();
    store.save(&note(&id, NoteStatus::Processing)).unwrap();
    // A call paused for a minute: its WAVs hold exact silence there (R36), on the one timeline.
    let call = [(60.0, 0.2), (60.0, 0.0), (60.0, 0.2)];
    write_wav_parts(
        &store.audio_path(&id, SourceKind::Microphone),
        &[(180.0, 0.0)],
    );
    write_wav_parts(&store.audio_path(&id, SourceKind::System), &call);
    let wanted: usize = {
        let path = store.audio_path(&id, SourceKind::System);
        let total = delia_audio::wav_len(&path).unwrap();
        let chunks = delia_speech::plan_chunks_from(total, |offset, len| {
            delia_audio::read_wav_range(&path, offset, len)
        })
        .unwrap();
        assert!(
            chunks.iter().any(|c| c.silent),
            "the pause fills whole chunks"
        );
        chunks.iter().filter(|c| !c.silent).count()
    };
    let engines = FakeEngines::new();
    // One voice before the pause, another after it; the fake decoder's words span their whole chunk.
    *engines.diarizer.lock().unwrap() = Some(Ok(vec![
        turn("0", 0.0, 90.0, &[1.0, 0.0]),
        turn("1", 90.0, 180.0, &[0.0, 1.0]),
    ]));
    let notes = open(store, engines.clone());
    assert!(notes.wait_idle(IDLE));

    let done = notes.get(&id).unwrap();
    assert_eq!(done.status, NoteStatus::Ready, "{:?}", done.error);
    assert_eq!(
        engines.decodes.load(Ordering::Relaxed),
        wanted,
        "only the chunks with sound are decoded"
    );
    assert_eq!(
        *engines.diarized.lock().unwrap(),
        [180 * SAMPLE_RATE as usize],
        "the computer's sound is diarized whole, the pause included"
    );
    let spoken: Vec<(&str, bool)> = done
        .lines
        .iter()
        .map(|l| (l.speaker.as_str(), l.start_ms >= 90_000))
        .collect();
    assert!(
        spoken.contains(&("p2", false))
            && spoken.contains(&("p3", true))
            && spoken
                .iter()
                .all(|s| *s == ("p2", false) || *s == ("p3", true)),
        "each voice keeps its side of the pause: {spoken:?}"
    );
    let _ = std::fs::remove_dir_all(root);
}
fn turn(speaker: &str, start: f64, end: f64, print: &[f32]) -> Turn {
    Turn {
        speaker: speaker.into(),
        start,
        end,
        print: Some(print.to_vec()),
    }
}

/// A speaker's id, whether it is Me, and its stored print as (model, q15).
type PrintRow = (String, bool, Option<(String, Vec<i16>)>);

fn prints(note: &Note) -> Vec<PrintRow> {
    note.speakers
        .iter()
        .map(|s| {
            (
                s.id.clone(),
                s.is_me,
                s.voice_print
                    .as_ref()
                    .map(|p| (p.model.clone(), p.q15.clone())),
            )
        })
        .collect()
}

// spec: recording R33 voice-prints R4
#[test]
fn call_audio_is_diarized_from_the_computers_sound() {
    let (root, store) = temp_store("diarize-call");
    let id = store.create(1000).unwrap();
    store.save(&note(&id, NoteStatus::Processing)).unwrap();
    // Me says one word; the computer's sound has one word per chunk, more than callWords.
    write_wav(&store.audio_path(&id, SourceKind::Microphone), 3.0, 0.1);
    write_wav(&store.audio_path(&id, SourceKind::System), 150.0, 0.2);
    let engines = FakeEngines::new();
    *engines.diarizer.lock().unwrap() = Some(Ok(vec![
        turn("0", 0.0, 75.0, &[1.0, 0.0]),
        turn("1", 75.0, 150.0, &[0.0, 1.0]),
    ]));
    let notes = open(store, engines.clone());
    assert!(notes.wait_idle(IDLE));

    let done = notes.get(&id).unwrap();
    assert_eq!(done.status, NoteStatus::Ready, "{:?}", done.error);
    assert_eq!(
        *engines.diarized.lock().unwrap(),
        [150 * SAMPLE_RATE as usize],
        "the computer's sound is diarized"
    );
    assert_eq!(
        *engines.loaded_at_diarize.lock().unwrap(),
        [0],
        "the speech model is released before the diarizer loads"
    );
    let model = Some("fake-embedding".to_string());
    assert_eq!(
        prints(&done),
        [
            ("me".to_string(), true, None),
            (
                "p2".to_string(),
                false,
                model.clone().map(|m| (m, vec![32767, 0]))
            ),
            ("p3".to_string(), false, model.map(|m| (m, vec![0, 32767]))),
        ]
    );
    let _ = std::fs::remove_dir_all(root);
}

// spec: recording R33 voice-prints R4
#[test]
fn room_audio_names_everyone_from_person_1() {
    let (root, store) = temp_store("diarize-room");
    let id = store.create(1000).unwrap();
    store.save(&note(&id, NoteStatus::Processing)).unwrap();
    // Only the microphone, with one word per chunk, more than roomWords.
    write_wav(&store.audio_path(&id, SourceKind::Microphone), 440.0, 0.2);
    let engines = FakeEngines::new();
    *engines.diarizer.lock().unwrap() = Some(Ok(vec![
        turn("A", 0.0, 220.0, &[1.0, 0.0]),
        turn("B", 220.0, 440.0, &[0.0, 1.0]),
    ]));
    let notes = open(store, engines.clone());
    assert!(notes.wait_idle(IDLE));

    let done = notes.get(&id).unwrap();
    assert_eq!(done.status, NoteStatus::Ready, "{:?}", done.error);
    assert_eq!(
        *engines.diarized.lock().unwrap(),
        [440 * SAMPLE_RATE as usize]
    );
    let model = "fake-embedding".to_string();
    assert_eq!(
        prints(&done),
        [
            (
                "p1".to_string(),
                false,
                Some((model.clone(), vec![32767, 0]))
            ),
            ("p2".to_string(), false, Some((model, vec![0, 32767]))),
        ],
        "everyone is on the microphone, from Person 1, with no Me"
    );
    assert_eq!(done.speakers[0].name, "Person 1");
    let _ = std::fs::remove_dir_all(root);
}

// spec: recording R33
#[test]
fn a_room_with_one_voice_stays_me() {
    let (root, store) = temp_store("diarize-room-one");
    let id = store.create(1000).unwrap();
    store.save(&note(&id, NoteStatus::Processing)).unwrap();
    write_wav(&store.audio_path(&id, SourceKind::Microphone), 440.0, 0.2);
    let engines = FakeEngines::new();
    *engines.diarizer.lock().unwrap() = Some(Ok(vec![turn("A", 0.0, 440.0, &[1.0, 0.0])]));
    let notes = open(store, engines);
    assert!(notes.wait_idle(IDLE));

    let done = notes.get(&id).unwrap();
    assert_eq!(done.status, NoteStatus::Ready, "{:?}", done.error);
    assert_eq!(prints(&done), [("me".to_string(), true, None)]);
    let _ = std::fs::remove_dir_all(root);
}

// spec: recording R33
#[test]
fn too_few_words_on_either_source_are_not_diarized() {
    let (root, store) = temp_store("diarize-few");
    let id = store.create(1000).unwrap();
    store.save(&note(&id, NoteStatus::Processing)).unwrap();
    // One word on the microphone, under roomWords; three on the computer's sound, under callWords. The fake decoder
    // gives one word per chunk, so the computer's sound is cut twice: longer than the limit after its first chunk,
    // and at most one chunk after its second.
    write_wav(&store.audio_path(&id, SourceKind::Microphone), 3.0, 0.2);
    let rate = f64::from(SAMPLE_RATE);
    let most = delia_speech::max_chunk_seconds();
    let flat = vec![0.2; (2.0 * most * rate) as usize];
    let first = delia_speech::plan_chunks(&flat)[0].len as f64 / rate;
    write_wav(
        &store.audio_path(&id, SourceKind::System),
        most + 1.5 * first,
        0.2,
    );
    let engines = FakeEngines::new();
    *engines.diarizer.lock().unwrap() = Some(Err("must not be called".into()));
    let notes = open(store, engines.clone());
    assert!(notes.wait_idle(IDLE));

    let done = notes.get(&id).unwrap();
    assert_eq!(done.status, NoteStatus::Ready, "{:?}", done.error);
    assert!(engines.diarized.lock().unwrap().is_empty());
    let others: Vec<&str> = done
        .lines
        .iter()
        .filter(|l| l.speaker != "me")
        .map(|l| l.speaker.as_str())
        .collect();
    assert_eq!(
        done.lines
            .iter()
            .filter(|l| l.speaker != "me")
            .map(|l| l.text.split_whitespace().count())
            .sum::<usize>(),
        3,
        "every word of the computer's sound is kept"
    );
    assert!(
        others.windows(2).all(|w| w[0] == w[1]),
        "one voice shared by the others: {others:?}"
    );
    let _ = std::fs::remove_dir_all(root);
}

// spec: recording R6 R33
#[test]
fn a_diarizer_error_fails_the_run_and_keeps_audio() {
    let (root, store) = temp_store("diarize-error");
    let id = store.create(1000).unwrap();
    store.save(&note(&id, NoteStatus::Processing)).unwrap();
    write_wav(&store.audio_path(&id, SourceKind::Microphone), 3.0, 0.1);
    write_wav(&store.audio_path(&id, SourceKind::System), 150.0, 0.2);
    let engines = FakeEngines::new();
    *engines.diarizer.lock().unwrap() =
        Some(Err("sherpa-onnx could not create the diarizer".into()));
    let notes = open(store, engines);
    assert!(notes.wait_idle(IDLE));

    let failed = notes.get(&id).unwrap();
    assert_eq!(failed.status, NoteStatus::Failed);
    let error = failed.error.unwrap();
    assert_eq!(error.code, ErrorCode::DiarizeFailed);
    assert_eq!(error.detail, "", "Delia's own reason goes to the log");
    assert!(root.join(&id).join("mic.wav").exists() && root.join(&id).join("system.wav").exists());
    let _ = std::fs::remove_dir_all(root);
}
// spec: recording R31
#[test]
fn a_ready_note_keeps_its_audio_under_the_budget() {
    let (root, store) = temp_store("keep-audio");
    let id = store.create(1000).unwrap();
    store.save(&note(&id, NoteStatus::Processing)).unwrap();
    write_wav(&store.audio_path(&id, SourceKind::Microphone), 2.0, 0.1);
    let notes = open(store, FakeEngines::new());
    assert!(notes.wait_idle(IDLE));
    assert_eq!(notes.get(&id).unwrap().status, NoteStatus::Ready);
    assert!(
        notes.audio_kept(&id),
        "under the 2 GB budget the audio stays"
    );
    assert!(root.join(&id).join("mic.wav").exists());
    let _ = std::fs::remove_dir_all(root);
}

// spec: recording R31 note R6
#[test]
fn a_sweep_keeps_the_audio_of_a_note_whose_file_no_longer_reads() {
    let (root, store) = temp_store("sweep-damaged");
    let id = store.create(1000).unwrap();
    store.save(&note(&id, NoteStatus::Ready)).unwrap();
    let mic = store.audio_path(&id, SourceKind::Microphone);
    write_wav(&mic, 1.0, 0.1);
    let listed = store.list().notes;
    // Cut short after it was listed, as by a sync tool.
    std::fs::write(root.join(&id).join("note.json"), b"{\"schemaVersion\"").unwrap();
    delia_notes::sweep_audio(&store, &listed, 1, None, |_| panic!("nothing is swept")).unwrap();
    assert!(mic.exists(), "the audio is all that is left of the call");
    let _ = std::fs::remove_dir_all(root);
}

// spec: recording R31
#[test]
fn audio_past_the_budget_is_swept_oldest_first() {
    // A tiny budget through the sweep itself: the helper is what the runner calls with the config budget.

    let (root, store) = temp_store("sweep");
    let old_id = store.create(1000).unwrap();
    let mut old = note(&old_id, NoteStatus::Ready);
    old.end_ms = Some(2000);
    old.speakers = vec![me_speaker()];
    store.save(&old).unwrap();
    let new_id = store.create(90000).unwrap();
    let mut new = note(&new_id, NoteStatus::Ready);
    new.end_ms = Some(91000);
    new.speakers = vec![me_speaker()];
    store.save(&new).unwrap();
    write_wav(&store.audio_path(&old_id, SourceKind::Microphone), 1.0, 0.1);
    write_wav(&store.audio_path(&new_id, SourceKind::Microphone), 1.0, 0.1);
    let listing = NoteStore::at(root.clone()).unwrap().list();
    delia_notes::sweep_audio(
        &NoteStore::at(root.clone()).unwrap(),
        &listing.notes,
        1,
        None,
        |_| (),
    )
    .unwrap();
    // one byte of budget: the oldest goes first, then the next, until nothing is left
    assert!(
        !root.join(&old_id).join("mic.wav").exists(),
        "the oldest goes first"
    );
    assert!(
        !root.join(&new_id).join("mic.wav").exists(),
        "then the next"
    );
    write_wav(
        &NoteStore::at(root.clone())
            .unwrap()
            .audio_path(&old_id, SourceKind::Microphone),
        1.0,
        0.1,
    );
    write_wav(
        &NoteStore::at(root.clone())
            .unwrap()
            .audio_path(&new_id, SourceKind::Microphone),
        1.0,
        0.1,
    );
    let listing = NoteStore::at(root.clone()).unwrap().list();
    delia_notes::sweep_audio(
        &NoteStore::at(root.clone()).unwrap(),
        &listing.notes,
        u64::MAX,
        None,
        |_| (),
    )
    .unwrap();
    assert!(
        root.join(&old_id).join("mic.wav").exists(),
        "a large budget keeps everything"
    );
    let _ = std::fs::remove_dir_all(root);
}

/// Engines whose first decoder waits, once the run has marked its note processing, until the test lets it go.
fn held_engines() -> (
    Arc<FakeEngines>,
    std::sync::mpsc::Receiver<()>,
    std::sync::mpsc::Sender<()>,
) {
    let (reached, wait_reached) = std::sync::mpsc::channel::<()>();
    let (release, wait_release) = std::sync::mpsc::channel::<()>();
    let engines = FakeEngines::new();
    *engines.before.lock().unwrap() = Some(Box::new(move || {
        reached.send(()).unwrap();
        wait_release.recv().unwrap();
    }));
    (engines, wait_reached, release)
}

// spec: note R11 R18
#[test]
fn a_title_typed_while_the_note_is_transcribed_stays() {
    let (root, store) = temp_store("rename-running");
    let id = store.create(1000).unwrap();
    let mut processing = note(&id, NoteStatus::Processing);
    processing.end_ms = Some(3000);
    store.save(&processing).unwrap();
    write_wav(&store.audio_path(&id, SourceKind::Microphone), 2.0, 0.1);
    let (engines, reached, release) = held_engines();
    let notes = open(store, engines);
    reached.recv_timeout(IDLE).unwrap();
    notes.rename(&id, "Typed while it ran".into()).unwrap();
    release.send(()).unwrap();
    assert!(notes.wait_idle(IDLE));
    let done = notes.get(&id).unwrap();
    assert_eq!(done.status, NoteStatus::Ready);
    assert!(!done.lines.is_empty(), "the run saved its transcript");
    assert_eq!(done.title, "Typed while it ran", "and left the title alone");
    let _ = std::fs::remove_dir_all(root);
}

/// A ready note of Me and Person 2, with Person 2's voice print, and two lines.
fn ready_call(id: &str) -> Note {
    let mut ready = note(id, NoteStatus::Ready);
    ready.end_ms = Some(ready.start_ms + 9_000);
    ready.speakers = vec![
        me_speaker(),
        Speaker {
            id: "p2".into(),
            name: "Person 2".into(),
            color: 1,
            is_me: false,
            voice_print: Some(VoicePrint {
                model: "fake-embedding".into(),
                q15: vec![120, -7, 32767],
            }),
        },
    ];
    let line = |id: &str, speaker: &str, start_ms: u64, text: &str| Line {
        id: id.into(),
        speaker: speaker.into(),
        start_ms,
        end_ms: start_ms + 400,
        text: text.into(),
    };
    ready.lines = vec![
        line("l1", "me", 0, "Hello there."),
        line("l2", "p2", 600, "The budjet is fine."),
    ];
    ready
}

// spec: note R19 R20
#[test]
fn a_ready_notes_speaker_names_and_words_change_alone_and_mark_it_edited() {
    let (root, store) = temp_store("edits");
    let id = store.create(1000).unwrap();
    let ready = ready_call(&id);
    store.save(&ready).unwrap();
    let failed = store_note(&root, NoteStatus::Failed);
    let notes = open(store, FakeEngines::new());
    assert!(notes.wait_idle(IDLE));

    // The name it has and the words it has change nothing.
    notes.rename_speaker(&id, "p2", "Person 2".into()).unwrap();
    notes
        .edit_line(&id, "l1", 0, " Hello there. ".into())
        .unwrap();
    assert_eq!(notes.get(&id).unwrap(), ready, "not edited");

    notes
        .rename_speaker(&id, "p2", "  Ana Ruiz ".into())
        .unwrap();
    notes
        .edit_line(&id, "l2", 600, "The budget is fine.\t".into())
        .unwrap();
    let mut expected = ready.clone();
    expected.speakers[1].name = "Ana Ruiz".into();
    expected.lines[1].text = "The budget is fine.".into();
    expected.edited = true;
    let edited = notes.get(&id).unwrap();
    assert_eq!(
        edited, expected,
        "only the name and the words, the print and times kept"
    );
    assert_eq!(
        NoteStore::at(root.clone()).unwrap().load(&id).unwrap(),
        expected
    );

    // Saved empty, a name is the one Delia gives by itself; blank words keep the old ones.
    notes.rename_speaker(&id, "p2", " ".into()).unwrap();
    notes.rename_speaker(&id, "me", "Ana".into()).unwrap();
    notes.rename_speaker(&id, "me", String::new()).unwrap();
    notes.edit_line(&id, "l2", 600, " \n".into()).unwrap();
    let now = notes.get(&id).unwrap();
    assert_eq!(
        (now.speakers[0].name.as_str(), now.speakers[1].name.as_str()),
        ("Me", "Person 2")
    );
    assert_eq!(now.lines[1].text, "The budget is fine.");
    assert!(now.edited, "still holds the fixed words");

    // Two speakers that are one person, and Undo, once.
    let before = notes.get(&id).unwrap();
    notes.merge_speakers(&id, "p2", "me").unwrap();
    let merged = notes.get(&id).unwrap();
    assert!(merged.lines.iter().all(|l| l.speaker == "me") && merged.speakers.len() == 1);
    notes.unmerge_speakers(&id, "p2").unwrap();
    assert_eq!(notes.get(&id).unwrap(), before);
    assert_eq!(notes.unmerge_speakers(&id, "p2"), Err(ActionError::Changed));
    assert_eq!(
        notes.merge_speakers(&id, "me", "p2"),
        Err(ActionError::Changed)
    );

    // A speaker or a line the note does not have, by id and start, is refused, as is a note that is not ready.
    assert_eq!(
        notes.rename_speaker(&id, "p9", "Bob".into()),
        Err(ActionError::Changed)
    );
    assert_eq!(
        notes.edit_line(&id, "l2", 601, "x".into()),
        Err(ActionError::Changed),
        "a line re-transcribed under the same id"
    );
    assert_eq!(
        notes.edit_line(&id, "l9", 0, "x".into()),
        Err(ActionError::Changed)
    );
    assert_eq!(
        notes.edit_line("404", "l1", 0, "x".into()),
        Err(ActionError::NoNote)
    );
    assert_eq!(
        notes.rename_speaker(&failed, "p2", "Bob".into()),
        Err(ActionError::Changed)
    );
    assert_eq!(
        notes.edit_line(&failed, "l1", 0, "x".into()),
        Err(ActionError::Changed)
    );
    let _ = std::fs::remove_dir_all(root);
}

// spec: setup R24
#[test]
fn a_new_language_names_a_speaker_saved_empty_from_then_on() {
    let (root, store) = temp_store("labels");
    let id = store.create(1000).unwrap();
    store.save(&ready_call(&id)).unwrap();
    let notes = open(store, FakeEngines::new());
    assert!(notes.wait_idle(IDLE));
    notes.rename_speaker(&id, "p2", "Ana".into()).unwrap();
    notes.rename_speaker(&id, "me", "Tom".into()).unwrap();

    notes.set_labels(Labels {
        me: "Yo".into(),
        person: "Persona {0}".into(),
        others: "Otros".into(),
        call: vec!["Llamada · {0}".into()],
        names: vec![],
    });
    notes.rename_speaker(&id, "p2", String::new()).unwrap();
    notes.rename_speaker(&id, "me", " ".into()).unwrap();
    let now = notes.get(&id).unwrap();
    assert_eq!(
        (now.speakers[0].name.as_str(), now.speakers[1].name.as_str()),
        ("Yo", "Persona 2")
    );
    let _ = std::fs::remove_dir_all(root);
}

/// Saves `ready_call` with another status in the store at `root`, as a new note.
fn store_note(root: &Path, status: NoteStatus) -> String {
    let store = NoteStore::at(root.to_path_buf()).unwrap();
    let id = store.create(50_000).unwrap();
    let mut note = ready_call(&id);
    note.status = status;
    note.error = (status == NoteStatus::Failed).then(|| delia_core::note::NoteError {
        code: ErrorCode::DecodeFailed,
        detail: String::new(),
    });
    store.save(&note).unwrap();
    id
}

// spec: note R18 R19 R20, recording R32
#[test]
fn a_transcript_takes_no_change_while_a_run_of_it_waits_or_runs_and_its_title_does() {
    let (root, store) = temp_store("edits-queued");
    let a = store.create(1000).unwrap();
    store.save(&ready_call(&a)).unwrap();
    write_wav(&store.audio_path(&a, SourceKind::Microphone), 1.0, 0.1);
    // B keeps the runner busy at launch while A waits for its run.
    let b = store.create(5000).unwrap();
    store.save(&note(&b, NoteStatus::Processing)).unwrap();
    write_wav(&store.audio_path(&b, SourceKind::Microphone), 1.0, 0.1);
    let (engines, reached, release) = held_engines();
    let notes = open(store, engines);
    reached.recv_timeout(IDLE).unwrap();

    notes.retranscribe(&a).unwrap();
    assert_eq!(
        notes.rename_speaker(&a, "p2", "Ana".into()),
        Err(ActionError::Changed),
        "queued"
    );
    assert_eq!(
        notes.edit_line(&a, "l2", 600, "x".into()),
        Err(ActionError::Changed)
    );
    notes.rename(&a, "Still renamed".into()).unwrap();
    release.send(()).unwrap();
    assert!(notes.wait_idle(IDLE));
    let done = notes.get(&a).unwrap();
    assert_eq!(done.title, "Still renamed");
    assert!(!done.edited);
    assert!(done.lines.iter().all(|l| l.text != "x"), "{:?}", done.lines);
    let _ = std::fs::remove_dir_all(root);
}

// spec: note R19
#[test]
fn undo_takes_back_only_the_notes_last_merge() {
    let (root, store) = temp_store("merge-twice");
    let id = store.create(1000).unwrap();
    let mut ready = ready_call(&id);
    let mut third = ready.speakers[1].clone();
    (third.id, third.name) = ("p3".into(), "Person 3".into());
    ready.speakers.push(third);
    store.save(&ready).unwrap();
    let notes = open(store, FakeEngines::new());
    assert!(notes.wait_idle(IDLE));
    notes.merge_speakers(&id, "p2", "me").unwrap();
    let first = notes.get(&id).unwrap();
    notes.merge_speakers(&id, "p3", "me").unwrap();
    assert_eq!(
        notes.unmerge_speakers(&id, "p2"),
        Err(ActionError::Changed),
        "an earlier merge's Undo"
    );
    notes.unmerge_speakers(&id, "p3").unwrap();
    assert_eq!(notes.get(&id).unwrap(), first);
    let _ = std::fs::remove_dir_all(root);
}

// spec: note R19
#[test]
fn a_new_transcript_ends_the_undo_of_a_merge() {
    let (root, store) = temp_store("merge-retranscribe");
    let id = store.create(1000).unwrap();
    store.save(&ready_call(&id)).unwrap();
    write_wav(&store.audio_path(&id, SourceKind::Microphone), 2.0, 0.1);
    let notes = open(store, FakeEngines::new());
    assert!(notes.wait_idle(IDLE));
    notes.merge_speakers(&id, "p2", "me").unwrap();
    notes.retranscribe(&id).unwrap();
    assert!(notes.wait_idle(IDLE));
    let done = notes.get(&id).unwrap();
    assert_eq!(done.status, NoteStatus::Ready);
    assert!(done.speakers.iter().all(|s| s.id != "p2"), "a new p2");
    assert_eq!(notes.unmerge_speakers(&id, "p2"), Err(ActionError::Changed));
    assert_eq!(notes.get(&id).unwrap(), done);
    let _ = std::fs::remove_dir_all(root);
}

// spec: note R19, setup R24
#[test]
fn a_merge_knows_the_names_delia_gave_in_another_language() {
    let (root, store) = temp_store("merge-language");
    let id = store.create(1000).unwrap();
    let mut ready = ready_call(&id);
    let mut third = ready.speakers[1].clone();
    (third.id, third.name) = ("p3".into(), "Ana".into());
    ready.speakers.push(third);
    store.save(&ready).unwrap();
    let notes = open(store, FakeEngines::new());
    assert!(notes.wait_idle(IDLE));
    notes.set_labels(Labels {
        me: "Yo".into(),
        person: "Persona {0}".into(),
        others: "Otros".into(),
        call: vec!["Llamada · {0}".into()],
        names: vec![
            ["Me".into(), "Person {0}".into(), "Others".into()],
            ["Yo".into(), "Persona {0}".into(), "Otros".into()],
        ],
    });
    notes.merge_speakers(&id, "p3", "p2").unwrap();
    assert_eq!(notes.get(&id).unwrap().speakers[1].name, "Ana");
    let _ = std::fs::remove_dir_all(root);
}

// spec: note R20, recording R32
#[test]
fn retranscribe_of_an_edited_note_replaces_the_changes_and_clears_edited() {
    let (root, store) = temp_store("retranscribe-edited");
    let id = store.create(1000).unwrap();
    store.save(&ready_call(&id)).unwrap();
    write_wav(&store.audio_path(&id, SourceKind::Microphone), 2.0, 0.1);
    let notes = open(store, FakeEngines::new());
    assert!(notes.wait_idle(IDLE));
    notes.rename(&id, "Budget call".into()).unwrap();
    notes.rename_speaker(&id, "p2", "Ana".into()).unwrap();
    notes
        .edit_line(&id, "l2", 600, "The budget is fine.".into())
        .unwrap();
    assert!(notes.get(&id).unwrap().edited);

    notes.retranscribe(&id).unwrap();
    assert!(notes.wait_idle(IDLE));
    let done = notes.get(&id).unwrap();
    assert_eq!(done.status, NoteStatus::Ready);
    assert!(
        !done.edited,
        "the new transcript holds no change of the user's"
    );
    assert!(
        done.lines.iter().all(|l| l.text != "The budget is fine."),
        "{:?}",
        done.lines
    );
    assert!(done.speakers.iter().all(|s| s.name != "Ana"));
    assert_eq!(
        done.title, "Budget call",
        "the title is no part of the transcript"
    );
    assert_eq!(
        NoteStore::at(root.clone()).unwrap().load(&id).unwrap(),
        done
    );
    let _ = std::fs::remove_dir_all(root);
}

// spec: recording R32
#[test]
fn retranscribe_replaces_the_lines_and_keeps_the_language() {
    let (root, store) = temp_store("retranscribe");
    let id = store.create(1000).unwrap();
    let mut ready = note(&id, NoteStatus::Ready);
    ready.end_ms = Some(3000);
    ready.language = Language::Russian;
    ready.speakers = vec![me_speaker()];
    ready.lines = vec![Line {
        id: "l1".into(),
        speaker: "me".into(),
        start_ms: 0,
        end_ms: 500,
        text: "the old transcript".into(),
    }];
    store.save(&ready).unwrap();
    write_wav(&store.audio_path(&id, SourceKind::Microphone), 2.0, 0.1);
    let engines = FakeEngines::new();
    let notes = open(store, engines.clone());
    assert!(notes.wait_idle(IDLE));
    assert!(notes.audio_kept(&id));

    notes.retranscribe(&id).unwrap();
    assert!(notes.wait_idle(IDLE));
    let done = notes.get(&id).unwrap();
    assert_eq!(done.status, NoteStatus::Ready);
    assert!(
        !done.lines.is_empty() && done.lines.iter().all(|l| l.text.contains("привет")),
        "{:?}",
        done.lines
    );
    assert_eq!(done.language, Language::Russian, "the saved language stays");
    assert_eq!(engines.loads.load(Ordering::Relaxed), 1);
    assert!(notes.retranscribe(&id).is_ok(), "the audio is still there");
    let _ = std::fs::remove_dir_all(root);
}

// spec: recording R31 R32
#[test]
fn audio_is_kept_only_while_every_source_of_the_recording_has_its_wav() {
    let (root, store) = temp_store("audio-kept-every-source");
    let id = store.create(1000).unwrap();
    let mut ready = note(&id, NoteStatus::Ready);
    ready.end_ms = Some(2000);
    ready.speakers = vec![me_speaker()];
    ready.sources.push(SourceInfo {
        kind: SourceKind::System,
        devices: vec!["Speakers".into()],
        received: true,
        peak_permille: 10,
        warnings: Vec::new(),
    });
    store.save(&ready).unwrap();
    write_wav(&store.audio_path(&id, SourceKind::Microphone), 1.0, 0.1);
    write_wav(&store.audio_path(&id, SourceKind::System), 1.0, 0.1);
    let notes = open(store, FakeEngines::new());
    assert!(notes.wait_idle(IDLE));
    assert!(notes.audio_kept(&id), "both WAVs are there");

    // A sweep deleted the computer's sound and could not delete the microphone's (R31).
    std::fs::remove_file(root.join(&id).join("system.wav")).unwrap();
    assert!(
        !notes.audio_kept(&id),
        "the computer's sound recorded, and its WAV is gone"
    );
    assert_eq!(
        notes.retranscribe(&id),
        Err(ActionError::Changed),
        "one surviving WAV never replaces a transcript made from two"
    );
    assert!(notes.wait_idle(IDLE));
    assert_eq!(notes.get(&id).unwrap().lines, ready.lines);
    let _ = std::fs::remove_dir_all(root);
}

// spec: recording R22 R32
#[test]
fn a_transcript_with_both_sides_is_never_replaced_from_one_wav() {
    let line = |id: &str, speaker: &str, start_ms| Line {
        id: id.into(),
        speaker: speaker.into(),
        start_ms,
        end_ms: start_ms + 500,
        text: "Ship on Friday.".into(),
    };
    // Cut off while recording, while written again, and failed then retried, each with one WAV gone since.
    for (status, gone) in [
        (NoteStatus::Recording, SourceKind::System),
        (NoteStatus::Processing, SourceKind::Microphone),
        (NoteStatus::Failed, SourceKind::System),
    ] {
        let (root, store) = temp_store(&format!("one-side-{}", status.as_str()));
        let id = store.create(1000).unwrap();
        let mut both = note(&id, status);
        if status == NoteStatus::Failed {
            both.error = Some(NoteError {
                code: ErrorCode::DecodeFailed,
                detail: String::new(),
            });
        }
        both.speakers = vec![
            me_speaker(),
            Speaker {
                id: "p2".into(),
                name: "Ana".into(),
                color: 1,
                is_me: false,
                voice_print: None,
            },
        ];
        both.lines = vec![line("l1", "me", 0), line("l2", "p2", 600)];
        both.sources = [SourceKind::Microphone, SourceKind::System]
            .map(|kind| SourceInfo {
                kind,
                devices: vec!["Device".into()],
                received: true,
                peak_permille: 10,
                warnings: Vec::new(),
            })
            .into();
        store.save(&both).unwrap();
        for kind in [SourceKind::Microphone, SourceKind::System] {
            if kind != gone {
                write_wav(&store.audio_path(&id, kind), 1.0, 0.1);
            }
        }
        let notes = open(store, FakeEngines::new());
        if status == NoteStatus::Failed {
            notes.retry(&id).unwrap();
        }
        assert!(notes.wait_idle(IDLE));
        let after = notes.get(&id).unwrap();
        assert_eq!(after.status, NoteStatus::Failed, "{gone:?}");
        assert_eq!(
            after.error.as_ref().map(|e| e.code),
            Some(ErrorCode::AudioMissing)
        );
        assert_eq!(after.lines, both.lines, "both sides stay");
        let kept = NoteStore::at(root.clone()).unwrap();
        let left = [SourceKind::Microphone, SourceKind::System]
            .into_iter()
            .filter(|kind| kept.audio_path(&id, *kind).exists())
            .count();
        assert_eq!(left, 1, "the audio left stays");
        let _ = std::fs::remove_dir_all(root);
    }
}

// spec: recording R2
#[test]
fn a_system_only_recording_is_transcribed_as_the_others() {
    let (root, store) = temp_store("system-only");
    let id = store.create(1000).unwrap();
    store.save(&note(&id, NoteStatus::Processing)).unwrap();
    // The microphone's WAV is gone (a sweep that stopped halfway); the computer's sound is still there.
    write_wav(&store.audio_path(&id, SourceKind::System), 2.0, 0.1);

    let notes = open(store, FakeEngines::new());
    assert!(notes.wait_idle(IDLE), "the runner finished");
    let done = notes.get(&id).unwrap();
    assert_eq!(done.status, NoteStatus::Ready, "{done:?}");
    assert!(
        !done.lines.is_empty(),
        "the computer's sound was transcribed"
    );
    assert!(
        done.lines.iter().all(|l| l.speaker != "me"),
        "the computer's words are not Me: {:?}",
        done.lines
    );
    let _ = std::fs::remove_dir_all(root);
}

// spec: recording R7 R32. A present but unusable track is not a source that never
// opened. Even a first transcription must not quietly omit that side of the call.
#[test]
fn a_non_file_source_does_not_silently_drop_one_side_on_the_first_run() {
    let (root, store) = temp_store("not-a-source");
    let id = store.create(1000).unwrap();
    let mut both = note(&id, NoteStatus::Processing);
    let mut second = both.sources[0].clone();
    second.kind = SourceKind::System;
    both.sources.push(second);
    store.save(&both).unwrap();
    let mic = store.audio_path(&id, SourceKind::Microphone);
    write_wav(&mic, 1.0, 0.1);
    std::fs::create_dir(store.audio_path(&id, SourceKind::System)).unwrap();
    let notes = open(store, FakeEngines::new());
    assert!(notes.wait_idle(IDLE));
    let result = notes.get(&id).unwrap();
    assert_eq!(result.status, NoteStatus::Failed);
    assert_eq!(
        result.error.map(|e| e.code),
        Some(ErrorCode::AudioUnreadable)
    );
    assert!(mic.is_file());
    let _ = std::fs::remove_dir_all(root);
}

// spec: recording R7
#[test]
fn a_wav_unreadable_at_decode_fails_with_audio_unreadable() {
    let (root, store) = temp_store("unreadable-at-decode");
    let id = store.create(1000).unwrap();
    store.save(&note(&id, NoteStatus::Processing)).unwrap();
    write_wav(&store.audio_path(&id, SourceKind::Microphone), 1.0, 0.1);
    let system = store.audio_path(&id, SourceKind::System);
    write_wav(&system, 1.0, 0.1);
    let engines = FakeEngines::new();
    *engines.before.lock().unwrap() = Some(Box::new(move || {
        // After prepare read both WAVs, the computer's sound can no longer be read: its file became a folder.
        std::fs::remove_file(&system).unwrap();
        std::fs::create_dir(&system).unwrap();
    }));

    let notes = open(store, engines);
    assert!(notes.wait_idle(IDLE), "the runner finished");
    let failed = notes.get(&id).unwrap();
    assert_eq!(failed.status, NoteStatus::Failed, "{failed:?}");
    assert_eq!(
        failed.error.as_ref().map(|e| e.code),
        Some(ErrorCode::AudioUnreadable)
    );
    assert!(root.join(&id).join("mic.wav").exists(), "the audio is kept");
    let _ = std::fs::remove_dir_all(root);
}

#[test]
fn a_wav_that_shrank_before_decoding_fails_with_no_english_detail() {
    let (root, store) = temp_store("shrank-at-decode");
    let id = store.create(1000).unwrap();
    store.save(&note(&id, NoteStatus::Processing)).unwrap();
    let mic = store.audio_path(&id, SourceKind::Microphone);
    write_wav(&mic, 40.0, 0.1); // two chunks
    let engines = FakeEngines::new();
    let path = mic.clone();
    *engines.before.lock().unwrap() = Some(Box::new(move || {
        // After prepare planned it and the first chunk was read, the WAV loses everything but its header.
        let file = std::fs::OpenOptions::new().write(true).open(&path).unwrap();
        file.set_len(44).unwrap();
    }));

    let notes = open(store, engines);
    assert!(notes.wait_idle(IDLE));
    let error = notes.get(&id).unwrap().error.unwrap();
    assert_eq!(error.code, ErrorCode::AudioUnreadable);
    // The window words the error from its code; a detail is only what the OS said.
    assert_eq!(error.detail, "");
    let _ = std::fs::remove_dir_all(root);
}

#[test]
fn a_file_that_is_not_a_wav_fails_with_no_english_detail() {
    let (root, store) = temp_store("not-a-wav");
    let id = store.create(1000).unwrap();
    store.save(&note(&id, NoteStatus::Processing)).unwrap();
    std::fs::write(store.audio_path(&id, SourceKind::Microphone), b"").unwrap();

    let notes = open(store, FakeEngines::new());
    assert!(notes.wait_idle(IDLE));
    let error = notes.get(&id).unwrap().error.unwrap();
    assert_eq!(error.code, ErrorCode::AudioUnreadable);
    assert_eq!(error.detail, "", "Delia's own reason goes to the log");
    let _ = std::fs::remove_dir_all(root);
}

// spec: recording R32
#[test]
fn retranscribe_of_a_note_whose_audio_was_swept_meanwhile_leaves_it_ready() {
    let (root, store) = temp_store("retranscribe-swept");
    // A: ready, its audio kept, re-transcription asked for while the runner is still busy with B.
    let a = store.create(1000).unwrap();
    let mut ready = note(&a, NoteStatus::Ready);
    ready.end_ms = Some(2000);
    ready.speakers = vec![me_speaker()];
    ready.lines = vec![Line {
        id: "l1".into(),
        speaker: "me".into(),
        start_ms: 0,
        end_ms: 500,
        text: "the first transcript".into(),
    }];
    store.save(&ready).unwrap();
    let a_mic = store.audio_path(&a, SourceKind::Microphone);
    write_wav(&a_mic, 1.0, 0.1);
    // B: still processing at launch; while it runs, A's audio goes (B's sweep after its save).
    let b = store.create(5000).unwrap();
    store.save(&note(&b, NoteStatus::Processing)).unwrap();
    write_wav(&store.audio_path(&b, SourceKind::Microphone), 1.0, 0.1);
    let (queued, wait_queued) = std::sync::mpsc::channel::<()>();
    let engines = FakeEngines::new();
    *engines.before.lock().unwrap() = Some(Box::new(move || {
        wait_queued.recv().unwrap();
        std::fs::remove_file(&a_mic).unwrap();
    }));

    let notes = open(store, engines);
    notes.retranscribe(&a).unwrap();
    queued.send(()).unwrap();
    assert!(notes.wait_idle(IDLE), "the runner finished");
    let kept = notes.get(&a).unwrap();
    assert_eq!(kept.status, NoteStatus::Ready, "{kept:?}");
    assert_eq!(kept.error, None);
    assert_eq!(kept.lines[0].text, "the first transcript");
    let on_disk = NoteStore::at(root.clone()).unwrap().list();
    let saved = on_disk.notes.iter().find(|n| n.id == a).unwrap();
    assert_eq!(saved.status, NoteStatus::Ready, "the file says ready too");
    let _ = std::fs::remove_dir_all(root);
}

// spec: recording R32
#[test]
fn a_second_retranscribe_of_a_note_already_queued_is_refused() {
    let (root, store) = temp_store("retranscribe-twice");
    let a = store.create(1000).unwrap();
    let mut ready = note(&a, NoteStatus::Ready);
    ready.end_ms = Some(2000);
    ready.speakers = vec![me_speaker()];
    store.save(&ready).unwrap();
    write_wav(&store.audio_path(&a, SourceKind::Microphone), 1.0, 0.1);
    // B keeps the runner busy at launch until both clicks are in.
    let b = store.create(5000).unwrap();
    store.save(&note(&b, NoteStatus::Processing)).unwrap();
    write_wav(&store.audio_path(&b, SourceKind::Microphone), 1.0, 0.1);
    let (clicked, wait_clicked) = std::sync::mpsc::channel::<()>();
    let engines = FakeEngines::new();
    *engines.before.lock().unwrap() = Some(Box::new(move || wait_clicked.recv().unwrap()));

    let notes = open(store, engines);
    notes.retranscribe(&a).unwrap();
    assert_eq!(
        notes.retranscribe(&a),
        Err(ActionError::Changed),
        "a double click runs one transcription"
    );
    clicked.send(()).unwrap();
    assert!(notes.wait_idle(IDLE));
    assert_eq!(notes.get(&a).unwrap().status, NoteStatus::Ready);
    assert!(
        notes.retranscribe(&a).is_ok(),
        "once it ran, it can run again"
    );
    assert!(notes.wait_idle(IDLE));
    let _ = std::fs::remove_dir_all(root);
}

// spec: recording R30 R32
#[test]
fn retranscribe_refuses_an_engine_that_is_not_installed() {
    let (root, store) = temp_store("retranscribe-no-engine");
    let id = store.create(1000).unwrap();
    let mut ready = note(&id, NoteStatus::Ready);
    ready.end_ms = Some(2000);
    ready.speakers = vec![me_speaker()];
    store.save(&ready).unwrap();
    write_wav(&store.audio_path(&id, SourceKind::Microphone), 1.0, 0.1);
    let notes = open(store, FakeEngines::with_installed(false));

    assert_eq!(notes.retranscribe(&id), Err(ActionError::ModelMissing));
    assert!(notes.wait_idle(IDLE));
    let kept = notes.get(&id).unwrap();
    assert_eq!(kept.status, NoteStatus::Ready, "{kept:?}");
    assert_eq!(kept.error, None);
    let _ = std::fs::remove_dir_all(root);
}
// spec: recording R22 R31
#[test]
fn launch_sweeps_ready_audio_over_the_budget_and_keeps_failed_audio() {
    let (root, store) = temp_store("launch-sweep");
    let ready = store.create(1000).unwrap();
    let mut done = note(&ready, NoteStatus::Ready);
    done.end_ms = Some(2000);
    done.speakers = vec![me_speaker()];
    store.save(&done).unwrap();
    write_wav(&store.audio_path(&ready, SourceKind::Microphone), 1.0, 0.1);
    let failed = store.create(3000).unwrap();
    store.save(&note(&failed, NoteStatus::Failed)).unwrap();
    write_wav(&store.audio_path(&failed, SourceKind::Microphone), 1.0, 0.1);

    let notes = open_with_budget(store, FakeEngines::new(), 1);
    assert!(notes.wait_idle(IDLE));
    assert!(
        !root.join(&ready).join("mic.wav").exists(),
        "a ready note's audio over the budget is swept at launch"
    );
    assert!(!notes.audio_kept(&ready));
    assert!(
        root.join(&failed).join("mic.wav").exists(),
        "a failed note keeps its audio for Retry"
    );
    let _ = std::fs::remove_dir_all(root);
}

// spec: recording R22 R31 R47
#[test]
fn a_copy_owed_holds_its_notes_audio_from_every_sweep_until_it_is_released() {
    let (root, store) = temp_store("copy-held");
    let ready = |store: &NoteStore, start_ms: i64| {
        let id = store.create(start_ms).unwrap();
        let mut done = note(&id, NoteStatus::Ready);
        done.end_ms = Some(start_ms + 1000);
        done.speakers = vec![me_speaker()];
        store.save(&done).unwrap();
        write_wav(&store.audio_path(&id, SourceKind::Microphone), 1.0, 0.1);
        id
    };
    // The oldest note's copy is owed from an earlier launch; the next has none.
    let owed = ready(&store, 1000);
    let other = ready(&store, 2000);
    // A recording a crash cut short owes its copy at launch, asked while its note still says it records.
    let cut = store.create(3000).unwrap();
    store.save(&note(&cut, NoteStatus::Recording)).unwrap();
    write_wav(&store.audio_path(&cut, SourceKind::Microphone), 1.0, 0.1);
    let asked = Arc::new(Mutex::new(Vec::new()));
    let notes = Notes::open_with_settings(
        store,
        FakeEngines::new(),
        Arc::new(SystemRequired::new("Delia test")),
        Labels {
            me: "Me".into(),
            person: "Person {0}".into(),
            others: "Others".into(),
            call: vec!["Call · {0}".into()],
            names: vec![],
        },
        Opening {
            retention_bytes: 1,
            vocabulary: Vec::new(),
            copies: Copies {
                held: vec![owed.clone()],
                owe: Arc::new({
                    let (asked, root) = (Arc::clone(&asked), root.clone());
                    move |id, _| {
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
    );
    assert!(notes.wait_idle(IDLE));
    assert_eq!(*asked.lock().unwrap(), vec![(cut.clone(), true)]);
    assert_eq!(notes.get(&cut).unwrap().status, NoteStatus::Ready);
    // Over the budget, the held audio stays, counted, and the note without a copy owed loses its own.
    assert!(notes.audio_kept(&owed));
    assert!(!notes.audio_kept(&other));
    assert!(notes.audio_kept(&cut));
    // Once released, the sweep that follows takes it.
    notes.release_audio(&[owed.clone(), cut.clone()]);
    assert!(notes.wait_idle(IDLE));
    assert!(!notes.audio_kept(&owed));
    assert!(!notes.audio_kept(&cut));
    let _ = std::fs::remove_dir_all(root);
}

// spec: recording R31
#[test]
fn the_budget_counts_only_finished_notes_audio() {
    let (root, store) = temp_store("budget-ready-only");
    let ready = store.create(1000).unwrap();
    let mut done = note(&ready, NoteStatus::Ready);
    done.end_ms = Some(2000);
    store.save(&done).unwrap();
    let ready_mic = store.audio_path(&ready, SourceKind::Microphone);
    write_wav(&ready_mic, 1.0, 0.1);
    let failed = store.create(3000).unwrap();
    store.save(&note(&failed, NoteStatus::Failed)).unwrap();
    write_wav(&store.audio_path(&failed, SourceKind::Microphone), 5.0, 0.1);
    let budget = std::fs::metadata(&ready_mic).unwrap().len();

    let listing = store.list();
    delia_notes::sweep_audio(&store, &listing.notes, budget, None, |_| ()).unwrap();
    assert!(
        ready_mic.exists(),
        "the ready note's audio fits the budget; the failed note's is not counted"
    );
    let _ = std::fs::remove_dir_all(root);
}

// spec: recording R31 R32. Names alone do not make a recording available.
#[test]
fn directories_at_both_source_names_are_not_a_kept_recording() {
    let (root, store) = temp_store("kept-regular-sources");
    let id = store.create(1000).unwrap();
    let mut done = note(&id, NoteStatus::Ready);
    done.end_ms = Some(2000);
    store.save(&done).unwrap();
    for source in [SourceKind::Microphone, SourceKind::System] {
        std::fs::create_dir(store.audio_path(&id, source)).unwrap();
    }
    let notes = open(store, FakeEngines::new());
    assert!(notes.wait_idle(IDLE));
    assert!(!notes.audio_kept(&id));
    let _ = std::fs::remove_dir_all(root);
}

// spec: recording R31 R32. The copy in another folder is neither counted nor recycled.
#[cfg(unix)]
#[test]
fn a_link_does_not_charge_the_audio_budget_or_offer_delete_audio() {
    let (root, store) = temp_store("budget-sources");
    let id = store.create(1000).unwrap();
    let mut done = note(&id, NoteStatus::Ready);
    done.end_ms = Some(2000);
    store.save(&done).unwrap();
    let target = root.join("copy.wav");
    write_wav(&target, 1.0, 0.1);
    let link = store.audio_path(&id, SourceKind::Microphone);
    std::os::unix::fs::symlink(&target, &link).unwrap();
    delia_notes::sweep_audio(&store, &store.list().notes, 1, None, |_| panic!("no audio")).unwrap();
    let notes = open(store, FakeEngines::new());
    assert!(notes.wait_idle(IDLE));
    assert!(!notes.audio_left(&id));
    assert!(!notes.audio_kept(&id));
    notes.recycle_audio(&id, |_| panic!("no audio")).unwrap();
    assert!(link.is_symlink());
    assert!(target.is_file());
    let _ = std::fs::remove_dir_all(root);
}

// spec: recording R31 R32
#[test]
fn a_sweep_after_a_run_tells_the_app_which_note_lost_its_audio() {
    let (root, store) = temp_store("sweep-tells");
    let old = store.create(1000).unwrap();
    let mut done = note(&old, NoteStatus::Ready);
    done.end_ms = Some(2000);
    store.save(&done).unwrap();
    let old_mic = store.audio_path(&old, SourceKind::Microphone);
    write_wav(&old_mic, 1.0, 0.1);
    let new = store.create(5000).unwrap();
    store.save(&note(&new, NoteStatus::Processing)).unwrap();
    write_wav(&store.audio_path(&new, SourceKind::Microphone), 1.0, 0.1);
    // Room for one note's audio: the old note's fits at launch, and goes once the new one is ready.
    let budget = std::fs::metadata(&old_mic).unwrap().len();
    let changed = Arc::new(Mutex::new(Vec::new()));
    let seen = Arc::clone(&changed);
    let notes = Notes::open(
        store,
        FakeEngines::new(),
        Arc::new(SystemRequired::new("Delia test")),
        Labels {
            me: "Me".into(),
            person: "Person {0}".into(),
            others: "Others".into(),
            call: vec!["Call · {0}".into()],
            names: vec![],
        },
        budget,
        Arc::new(move |event| {
            if let NotesEvent::Changed(id) = event {
                seen.lock().unwrap().push(id);
            }
        }),
    );
    assert!(notes.wait_idle(IDLE));
    assert!(!old_mic.exists(), "the old note's audio was swept");
    assert!(!notes.audio_kept(&old));
    let changed = changed.lock().unwrap();
    assert_eq!(
        changed.last(),
        Some(&old),
        "the list hears of it: {changed:?}"
    );
    let _ = std::fs::remove_dir_all(root);
}

// spec: recording R5 R31
#[test]
fn the_ready_note_is_on_disk_before_its_audio_is_swept() {
    let (root, store) = temp_store("save-then-sweep");
    let id = store.create(1000).unwrap();
    store.save(&note(&id, NoteStatus::Processing)).unwrap();
    write_wav(&store.audio_path(&id, SourceKind::Microphone), 1.0, 0.1);
    // At each change the app hears of: what the note file says, and whether the audio is there.
    let seen = Arc::new(Mutex::new(Vec::new()));
    let (folder, heard) = (root.join(&id), Arc::clone(&seen));
    let notes = Notes::open(
        store,
        FakeEngines::new(),
        Arc::new(SystemRequired::new("Delia test")),
        Labels {
            me: "Me".into(),
            person: "Person {0}".into(),
            others: "Others".into(),
            call: vec!["Call · {0}".into()],
            names: vec![],
        },
        1, // one byte: the note's audio goes as soon as the note is ready
        Arc::new(move |event| {
            if let NotesEvent::Changed(_) = event {
                let status = std::fs::read(folder.join("note.json"))
                    .ok()
                    .and_then(|bytes| delia_store::note_file::parse_note(&bytes).ok())
                    .map(|note| note.status);
                heard
                    .lock()
                    .unwrap()
                    .push((status, folder.join("mic.wav").exists()));
            }
        }),
    );
    assert!(notes.wait_idle(IDLE));
    let seen = seen.lock().unwrap();
    assert!(
        seen.contains(&(Some(NoteStatus::Ready), true)),
        "the ready note was saved while its audio was there: {seen:?}"
    );
    assert!(
        seen.iter()
            .all(|(status, wav)| *wav || *status == Some(NoteStatus::Ready)),
        "no audio went before the ready note was on disk: {seen:?}"
    );
    assert_eq!(seen.last(), Some(&(Some(NoteStatus::Ready), false)));
    let _ = std::fs::remove_dir_all(root);
}
/// The note file of `id` as it is on disk.
fn on_disk(root: &Path, id: &str) -> Note {
    let bytes = std::fs::read(root.join(id).join("note.json")).unwrap();
    delia_store::note_file::parse_note(&bytes).unwrap()
}

// spec: note R11
#[test]
fn my_notes_typed_while_a_note_is_transcribed_survive_the_run() {
    let (root, store) = temp_store("my-notes-run");
    let id = store.create(1000).unwrap();
    // Typed during the recording, which was cut off: the run resumes it at launch.
    let mut recording = note(&id, NoteStatus::Recording);
    recording.my_notes = "Agenda".into();
    store.save(&recording).unwrap();
    write_wav(&store.audio_path(&id, SourceKind::Microphone), 2.0, 0.2);
    // The run waits where it loads its decoder until the test has typed.
    let engines = FakeEngines::new();
    let (parked, at_decoder) = std::sync::mpsc::channel::<()>();
    let (typed, go_on) = std::sync::mpsc::channel::<()>();
    *engines.before.lock().unwrap() = Some(Box::new(move || {
        parked.send(()).unwrap();
        go_on.recv().unwrap();
    }));

    let notes = open(store, engines);
    at_decoder
        .recv_timeout(IDLE)
        .expect("the run reached its decoder");
    let mid_run = notes.get(&id).unwrap();
    assert_eq!(mid_run.status, NoteStatus::Processing);
    assert_eq!(mid_run.my_notes, "Agenda");
    let text = "Agenda\n- Привет, мир 😀\n\n".to_string();
    notes.set_my_notes(&id, text.clone()).unwrap();
    assert_eq!(on_disk(&root, &id).my_notes, text, "saved at once");
    typed.send(()).unwrap();
    assert!(notes.wait_idle(IDLE));

    let done = notes.get(&id).unwrap();
    assert_eq!(done.status, NoteStatus::Ready, "{:?}", done.error);
    assert_eq!(done.lines[0].text, "hello", "the run wrote its transcript");
    assert_eq!(done.my_notes, text, "and kept what was typed meanwhile");
    assert_eq!(on_disk(&root, &id), done);
    let _ = std::fs::remove_dir_all(root);
}

// spec: note R11 R15
#[test]
fn my_notes_that_cannot_be_saved_leave_the_note_as_it_was() {
    let (root, store) = temp_store("my-notes-save-failed");
    let id = store.create(1000).unwrap();
    let mut ready = note(&id, NoteStatus::Ready);
    ready.end_ms = Some(2000);
    ready.my_notes = "saved".into();
    store.save(&ready).unwrap();
    let notes = open(store, FakeEngines::new());
    assert!(notes.wait_idle(IDLE));

    // Windows refuses replacing a read-only file; Unix rename checks its parent folder instead.
    let file = root.join(&id).join("note.json");
    let writable = std::fs::metadata(&file).unwrap().permissions();
    let mut read_only = writable.clone();
    read_only.set_readonly(true);
    std::fs::set_permissions(&file, read_only).unwrap();
    #[cfg(windows)]
    {
        assert!(matches!(
            notes.set_my_notes(&id, "lost?".into()),
            Err(ActionError::SaveFailed(_))
        ));
        assert_eq!(
            notes.get(&id).unwrap().my_notes,
            "saved",
            "the note keeps the saved text"
        );
    }
    #[cfg(target_os = "linux")]
    {
        notes.set_my_notes(&id, "updated".into()).unwrap();
        assert_eq!(
            on_disk(&root, &id).my_notes,
            "updated",
            "Unix atomically replaces the read-only inode"
        );
    }
    std::fs::set_permissions(&file, writable).unwrap();

    // R15: the note file became a folder, which can't be read: a ready note is not held, so it shows nothing and
    // takes no change, and its header stays listed until the next launch.
    std::fs::remove_file(&file).unwrap();
    std::fs::create_dir(&file).unwrap();
    assert_eq!(notes.get(&id), None);
    assert!(matches!(
        notes.set_my_notes(&id, "lost?".into()),
        Err(ActionError::SaveFailed(_))
    ));
    assert_eq!(notes.list().0[0].id, id);

    std::fs::remove_dir(&file).unwrap();
    NoteStore::at(root.clone()).unwrap().save(&ready).unwrap();
    notes.set_my_notes(&id, "lost? no".into()).unwrap();
    assert_eq!(on_disk(&root, &id).my_notes, "lost? no");
    assert_eq!(
        notes.set_my_notes("999999", "x".into()),
        Err(ActionError::NoNote)
    );
    let _ = std::fs::remove_dir_all(root);
}

fn draft_in(notes: &Notes) -> String {
    notes
        .draft("Call · 11-06 09:00".into(), "2026-11-06 09:00".into())
        .unwrap()
}

// spec: note R13 R14
#[test]
fn the_first_run_draft_is_saved_at_once_and_made_only_once() {
    let (root, store) = temp_store("draft-once");
    let notes = open(store, FakeEngines::new());

    let id = draft_in(&notes);
    let saved = on_disk(&root, &id);
    assert_eq!(saved.status, NoteStatus::Draft);
    assert_eq!(saved.my_notes, "");
    assert!(saved.sources.is_empty() && saved.lines.is_empty() && saved.end_ms.is_none());
    assert_eq!(notes.list().0, [saved.header()], "listed, newest first");
    assert_eq!(notes.get(&id), Some(saved));

    notes.set_my_notes(&id, "Agenda 😀".into()).unwrap();
    assert_eq!(draft_in(&notes), id, "the draft there is, not another");
    assert_eq!(on_disk(&root, &id).my_notes, "Agenda 😀");
    assert_eq!(notes.list().0.len(), 1);
    let _ = std::fs::remove_dir_all(root);
}

// spec: note R14
#[test]
fn a_launch_drops_drafts_nobody_typed_in_and_keeps_typed_ones() {
    let (root, store) = temp_store("draft-launch");
    let mut untyped = note("1000", NoteStatus::Draft);
    untyped.sources.clear();
    let mut typed = note("2000", NoteStatus::Draft);
    typed.sources.clear();
    typed.my_notes = "Before the call".into();
    let mut older = note("500", NoteStatus::Ready);
    older.end_ms = Some(600);
    for note in [&untyped, &typed, &older] {
        std::fs::create_dir(root.join(&note.id)).unwrap();
        store.save(note).unwrap();
    }

    let notes = open(store, FakeEngines::new());
    let ids: Vec<String> = notes.list().0.into_iter().map(|n| n.id).collect();
    assert_eq!(ids, ["2000", "500"]);
    assert!(
        !root.join("1000").exists(),
        "the untyped draft's folder is gone"
    );
    assert_eq!(notes.list().1, 0, "and it is not counted as unreadable");
    assert_eq!(
        draft_in(&notes),
        "2000",
        "a relaunch opens the typed draft again"
    );
    assert_eq!(on_disk(&root, "2000"), typed, "untouched");
    let _ = std::fs::remove_dir_all(root);
}

// spec: recording R40
#[test]
fn no_recording_has_no_level() {
    let (root, store) = temp_store("louder-level");
    let notes = open(store, FakeEngines::new());
    assert_eq!(notes.louder_level(), None);
    let _ = std::fs::remove_dir_all(root);
}

// spec: recording R40
#[test]
fn a_note_status_comes_from_memory() {
    let (root, store) = temp_store("note-status");
    let id = store.create(1000).unwrap();
    let mut ready = note(&id, NoteStatus::Ready);
    ready.end_ms = Some(2000);
    store.save(&ready).unwrap();
    let notes = open(store, FakeEngines::new());
    assert_eq!(notes.note_status(&id), Some(NoteStatus::Ready));
    assert_eq!(notes.note_status("no-such-note"), None);
    let _ = std::fs::remove_dir_all(root);
}

// spec: recording R40
#[test]
fn only_a_note_held_whole_gives_its_newest_line() {
    let (root, store) = temp_store("newest-line");
    let id = store.create(1000).unwrap();
    let mut ready = note(&id, NoteStatus::Ready);
    ready.end_ms = Some(2000);
    ready.speakers = vec![me_speaker()];
    ready.lines = vec![Line {
        id: "l1".into(),
        speaker: "me".into(),
        start_ms: 0,
        end_ms: 500,
        text: "a saved ready note's line".into(),
    }];
    store.save(&ready).unwrap();
    let notes = open(store, FakeEngines::new());
    assert_eq!(
        notes.newest_line(&id),
        Some(None),
        "a ready note saved is not held whole"
    );
    assert_eq!(notes.newest_line("no-such-note"), Some(None));
    let _ = std::fs::remove_dir_all(root);
}

// spec: recording R43
#[test]
fn audio_older_than_the_days_kept_goes_whatever_the_budget() {
    let (root, store) = temp_store("keep-days");
    // A note from 1970 is older than any number of days; one started now is not.
    let old = store.create(1000).unwrap();
    let mut done = note(&old, NoteStatus::Ready);
    done.end_ms = Some(2000);
    store.save(&done).unwrap();
    write_wav(&store.audio_path(&old, SourceKind::Microphone), 1.0, 0.1);
    let now = delia_store::now_ms();
    let new = store.create(now).unwrap();
    let mut fresh = note(&new, NoteStatus::Ready);
    fresh.start_ms = now;
    fresh.end_ms = Some(now + 1000);
    store.save(&fresh).unwrap();
    write_wav(&store.audio_path(&new, SourceKind::Microphone), 1.0, 0.1);

    let notes = open_with_budget(store, FakeEngines::new(), u64::MAX);
    assert!(notes.wait_idle(IDLE));
    assert!(
        notes.audio_kept(&old) && notes.audio_kept(&new),
        "no limit: both stay"
    );
    notes.set_retention(u64::MAX, Some(7));
    assert!(notes.wait_idle(IDLE), "the sweep runs on the runner");
    assert!(!notes.audio_kept(&old), "older than the days kept: gone");
    assert!(notes.audio_kept(&new), "newer: kept");
    assert!(
        root.join(&old).join("note.json").exists(),
        "the note itself stays"
    );
    let _ = std::fs::remove_dir_all(root);
}

// spec: collections R3
#[test]
fn a_note_saved_ready_is_heard_once_as_ready() {
    let (root, store) = temp_store("ready-event");
    let id = store.create(1000).unwrap();
    store.save(&note(&id, NoteStatus::Processing)).unwrap();
    write_wav(&store.audio_path(&id, SourceKind::Microphone), 1.0, 0.1);
    let heard = Arc::new(Mutex::new(Vec::new()));
    let ready = Arc::clone(&heard);
    let notes = Notes::open(
        store,
        FakeEngines::new(),
        Arc::new(SystemRequired::new("Delia test")),
        Labels {
            me: "Me".into(),
            person: "Person {0}".into(),
            others: "Others".into(),
            call: vec!["Call · {0}".into()],
            names: vec![],
        },
        u64::MAX,
        Arc::new(move |event| {
            if let NotesEvent::Ready(id) = event {
                ready.lock().unwrap().push(id);
            }
        }),
    );
    assert!(notes.wait_idle(IDLE));
    assert_eq!(notes.get(&id).unwrap().status, NoteStatus::Ready);
    assert_eq!(*heard.lock().unwrap(), vec![id.clone()]);
    let _ = std::fs::remove_dir_all(root);
}

// spec: import R3
#[test]
fn an_imported_file_is_a_note_in_its_place_transcribed_as_the_others() {
    let (root, store) = temp_store("import");
    for (start, end) in [(5_000, 6_000), (1_000, 2_000)] {
        let id = store.create(start).unwrap();
        let mut ready = note(&id, NoteStatus::Ready);
        ready.end_ms = Some(end);
        ready.speakers = vec![me_speaker()];
        store.save(&ready).unwrap();
    }
    let temp = store.import_temp().unwrap();
    write_wav(&temp, 2.0, 0.1);
    let notes = open(store, FakeEngines::new());
    assert!(notes.wait_idle(IDLE));
    let id = notes
        .import(
            "Team sync".into(),
            3_000,
            "2026-11-02 10:00".into(),
            &temp,
            2_000,
        )
        .unwrap();
    assert!(!temp.exists(), "the sound moved into the note");
    // An old file's note goes between the notes around its start, as the next launch lists them.
    let listed: Vec<String> = notes.list().0.into_iter().map(|n| n.id).collect();
    assert_eq!(
        listed,
        vec!["5000".to_string(), id.clone(), "1000".to_string()]
    );
    assert!(notes.wait_idle(IDLE));
    let done = notes.get(&id).unwrap();
    assert_eq!(done.status, NoteStatus::Ready, "{done:?}");
    assert_eq!(
        (done.title.as_str(), done.start_ms, done.end_ms),
        ("Team sync", 3_000, Some(5_000))
    );
    assert_eq!(done.sources.len(), 1);
    assert_eq!(done.sources[0].kind, SourceKind::System);
    assert!(
        !done.lines.is_empty() && done.lines.iter().all(|l| l.speaker != "me"),
        "{:?}",
        done.lines
    );
    assert!(
        notes.audio_kept(&id),
        "its sound is kept as a recording's is"
    );
    let _ = std::fs::remove_dir_all(root);
}

// spec: import R4
#[test]
fn an_import_that_cannot_be_placed_leaves_nothing_behind() {
    let (root, store) = temp_store("import-failed");
    let notes = open(store, FakeEngines::new());
    let missing = root.join("import.wav.1.1.tmp");
    assert!(
        notes
            .import(
                "Gone".into(),
                3_000,
                "2026-11-02 10:00".into(),
                &missing,
                1_000
            )
            .is_err()
    );
    assert!(notes.list().0.is_empty());
    assert!(!root.join("3000").exists(), "no folder is left");
    let _ = std::fs::remove_dir_all(root);
}

// spec: vocabulary R3
#[test]
fn a_note_saved_ready_is_written_by_the_users_vocabulary() {
    let (root, store) = temp_store("vocabulary");
    let id = store.create(1000).unwrap();
    store.save(&note(&id, NoteStatus::Processing)).unwrap();
    // The fake decoder hears "hello" in loud audio.
    write_wav(&store.audio_path(&id, SourceKind::Microphone), 1.0, 0.3);
    // The note queued at launch is written by the vocabulary the notes open with.
    let notes = Notes::open_with_settings(
        store,
        FakeEngines::new(),
        Arc::new(SystemRequired::new("Delia test")),
        Labels {
            me: "Me".into(),
            person: "Person {0}".into(),
            others: "Others".into(),
            call: vec!["Call · {0}".into()],
            names: vec![],
        },
        Opening {
            retention_bytes: u64::MAX,
            vocabulary: vec![("HELLO".into(), "Hallo".into())],
            copies: Copies::default(),
        },
        Arc::new(|_| ()),
    );
    assert!(notes.wait_idle(IDLE));
    let done = notes.get(&id).unwrap();
    assert_eq!(done.status, NoteStatus::Ready);
    assert!(!done.lines.is_empty());
    assert!(
        done.lines
            .iter()
            .all(|l| l.text.contains("Hallo") && !l.text.contains("hello")),
        "{:?}",
        done.lines
    );
    let _ = std::fs::remove_dir_all(root);
}

// spec: recording R45 note R24
#[test]
fn a_call_pauses_the_transcription_before_its_next_chunk_and_it_goes_on_where_it_was_once_the_call_ends()
 {
    let (root, store) = temp_store("call-pause");
    let id = store.create(1000).unwrap();
    store.save(&note(&id, NoteStatus::Processing)).unwrap();
    // 60 s: several chunks.
    write_wav(&store.audio_path(&id, SourceKind::Microphone), 60.0, 0.1);
    // The engine is missing at launch, so the note waits (R30) until the test is ready for its run.
    let engines = FakeEngines::with_installed(false);
    let (sent, reports) = mpsc::channel::<Progress>();
    let notes = Arc::new(Notes::open(
        store,
        engines.clone(),
        Arc::new(SystemRequired::new("Delia test")),
        Labels {
            me: "Me".into(),
            person: "Person {0}".into(),
            others: "Others".into(),
            call: vec!["Call · {0}".into()],
            names: vec![],
        },
        u64::MAX,
        Arc::new(move |event| {
            if let NotesEvent::Progress(progress) = event {
                let _ = sent.send(progress);
            }
        }),
    ));
    assert!(notes.wait_idle(IDLE));
    // The call starts while the first chunk is decoded, as the decoder loads for it.
    let caller = Arc::clone(&notes);
    *engines.before.lock().unwrap() = Some(Box::new(move || caller.set_call(true)));
    engines.installed.store(true, Ordering::Relaxed);
    notes.engines_changed();

    let mut seen = Vec::new();
    while seen
        .last()
        .is_none_or(|p: &Progress| p.stage != ProgressStage::Paused)
    {
        seen.push(reports.recv_timeout(IDLE).expect("a progress report"));
    }
    let [.., first, paused] = seen.as_slice() else {
        panic!("{seen:?}");
    };
    assert_eq!(first.stage, ProgressStage::Microphone);
    assert_eq!(
        (paused.done_ms, paused.total_ms),
        (first.done_ms, first.total_ms),
        "paused where the first chunk ended"
    );
    assert!(
        !notes.wait_idle(Duration::from_millis(300)),
        "the run waits"
    );
    assert_eq!(
        engines.decodes.load(Ordering::Relaxed),
        1,
        "the chunk under way finished; the next waits"
    );
    assert_eq!(notes.get(&id).unwrap().status, NoteStatus::Processing);
    assert_eq!(
        notes.progress().map(|p| p.stage),
        Some(ProgressStage::Paused),
        "a window opened meanwhile reads the pause"
    );

    notes.set_call(false);
    assert!(notes.wait_idle(IDLE));
    let after: Vec<Progress> = reports.try_iter().collect();
    assert_eq!(
        (after[0].stage.clone(), after[0].done_ms),
        (ProgressStage::Microphone, first.done_ms),
        "it goes on where it was"
    );
    let decoded: Vec<u64> = std::iter::once(first)
        .chain(&after[1..])
        .filter(|p| p.stage == ProgressStage::Microphone)
        .map(|p| p.done_ms)
        .collect();
    assert!(
        decoded.windows(2).all(|pair| pair[0] < pair[1]) && decoded.last() == Some(&first.total_ms),
        "each chunk in order, to the end: {decoded:?}"
    );
    let once = engines.decodes.load(Ordering::Relaxed);
    assert_eq!(once, decoded.len(), "nothing lost, nothing decoded twice");
    let done = notes.get(&id).unwrap();
    assert_eq!(done.status, NoteStatus::Ready, "{done:?}");

    // Re-transcribe waits for a call the same way, before its first chunk.
    notes.set_call(true);
    notes.retranscribe(&id).unwrap();
    assert!(!notes.wait_idle(Duration::from_millis(300)));
    assert_eq!(engines.decodes.load(Ordering::Relaxed), once);
    notes.set_call(false);
    assert!(notes.wait_idle(IDLE));
    assert_eq!(engines.decodes.load(Ordering::Relaxed), 2 * once);
    assert_eq!(notes.get(&id).unwrap().status, NoteStatus::Ready);
    let _ = std::fs::remove_dir_all(root);
}

// spec: recording R45 R33 note R24
#[test]
fn a_call_pauses_the_voices_before_their_next_part_and_they_go_on_once_it_ends() {
    let (root, store) = temp_store("call-pause-voices");
    let id = store.create(1000).unwrap();
    store.save(&note(&id, NoteStatus::Processing)).unwrap();
    // Me says one word; the computer's sound has one word per chunk, more than callWords.
    write_wav(&store.audio_path(&id, SourceKind::Microphone), 3.0, 0.1);
    write_wav(&store.audio_path(&id, SourceKind::System), 150.0, 0.2);
    let engines = FakeEngines::with_installed(false);
    *engines.diarizer.lock().unwrap() = Some(Ok(vec![
        turn("0", 0.0, 75.0, &[1.0, 0.0]),
        turn("1", 75.0, 150.0, &[0.0, 1.0]),
    ]));
    let (sent, reports) = mpsc::channel::<Progress>();
    let notes = Arc::new(Notes::open(
        store,
        engines.clone(),
        Arc::new(SystemRequired::new("Delia test")),
        Labels {
            me: "Me".into(),
            person: "Person {0}".into(),
            others: "Others".into(),
            call: vec!["Call · {0}".into()],
            names: vec![],
        },
        u64::MAX,
        Arc::new(move |event| {
            if let NotesEvent::Progress(progress) = event {
                let _ = sent.send(progress);
            }
        }),
    ));
    assert!(notes.wait_idle(IDLE));
    // The call starts as the last chunk of the computer's sound is decoded.
    let caller = Arc::clone(&notes);
    *engines.after_decode.lock().unwrap() = Some(Box::new(move |end| {
        if end >= 150.0 - 0.001 {
            caller.set_call(true);
        }
    }));
    engines.installed.store(true, Ordering::Relaxed);
    notes.engines_changed();

    let mut seen = Vec::new();
    while seen
        .last()
        .is_none_or(|p: &Progress| p.stage != ProgressStage::Paused)
    {
        seen.push(reports.recv_timeout(IDLE).expect("a progress report"));
    }
    let [.., speakers, paused] = seen.as_slice() else {
        panic!("{seen:?}");
    };
    assert_eq!(speakers.stage, ProgressStage::Speakers, "{seen:?}");
    assert_eq!(
        (paused.done_ms, paused.total_ms),
        (speakers.done_ms, speakers.total_ms)
    );
    assert!(
        !notes.wait_idle(Duration::from_millis(300)),
        "the run waits"
    );
    assert!(
        engines.diarized.lock().unwrap().is_empty(),
        "no part of the voices while the call is on"
    );
    notes.set_call(false);
    assert!(notes.wait_idle(IDLE));
    assert_eq!(
        *engines.diarized.lock().unwrap(),
        [150 * SAMPLE_RATE as usize]
    );
    let done = notes.get(&id).unwrap();
    assert_eq!(done.status, NoteStatus::Ready, "{:?}", done.error);
    assert_eq!(done.speakers.len(), 3, "Me and the two voices");
    let _ = std::fs::remove_dir_all(root);
}
