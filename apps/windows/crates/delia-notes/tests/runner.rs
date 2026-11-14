// Spec: docs/specs/recording.md
// The runner and the recorder over a real note store: launch resumes unfinished notes (R22), warnings survive
// (R23), silence still saves (R24), and failures keep the audio for Retry (R6, R7, R9).

use delia_audio::{SAMPLE_RATE, WavWriter};
use delia_core::note::{
    CaptureWarning, ErrorCode, Language, Line, Note, NoteStatus, SourceInfo, SourceKind, Speaker,
};
use delia_core::transcript::{TimedWord, Turn};
use delia_notes::{ActionError, Decoder, Engines, Labels, Notes, NotesEvent, SystemRequired};
use delia_speech::EngineKind;
use delia_store::notes::NoteStore;
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicBool, AtomicUsize, Ordering};
use std::sync::{Arc, Mutex, Weak};
use std::time::Duration;

/// A decoder that returns one word per chunk, and none for a chunk that only holds quiet noise (below 0.05), as a
/// recognizer hears no words in it. Parakeet's word is Cyrillic for audio up to 0.15 and Latin above, GigaAM's always
/// Latin, so Auto routing is visible. It can fail on its n-th call.
struct FakeDecoder {
    kind: EngineKind,
    fail_on: Option<usize>,
    calls: AtomicUsize,
    /// Every chunk any decoder of the engines decoded.
    decodes: Arc<AtomicUsize>,
}

impl Decoder for FakeDecoder {
    fn decode(&self, chunk: &[f32], offset_seconds: f64) -> Option<Vec<TimedWord>> {
        let call = self.calls.fetch_add(1, Ordering::Relaxed) + 1;
        self.decodes.fetch_add(1, Ordering::Relaxed);
        if Some(call) == self.fail_on {
            return None;
        }
        let loudest = chunk.iter().fold(0.0f32, |m, s| m.max(s.abs()));
        if loudest < 0.05 {
            return Some(Vec::new());
        }
        let text: String = if self.kind == EngineKind::GigaAm {
            "privet".into()
        } else if loudest > 0.15 {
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
    gigaam_installed: AtomicBool,
    /// Whether GigaAM's setup step is pending or running; Parakeet's never is.
    gigaam_downloading: AtomicBool,
    fail_next: Mutex<Option<usize>>,
    before: Mutex<Option<Box<dyn Fn() + Send>>>,
    seen: Mutex<Vec<&'static str>>,
    decodes: Arc<AtomicUsize>,
    /// The diarizer: not installed while `None`, else what every call answers.
    diarizer: Mutex<Option<Result<Vec<Turn>, String>>>,
    /// The sample count of each recording the diarizer was given.
    diarized: Mutex<Vec<usize>>,
    /// Every decoder built, to tell whether one is still loaded.
    built: Mutex<Vec<Weak<dyn Decoder>>>,
    /// How many decoders were still loaded at each diarizer call.
    loaded_at_diarize: Mutex<Vec<usize>>,
}

impl FakeEngines {
    fn new() -> Arc<FakeEngines> {
        Self::with_installed(true)
    }

    fn with_installed(installed: bool) -> Arc<FakeEngines> {
        Arc::new(FakeEngines {
            installed: AtomicBool::new(installed),
            gigaam_installed: AtomicBool::new(false),
            gigaam_downloading: AtomicBool::new(false),
            fail_next: Mutex::new(None),
            before: Mutex::new(None),
            seen: Mutex::new(Vec::new()),
            decodes: Arc::new(AtomicUsize::new(0)),
            diarizer: Mutex::new(None),
            diarized: Mutex::new(Vec::new()),
            built: Mutex::new(Vec::new()),
            loaded_at_diarize: Mutex::new(Vec::new()),
        })
    }
}

impl Engines for FakeEngines {
    fn installed(&self, kind: EngineKind) -> bool {
        match kind {
            EngineKind::Parakeet => self.installed.load(Ordering::Relaxed),
            EngineKind::GigaAm => self.gigaam_installed.load(Ordering::Relaxed),
        }
    }

    fn downloading(&self, kind: EngineKind) -> bool {
        kind == EngineKind::GigaAm && self.gigaam_downloading.load(Ordering::Relaxed)
    }

    fn decoder(&self, kind: EngineKind) -> Result<Arc<dyn Decoder>, String> {
        if let Some(before) = self.before.lock().unwrap().take() {
            before();
        }
        self.seen.lock().unwrap().push(match kind {
            EngineKind::Parakeet => "parakeet",
            EngineKind::GigaAm => "gigaam",
        });
        let fail_on = self.fail_next.lock().unwrap().take();
        let decoder: Arc<dyn Decoder> = Arc::new(FakeDecoder {
            kind,
            fail_on,
            calls: AtomicUsize::new(0),
            decodes: Arc::clone(&self.decodes),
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
        },
        retention_bytes,
        Arc::new(|_| ()),
    )
}

/// The notes, and every engine they asked to download first (setup R17).
fn open_hearing_needs(
    store: NoteStore,
    engines: Arc<FakeEngines>,
) -> (Notes, Arc<Mutex<Vec<EngineKind>>>) {
    let needs = Arc::new(Mutex::new(Vec::new()));
    let heard = Arc::clone(&needs);
    let notes = Notes::open(
        store,
        engines,
        Arc::new(SystemRequired::new("Delia test")),
        Labels {
            me: "Me".into(),
            person: "Person {0}".into(),
            others: "Others".into(),
        },
        u64::MAX,
        Arc::new(move |event| {
            if let NotesEvent::NeedsEngine(kind) = event {
                heard.lock().unwrap().push(kind);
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

/// Asserts that the note waits for `kind`: still processing, with no error, its audio kept and nothing decoded.
fn assert_waits(notes: &Notes, root: &Path, id: &str, kind: EngineKind) {
    let waiting = notes.get(id).unwrap();
    assert_eq!(waiting.status, NoteStatus::Processing, "{waiting:?}");
    assert_eq!(waiting.error, None, "a missing engine is not a failure");
    assert_eq!(notes.waiting(id), Some(kind));
    assert!(root.join(id).join("mic.wav").exists(), "the audio is kept");
}

// spec: recording R30
#[test]
fn a_note_whose_engine_is_missing_waits_and_runs_when_the_engine_lands() {
    let (root, store) = temp_store("waits-for-engine");
    let id = store.create(1000).unwrap();
    store.save(&note(&id, NoteStatus::Processing)).unwrap();
    write_wav(&store.audio_path(&id, SourceKind::Microphone), 1.0, 0.1);
    let engines = FakeEngines::with_installed(false);

    let notes = open(store, engines.clone());
    assert!(
        notes.wait_idle(IDLE),
        "a waiting note does not hold the runner"
    );
    assert_waits(&notes, &root, &id, EngineKind::Parakeet);
    assert_eq!(engines.decodes.load(Ordering::Relaxed), 0);

    // Setup installs Parakeet and says so.
    engines.installed.store(true, Ordering::Relaxed);
    notes.engines_changed();
    assert!(notes.wait_idle(IDLE));
    let done = notes.get(&id).unwrap();
    assert_eq!(done.status, NoteStatus::Ready, "{done:?}");
    assert_eq!(notes.waiting(&id), None);
    assert!(!done.lines.is_empty());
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
    assert_waits(&notes, &root, &id, EngineKind::Parakeet);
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
    assert_waits(&notes, &root, &id, EngineKind::Parakeet);
    drop(notes);

    // The engine is installed later, and the next launch transcribes the note.
    let notes = open(NoteStore::at(root.clone()).unwrap(), FakeEngines::new());
    assert!(notes.wait_idle(IDLE));
    assert_eq!(notes.get(&id).unwrap().status, NoteStatus::Ready);
    assert_eq!(notes.waiting(&id), None);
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
    assert_waits(&notes, &root, &id, EngineKind::Parakeet);
    drop(notes);
    let saved = std::fs::read_to_string(root.join(&id).join("note.json")).unwrap();
    assert!(saved.contains("\"status\": \"processing\""), "{saved}");

    // Launched again before the engine came: it waits again.
    let notes = open(
        NoteStore::at(root.clone()).unwrap(),
        FakeEngines::with_installed(false),
    );
    assert!(notes.wait_idle(IDLE));
    assert_waits(&notes, &root, &id, EngineKind::Parakeet);
    let _ = std::fs::remove_dir_all(root);
}

// spec: recording R22 R29 R30 setup R17
#[test]
fn a_note_waiting_at_launch_asks_for_its_engine_first() {
    let (root, store) = temp_store("needs-engine");
    let russian = store.create(1000).unwrap();
    let mut waiting = note(&russian, NoteStatus::Processing);
    waiting.language = Language::Russian;
    store.save(&waiting).unwrap();
    write_wav(
        &store.audio_path(&russian, SourceKind::Microphone),
        1.0,
        0.1,
    );
    let auto = store.create(2000).unwrap();
    store.save(&note(&auto, NoteStatus::Processing)).unwrap();
    write_wav(&store.audio_path(&auto, SourceKind::Microphone), 5.0, 0.1); // Russian to Parakeet
    let engines = FakeEngines::new(); // Parakeet installed
    engines.gigaam_downloading.store(true, Ordering::Relaxed);

    let (notes, needs) = open_hearing_needs(store, engines);
    assert!(notes.wait_idle(IDLE));
    assert_eq!(notes.waiting(&russian), Some(EngineKind::GigaAm));
    assert_eq!(notes.waiting(&auto), Some(EngineKind::GigaAm));
    assert_eq!(
        *needs.lock().unwrap(),
        [EngineKind::GigaAm, EngineKind::GigaAm],
        "each waiting note asks for GigaAM"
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
    assert_waits(&notes, &root, &older, EngineKind::Parakeet);
    assert_waits(&notes, &root, &newer, EngineKind::Parakeet);

    engines.installed.store(true, Ordering::Relaxed);
    notes.engines_changed();
    assert!(notes.wait_idle(IDLE));
    for id in [&older, &newer] {
        assert_eq!(notes.get(id).unwrap().status, NoteStatus::Ready);
        assert_eq!(notes.waiting(id), None);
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
        let chunks = delia_speech::plan_chunks_from(total, EngineKind::Parakeet, |offset, len| {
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

// spec: recording R29 R30
#[test]
fn a_russian_note_without_gigaam_waits_for_gigaam() {
    let (root, store) = temp_store("no-gigaam");
    let id = store.create(1000).unwrap();
    let mut note = note(&id, NoteStatus::Processing);
    note.language = Language::Russian;
    store.save(&note).unwrap();
    write_wav(&store.audio_path(&id, SourceKind::Microphone), 1.0, 0.1);
    let engines = FakeEngines::new(); // installed() says true only for Parakeet
    let notes = open(store, engines.clone());
    assert!(notes.wait_idle(IDLE));
    assert_waits(&notes, &root, &id, EngineKind::GigaAm);

    engines.gigaam_installed.store(true, Ordering::Relaxed);
    notes.engines_changed();
    assert!(notes.wait_idle(IDLE));
    let done = notes.get(&id).unwrap();
    assert_eq!(done.status, NoteStatus::Ready);
    assert_eq!(*engines.seen.lock().unwrap(), ["gigaam"]);
    let _ = std::fs::remove_dir_all(root);
}

// spec: recording R29
#[test]
fn language_can_change_only_while_recording_or_failed() {
    let (root, store) = temp_store("set-language");
    let ready_id = store.create(1000).unwrap();
    let mut ready = note(&ready_id, NoteStatus::Ready);
    ready.end_ms = Some(2000);
    ready.speakers = vec![me_speaker()];
    store.save(&ready).unwrap();
    let failed_id = store.create(2000).unwrap();
    let mut failed = note(&failed_id, NoteStatus::Failed);
    failed.error = Some(delia_core::note::NoteError {
        code: ErrorCode::DecodeFailed,
        detail: String::new(),
    });
    store.save(&failed).unwrap();
    write_wav(
        &store.audio_path(&failed_id, SourceKind::Microphone),
        1.0,
        0.1,
    );
    let rec_id = store.create(3000).unwrap();
    store.save(&note(&rec_id, NoteStatus::Recording)).unwrap();
    drop(store);

    let engines = FakeEngines::new();
    engines.gigaam_installed.store(true, Ordering::Relaxed); // R30: Russian needs GigaAM
    let notes = open(NoteStore::at(root.clone()).unwrap(), engines);
    assert!(notes.wait_idle(IDLE));
    assert_eq!(
        notes.set_language(&ready_id, Language::Russian),
        Err(ActionError::Changed),
        "ready refuses"
    );
    notes.set_language(&failed_id, Language::Russian).unwrap();
    assert_eq!(notes.get(&failed_id).unwrap().language, Language::Russian);
    notes.set_language(&rec_id, Language::Russian).unwrap();
    assert_eq!(notes.get(&rec_id).unwrap().language, Language::Russian);
    let _ = std::fs::remove_dir_all(root);
}

// spec: recording R29
#[test]
fn a_language_change_that_cannot_be_saved_is_refused_and_changes_nothing() {
    let (root, store) = temp_store("set-language-save-failed");
    let id = store.create(1000).unwrap();
    let mut failed = note(&id, NoteStatus::Failed);
    failed.error = Some(delia_core::note::NoteError {
        code: ErrorCode::DecodeFailed,
        detail: String::new(),
    });
    store.save(&failed).unwrap();
    let engines = FakeEngines::new();
    engines.gigaam_installed.store(true, Ordering::Relaxed);
    let notes = open(store, engines);
    assert!(notes.wait_idle(IDLE));

    // The note file is read-only: the save cannot replace it.
    let file = root.join(&id).join("note.json");
    let writable = std::fs::metadata(&file).unwrap().permissions();
    let mut read_only = writable.clone();
    read_only.set_readonly(true);
    std::fs::set_permissions(&file, read_only).unwrap();
    assert!(matches!(
        notes.set_language(&id, Language::Russian),
        Err(ActionError::SaveFailed(_))
    ));
    assert_eq!(notes.get(&id).unwrap().language, Language::Auto);
    std::fs::set_permissions(&file, writable).unwrap();
    assert_eq!(on_disk(&root, &id).language, Language::Auto);

    notes.set_language(&id, Language::Russian).unwrap();
    assert_eq!(on_disk(&root, &id).language, Language::Russian);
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
    let most = EngineKind::Parakeet.max_chunk_seconds();
    let flat = vec![0.2; (2.0 * most * rate) as usize];
    let first = delia_speech::plan_chunks(&flat, EngineKind::Parakeet)[0].len as f64 / rate;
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

// spec: recording R11 R22
#[test]
fn a_call_cut_off_while_recording_says_processing_while_it_waits_at_launch() {
    let (root, store) = temp_store("resume-waits-processing");
    let older = store.create(1000).unwrap();
    store.save(&note(&older, NoteStatus::Recording)).unwrap();
    write_wav(&store.audio_path(&older, SourceKind::Microphone), 1.0, 0.1);
    let newer = store.create(2000).unwrap();
    store.save(&note(&newer, NoteStatus::Processing)).unwrap();
    write_wav(&store.audio_path(&newer, SourceKind::Microphone), 1.0, 0.1);
    let engines = FakeEngines::new();
    // The newer note runs first and holds the runner until released.
    let (release, held) = std::sync::mpsc::channel::<()>();
    let held = Mutex::new(held);
    *engines.before.lock().unwrap() = Some(Box::new(move || {
        let _ = held.lock().unwrap().recv();
    }));
    let notes = open(NoteStore::at(root.clone()).unwrap(), engines);

    assert_eq!(notes.get(&older).unwrap().status, NoteStatus::Processing);
    let saved = std::fs::read_to_string(root.join(&older).join("note.json")).unwrap();
    assert!(saved.contains("\"status\": \"processing\""), "{saved}");
    release.send(()).unwrap();
    assert!(notes.wait_idle(IDLE));
    assert_eq!(notes.get(&older).unwrap().status, NoteStatus::Ready);
    let _ = std::fs::remove_dir_all(root);
}

// spec: recording R35
#[test]
fn final_transcript_replaces_live_lines() {
    let (root, store) = temp_store("live-replaced");
    let id = store.create(1000).unwrap();
    let mut recording = note(&id, NoteStatus::Recording);
    let others = Speaker {
        id: "others".into(),
        name: "Others".into(),
        color: 1,
        is_me: false,
        voice_print: None,
    };
    recording.speakers = vec![me_speaker(), others];
    recording.lines = vec![
        Line {
            id: "live-1".into(),
            speaker: "me".into(),
            start_ms: 0,
            end_ms: 900,
            text: "a live guess".into(),
        },
        Line {
            id: "live-2".into(),
            speaker: "others".into(),
            start_ms: 1000,
            end_ms: 1900,
            text: "another live guess".into(),
        },
    ];
    store.save(&recording).unwrap();
    write_wav(&store.audio_path(&id, SourceKind::Microphone), 2.0, 0.2);
    let notes = open(store, FakeEngines::new());
    assert!(notes.wait_idle(IDLE));

    let done = notes.get(&id).unwrap();
    assert_eq!(done.status, NoteStatus::Ready, "{:?}", done.error);
    assert!(
        done.lines.iter().all(|l| !l.id.starts_with("live-")),
        "{:?}",
        done.lines
    );
    assert_eq!(done.lines.len(), 1);
    assert_eq!(done.lines[0].text, "hello");
    let ids: Vec<&str> = done.speakers.iter().map(|s| s.id.as_str()).collect();
    assert_eq!(ids, ["me"], "the final speakers, without Others");
    let _ = std::fs::remove_dir_all(root);
}

// spec: recording R29 R30
#[test]
fn a_note_language_whose_engine_is_not_installed_is_refused() {
    let (root, store) = temp_store("set-language-no-engine");
    let id = store.create(1000).unwrap();
    let mut failed = note(&id, NoteStatus::Failed);
    failed.error = Some(delia_core::note::NoteError {
        code: ErrorCode::DecodeFailed,
        detail: String::new(),
    });
    store.save(&failed).unwrap();
    let notes = open(store, FakeEngines::new()); // Parakeet installed, GigaAM not
    assert!(notes.wait_idle(IDLE));

    assert_eq!(
        notes.set_language(&id, Language::Russian),
        Err(ActionError::ModelMissing(EngineKind::GigaAm))
    );
    assert_eq!(
        notes.get(&id).unwrap().language,
        Language::Auto,
        "the note keeps its language"
    );
    let _ = std::fs::remove_dir_all(root);
}

// spec: recording R29
#[test]
fn auto_routes_russian_speech_to_gigaam() {
    let (root, store) = temp_store("auto-route");
    let id = store.create(1000).unwrap();
    store.save(&note(&id, NoteStatus::Processing)).unwrap();
    write_wav(&store.audio_path(&id, SourceKind::Microphone), 5.0, 0.1);
    let engines = FakeEngines::new();
    engines.gigaam_installed.store(true, Ordering::Relaxed);
    let notes = open(store, engines.clone());
    assert!(notes.wait_idle(IDLE));
    let done = notes.get(&id).unwrap();
    assert_eq!(done.status, NoteStatus::Ready);
    assert_eq!(
        *engines.seen.lock().unwrap(),
        ["parakeet", "gigaam"],
        "detection, then the run"
    );
    assert!(
        done.lines.iter().all(|l| l.text.contains("privet")),
        "{:?}",
        done.lines
    );

    // GigaAM missing: the run stays on Parakeet.
    let store2 = NoteStore::at(root.clone()).unwrap();
    let id2 = store2.create(60000).unwrap();
    store2.save(&note(&id2, NoteStatus::Processing)).unwrap();
    write_wav(&store2.audio_path(&id2, SourceKind::Microphone), 5.0, 0.1);
    drop(store2);
    let plain = FakeEngines::new();
    let notes2 = open(NoteStore::at(root.clone()).unwrap(), plain.clone());
    assert!(notes2.wait_idle(IDLE));
    // GigaAM missing: no detection pass either, only the run on Parakeet.
    assert_eq!(*plain.seen.lock().unwrap(), ["parakeet"]);
    assert!(
        notes2
            .get(&id2)
            .unwrap()
            .lines
            .iter()
            .all(|l| l.text.contains("привет"))
    );
    let _ = std::fs::remove_dir_all(root);
}

// spec: recording R29
#[test]
fn auto_waits_for_gigaam_while_it_downloads_then_runs_on_it() {
    let (root, store) = temp_store("auto-waits-gigaam");
    let id = store.create(1000).unwrap();
    store.save(&note(&id, NoteStatus::Processing)).unwrap();
    write_wav(&store.audio_path(&id, SourceKind::Microphone), 5.0, 0.1); // Russian to Parakeet
    let engines = FakeEngines::new();
    engines.gigaam_downloading.store(true, Ordering::Relaxed);
    let notes = open(store, engines.clone());
    assert!(notes.wait_idle(IDLE));
    assert_waits(&notes, &root, &id, EngineKind::GigaAm);
    assert!(notes.get(&id).unwrap().lines.is_empty());

    engines.gigaam_downloading.store(false, Ordering::Relaxed);
    engines.gigaam_installed.store(true, Ordering::Relaxed);
    notes.engines_changed();
    assert!(notes.wait_idle(IDLE));
    let done = notes.get(&id).unwrap();
    assert_eq!(done.status, NoteStatus::Ready, "{done:?}");
    assert_eq!(engines.seen.lock().unwrap().last(), Some(&"gigaam"));
    assert!(
        !done.lines.is_empty() && done.lines.iter().all(|l| l.text.contains("privet")),
        "{:?}",
        done.lines
    );
    let _ = std::fs::remove_dir_all(root);
}

// spec: recording R29
#[test]
fn auto_stays_on_parakeet_once_the_gigaam_download_fails() {
    let (root, store) = temp_store("auto-gigaam-failed");
    let id = store.create(1000).unwrap();
    store.save(&note(&id, NoteStatus::Processing)).unwrap();
    write_wav(&store.audio_path(&id, SourceKind::Microphone), 5.0, 0.1);
    let engines = FakeEngines::new();
    engines.gigaam_downloading.store(true, Ordering::Relaxed);
    let notes = open(store, engines.clone());
    assert!(notes.wait_idle(IDLE));
    assert_waits(&notes, &root, &id, EngineKind::GigaAm);

    // GigaAM's download fails: Auto does not wait for it any longer.
    engines.gigaam_downloading.store(false, Ordering::Relaxed);
    notes.engines_changed();
    assert!(notes.wait_idle(IDLE));
    let done = notes.get(&id).unwrap();
    assert_eq!(done.status, NoteStatus::Ready, "{done:?}");
    assert_eq!(notes.waiting(&id), None);
    assert!(
        !done.lines.is_empty() && done.lines.iter().all(|l| l.text.contains("привет")),
        "{:?}",
        done.lines
    );
    let _ = std::fs::remove_dir_all(root);
}

// spec: recording R6 R29
#[test]
fn a_decode_failure_in_auto_detection_fails_the_run_and_chooses_no_engine() {
    let (root, store) = temp_store("auto-decode-fails");
    let id = store.create(1000).unwrap();
    store.save(&note(&id, NoteStatus::Processing)).unwrap();
    write_wav(&store.audio_path(&id, SourceKind::Microphone), 5.0, 0.1);
    let engines = FakeEngines::new();
    engines.gigaam_installed.store(true, Ordering::Relaxed);
    // The detection's first decode fails: no word decides the engine.
    *engines.fail_next.lock().unwrap() = Some(1);
    let notes = open(store, engines.clone());
    assert!(notes.wait_idle(IDLE));
    let failed = notes.get(&id).unwrap();
    assert_eq!(failed.status, NoteStatus::Failed, "{failed:?}");
    assert_eq!(
        failed.error.as_ref().map(|e| e.code),
        Some(ErrorCode::DecodeFailed)
    );
    assert!(failed.lines.is_empty());
    assert_eq!(
        *engines.seen.lock().unwrap(),
        ["parakeet"],
        "GigaAM never ran"
    );
    assert!(root.join(&id).join("mic.wav").exists(), "kept for Retry");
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
        |_| (),
    )
    .unwrap();
    assert!(
        root.join(&old_id).join("mic.wav").exists(),
        "a large budget keeps everything"
    );
    let _ = std::fs::remove_dir_all(root);
}

// spec: recording R32
#[test]
fn retranscribe_replaces_the_lines_with_the_other_engine() {
    let (root, store) = temp_store("retranscribe");
    let id = store.create(1000).unwrap();
    store.save(&note(&id, NoteStatus::Processing)).unwrap();
    write_wav(&store.audio_path(&id, SourceKind::Microphone), 2.0, 0.1);
    let engines = FakeEngines::new();
    let notes = open(store, engines.clone());
    assert!(notes.wait_idle(IDLE));
    assert!(notes.audio_kept(&id));
    assert!(
        notes
            .get(&id)
            .unwrap()
            .lines
            .iter()
            .all(|l| l.text.contains("привет")),
        "Auto without GigaAM stays on Parakeet"
    );

    engines.gigaam_installed.store(true, Ordering::Relaxed);
    notes.retranscribe(&id, Language::Russian).unwrap();
    assert!(notes.wait_idle(IDLE));
    let done = notes.get(&id).unwrap();
    assert_eq!(done.status, NoteStatus::Ready);
    assert!(
        done.lines.iter().all(|l| l.text.contains("privet")),
        "{:?}",
        done.lines
    );
    assert_eq!(*engines.seen.lock().unwrap().last().unwrap(), "gigaam");
    assert!(
        notes.retranscribe(&id, Language::Auto).is_ok(),
        "the audio is still there"
    );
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
        notes.retranscribe(&id, Language::Auto),
        Err(ActionError::Changed),
        "one surviving WAV never replaces a transcript made from two"
    );
    assert!(notes.wait_idle(IDLE));
    assert_eq!(notes.get(&id).unwrap().lines, ready.lines);
    let _ = std::fs::remove_dir_all(root);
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
    notes.retranscribe(&a, Language::Auto).unwrap();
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
    notes.retranscribe(&a, Language::Auto).unwrap();
    assert_eq!(
        notes.retranscribe(&a, Language::Auto),
        Err(ActionError::Changed),
        "a double click runs one transcription"
    );
    clicked.send(()).unwrap();
    assert!(notes.wait_idle(IDLE));
    assert_eq!(notes.get(&a).unwrap().status, NoteStatus::Ready);
    assert!(
        notes.retranscribe(&a, Language::Auto).is_ok(),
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
    let notes = open(store, FakeEngines::new()); // Parakeet installed, GigaAM not

    assert_eq!(
        notes.retranscribe(&id, Language::Russian),
        Err(ActionError::ModelMissing(EngineKind::GigaAm))
    );
    assert!(notes.wait_idle(IDLE));
    let kept = notes.get(&id).unwrap();
    assert_eq!(kept.status, NoteStatus::Ready, "{kept:?}");
    assert_eq!(kept.error, None);
    let _ = std::fs::remove_dir_all(root);
}

// spec: recording R29 R32
#[test]
fn retranscribe_routes_by_the_chosen_language_and_the_note_takes_it() {
    let (root, store) = temp_store("retranscribe-language");
    let id = store.create(1000).unwrap();
    let mut ready = note(&id, NoteStatus::Ready);
    ready.end_ms = Some(6000);
    ready.speakers = vec![me_speaker()];
    store.save(&ready).unwrap(); // saved as Auto
    write_wav(&store.audio_path(&id, SourceKind::Microphone), 5.0, 0.1);
    let engines = FakeEngines::new();
    engines.gigaam_installed.store(true, Ordering::Relaxed);
    let notes = open(store, engines.clone());
    assert!(notes.wait_idle(IDLE));

    // Russian: straight to GigaAM, no Auto detection pass.
    notes.retranscribe(&id, Language::Russian).unwrap();
    assert!(notes.wait_idle(IDLE));
    assert_eq!(*engines.seen.lock().unwrap(), ["gigaam"]);
    let russian = notes.get(&id).unwrap();
    assert_eq!(russian.status, NoteStatus::Ready);
    assert_eq!(
        russian.language,
        Language::Russian,
        "the note takes the chosen language"
    );

    // Auto on a Russian note: the detection runs (Parakeet hears Cyrillic), then GigaAM.
    engines.seen.lock().unwrap().clear();
    notes.retranscribe(&id, Language::Auto).unwrap();
    assert!(notes.wait_idle(IDLE));
    assert_eq!(*engines.seen.lock().unwrap(), ["parakeet", "gigaam"]);
    assert_eq!(notes.get(&id).unwrap().language, Language::Auto);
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
    delia_notes::sweep_audio(&store, &listing.notes, budget, |_| ()).unwrap();
    assert!(
        ready_mic.exists(),
        "the ready note's audio fits the budget; the failed note's is not counted"
    );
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

// spec: recording R8 R31
#[test]
fn a_sweep_goes_on_past_a_file_it_cannot_delete() {
    let (root, store) = temp_store("sweep-past-error");
    let old = store.create(1000).unwrap();
    let mut first = note(&old, NoteStatus::Ready);
    first.end_ms = Some(2000);
    store.save(&first).unwrap();
    // The oldest note's WAV can't be deleted: it is a folder.
    std::fs::create_dir_all(store.audio_path(&old, SourceKind::Microphone)).unwrap();
    write_wav(&store.audio_path(&old, SourceKind::System), 1.0, 0.1);
    let new = store.create(5000).unwrap();
    let mut second = note(&new, NoteStatus::Ready);
    second.end_ms = Some(6000);
    store.save(&second).unwrap();
    write_wav(&store.audio_path(&new, SourceKind::Microphone), 1.0, 0.1);

    let listing = store.list();
    let error = delia_notes::sweep_audio(&store, &listing.notes, 1, |_| ()).unwrap_err();
    assert!(
        error.to_string().contains(&old),
        "the error names the note: {error}"
    );
    assert!(
        !root.join(&old).join("system.wav").exists(),
        "the note's other file is still deleted"
    );
    assert!(
        !root.join(&new).join("mic.wav").exists(),
        "the next note is still swept"
    );
    let _ = std::fs::remove_dir_all(root);
}

// spec: recording R29
#[test]
fn auto_detection_reads_speech_not_the_quiet_start_of_the_call() {
    let (root, store) = temp_store("auto-quiet-start");
    let id = store.create(1000).unwrap();
    store.save(&note(&id, NoteStatus::Processing)).unwrap();
    // The user listens for 25 s (room noise, no words), then speaks Russian.
    write_wav_parts(
        &store.audio_path(&id, SourceKind::Microphone),
        &[(25.0, 0.01), (10.0, 0.1)],
    );
    let engines = FakeEngines::new();
    engines.gigaam_installed.store(true, Ordering::Relaxed);
    let notes = open(store, engines.clone());
    assert!(notes.wait_idle(IDLE));
    assert_eq!(*engines.seen.lock().unwrap(), ["parakeet", "gigaam"]);
    let done = notes.get(&id).unwrap();
    assert_eq!(done.status, NoteStatus::Ready);
    assert!(
        !done.lines.is_empty() && done.lines.iter().all(|l| l.text.contains("privet")),
        "{:?}",
        done.lines
    );
    let _ = std::fs::remove_dir_all(root);
}

// spec: recording R29
#[test]
fn auto_staying_on_parakeet_decodes_each_microphone_chunk_once() {
    let (root, store) = temp_store("auto-decodes-once");
    let id = store.create(1000).unwrap();
    store.save(&note(&id, NoteStatus::Processing)).unwrap();
    // A minute of room noise and no words: the detection reads the whole microphone and stays on Parakeet.
    write_wav(&store.audio_path(&id, SourceKind::Microphone), 60.0, 0.01);
    let engines = FakeEngines::new();
    engines.gigaam_installed.store(true, Ordering::Relaxed);
    let notes = open(store, engines.clone());
    assert!(notes.wait_idle(IDLE));
    let chunks =
        delia_speech::plan_chunks(&vec![0.01; 60 * SAMPLE_RATE as usize], EngineKind::Parakeet);
    assert!(chunks.len() > 1);
    assert_eq!(engines.decodes.load(Ordering::Relaxed), chunks.len());
    assert_eq!(notes.get(&id).unwrap().status, NoteStatus::Ready);
    let _ = std::fs::remove_dir_all(root);
}

// spec: recording R29
#[test]
fn auto_staying_on_parakeet_loads_it_once() {
    let (root, store) = temp_store("auto-stays");
    let id = store.create(1000).unwrap();
    store.save(&note(&id, NoteStatus::Processing)).unwrap();
    write_wav(&store.audio_path(&id, SourceKind::Microphone), 5.0, 0.2); // English
    let engines = FakeEngines::new();
    engines.gigaam_installed.store(true, Ordering::Relaxed);
    let notes = open(store, engines.clone());
    assert!(notes.wait_idle(IDLE));
    assert_eq!(
        *engines.seen.lock().unwrap(),
        ["parakeet"],
        "the detection's decoder runs the transcription too"
    );
    let done = notes.get(&id).unwrap();
    assert!(
        done.lines.iter().all(|l| l.text.contains("hello")),
        "{:?}",
        done.lines
    );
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

    // The note file is read-only: the save cannot replace it.
    let file = root.join(&id).join("note.json");
    let writable = std::fs::metadata(&file).unwrap().permissions();
    let mut read_only = writable.clone();
    read_only.set_readonly(true);
    std::fs::set_permissions(&file, read_only).unwrap();
    assert!(matches!(
        notes.set_my_notes(&id, "lost?".into()),
        Err(ActionError::SaveFailed(_))
    ));
    assert_eq!(
        notes.get(&id).unwrap().my_notes,
        "saved",
        "the note keeps the saved text"
    );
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
        .draft(
            "Call · 11-06 09:00".into(),
            "2026-11-06 09:00".into(),
            Language::Auto,
        )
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
