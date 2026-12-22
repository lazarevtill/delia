// Spec: docs/specs/note.md
//! The list holds note headers, never transcripts (note R15): what memory keeps after the launch, what a list copies
//! and, opt-in, the scale case of 1,000 one-hour notes and its time bounds. Its own test binary, so the counting
//! allocator below counts only these two tests, which take turns.

use delia_core::note::{
    Language, Line, Note, NoteStatus, SourceInfo, SourceKind, Speaker, VoicePrint,
};
use delia_notes::{Labels, Notes, NotesEvent, SpeechEngines, SystemRequired};
use delia_store::note_file::write_note;
use delia_store::notes::NoteStore;
use std::alloc::{GlobalAlloc, Layout, System};
use std::path::PathBuf;
use std::sync::atomic::{AtomicUsize, Ordering};
use std::sync::{Arc, Mutex};
use std::time::Instant;

/// Counts the bytes the process holds and the bytes it ever asked for.
struct Counting;

static HELD: AtomicUsize = AtomicUsize::new(0);
static ASKED: AtomicUsize = AtomicUsize::new(0);

// SAFETY: every call goes to the system allocator unchanged; only the counters are added.
unsafe impl GlobalAlloc for Counting {
    unsafe fn alloc(&self, layout: Layout) -> *mut u8 {
        let block = unsafe { System.alloc(layout) };
        if !block.is_null() {
            HELD.fetch_add(layout.size(), Ordering::Relaxed);
            ASKED.fetch_add(layout.size(), Ordering::Relaxed);
        }
        block
    }

    unsafe fn dealloc(&self, block: *mut u8, layout: Layout) {
        unsafe { System.dealloc(block, layout) };
        HELD.fetch_sub(layout.size(), Ordering::Relaxed);
    }

    unsafe fn realloc(&self, block: *mut u8, layout: Layout, size: usize) -> *mut u8 {
        let moved = unsafe { System.realloc(block, layout, size) };
        if !moved.is_null() {
            HELD.fetch_add(size, Ordering::Relaxed);
            HELD.fetch_sub(layout.size(), Ordering::Relaxed);
            ASKED.fetch_add(size, Ordering::Relaxed);
        }
        moved
    }
}

#[global_allocator]
static ALLOCATOR: Counting = Counting;

/// The two tests take turns, so neither counts the other's bytes.
static ALONE: Mutex<()> = Mutex::new(());

/// A one-hour call: about one line every six seconds.
const LINES: usize = 600;

const ENGLISH: [&str; 4] = [
    "So the plan for this week is to finish the migration and then look at the reports together",
    "I think we should move the review to Thursday, because half of the team is out on Wednesday",
    "Can you share your screen for a second, I want to see the numbers from the last quarter",
    "That makes sense to me, let's write it down and come back to it at the end of the call",
];
const RUSSIAN: [&str; 4] = [
    "Давайте сначала пройдёмся по задачам на неделю, а потом обсудим отчёт по продажам",
    "Мне кажется, перенос релиза на пятницу ничего не сломает, но надо предупредить поддержку",
    "Я пришлю ссылку на документ после звонка, там всё расписано по шагам и по срокам",
    "Хорошо, тогда договорились: я беру интеграцию, а ты смотришь на тесты и на сборку",
];

/// A ready note of a one-hour call: two sources, Me and two persons with 192-value voice prints (the embedding
/// model's size), 600 lines, every other one Russian, and a few lines of My notes.
fn hour_call(id: &str, start_ms: i64, day: usize) -> Note {
    let print = |seed: i32| VoicePrint {
        model: "0".repeat(64),
        q15: (0..192).map(|i| ((i * 97 + seed) % 32767) as i16).collect(),
    };
    let source = |kind| SourceInfo {
        kind,
        devices: vec!["Headset Microphone (Jabra Evolve2 65)".into()],
        received: true,
        peak_permille: 640,
        warnings: Vec::new(),
    };
    let person = |n: u32| Speaker {
        id: format!("p{n}"),
        name: format!("Person {n}"),
        color: n - 1,
        is_me: false,
        voice_print: Some(print(n as i32)),
    };
    let me = Speaker {
        id: "me".into(),
        name: "Me".into(),
        color: 0,
        is_me: true,
        voice_print: None,
    };
    let speakers = vec![me, person(2), person(3)];
    let lines = (0..LINES)
        .map(|n| {
            let texts = if n % 2 == 0 { &ENGLISH } else { &RUSSIAN };
            Line {
                id: format!("l{}", n + 1),
                speaker: speakers[n % 3].id.clone(),
                start_ms: n as u64 * 6_000,
                end_ms: n as u64 * 6_000 + 5_400,
                text: format!("{} ({n})", texts[n % 4]),
            }
        })
        .collect();
    let date = format!("2026-{:02}-{:02}", 1 + day / 28 % 12, 1 + day % 28);
    Note {
        id: id.into(),
        title: format!("Call · {} 10:00", &date[5..]),
        start_ms,
        end_ms: Some(start_ms + 3_600_000),
        start_local: format!("{date} 10:00"),
        status: NoteStatus::Ready,
        language: Language::Auto,
        error: None,
        my_notes: "Agenda\n- migration\n- reports\nFollow up on Friday".into(),
        edited: false,
        sources: vec![source(SourceKind::Microphone), source(SourceKind::System)],
        speakers,
        lines,
    }
}

/// `count` one-hour notes, a day apart, written as Delia writes them into a fresh temp folder, and the size of the
/// largest note file.
fn hour_calls(name: &str, count: usize) -> (PathBuf, NoteStore, usize) {
    let root = std::env::temp_dir().join(format!("delia-notes-{name}-{}", std::process::id()));
    let _ = std::fs::remove_dir_all(&root);
    let store = NoteStore::at(root.clone()).unwrap();
    let mut largest = 0;
    for day in 0..count {
        let start_ms = 1_762_070_400_000 + day as i64 * 86_400_000;
        let id = store.create(start_ms).unwrap();
        let file = write_note(&hour_call(&id, start_ms, day));
        largest = largest.max(file.len());
        std::fs::write(root.join(&id).join("note.json"), file).unwrap();
    }
    (root, store, largest)
}

/// The notes of the app over `store`, with no engine installed, telling `emit` each event.
fn open(
    store: NoteStore,
    root: &std::path::Path,
    emit: Arc<dyn Fn(NotesEvent) + Send + Sync>,
) -> Notes {
    Notes::open(
        store,
        Arc::new(SpeechEngines {
            models_dir: root.join("no-models"),
        }),
        Arc::new(SystemRequired::new("Delia scale test")),
        Labels {
            me: "Me".into(),
            person: "Person {0}".into(),
            others: "Others".into(),
            call: vec!["Call · {0}".into()],
            names: vec![],
        },
        u64::MAX,
        emit,
    )
}

/// Bytes held after `run`, more than before.
fn held_by<T>(run: impl FnOnce() -> T) -> (T, usize) {
    let before = HELD.load(Ordering::Relaxed);
    let out = run();
    (out, HELD.load(Ordering::Relaxed).saturating_sub(before))
}

/// Bytes asked for while `run` ran, whether or not they were given back.
fn asked_by<T>(run: impl FnOnce() -> T) -> (T, usize) {
    let before = ASKED.load(Ordering::Relaxed);
    let out = run();
    (out, ASKED.load(Ordering::Relaxed) - before)
}

// spec: note R15. The payload of notes-changed, `{"id"}`, is pinned by the shell's
// events_keep_the_shapes_the_window_reads.
#[test]
fn the_list_holds_and_copies_no_transcript() {
    let _alone = ALONE.lock().unwrap_or_else(|e| e.into_inner());
    let (root, store, transcript) = hour_calls("headers", 10);
    let changed = Arc::new(Mutex::new(Vec::new()));
    let heard = Arc::clone(&changed);
    let (notes, held) = held_by(|| {
        open(
            store,
            &root,
            Arc::new(move |event| {
                if let NotesEvent::Changed(id) = event {
                    heard.lock().unwrap().push(id);
                }
            }),
        )
    });
    assert!(
        held < transcript,
        "10 notes keep {held} bytes after the launch, more than one {transcript}-byte note file"
    );

    // My notes change on a ready note: the app hears its id, and the list it reloads copies no transcript.
    let id = notes.list().0[3].id.clone();
    let ((), held) = held_by(|| {
        notes
            .set_my_notes(&id, "Follow up on Monday".into())
            .unwrap()
    });
    assert!(
        held < transcript / 10,
        "a saved change keeps {held} bytes: the note is read from its file again"
    );
    assert_eq!(*changed.lock().unwrap(), std::slice::from_ref(&id));
    let ((list, unreadable), asked) = asked_by(|| notes.list());
    assert_eq!((list.len(), unreadable), (10, 0));
    assert!(
        asked < transcript / 10,
        "listing 10 notes asked for {asked} bytes"
    );

    // A selected note is read whole from its file.
    let note = notes.get(&id).unwrap();
    assert_eq!(note.lines.len(), LINES);
    assert_eq!(note.my_notes, "Follow up on Monday");
    drop(notes);
    let _ = std::fs::remove_dir_all(root);
}

// spec: note R15
#[test]
#[ignore = "scale: writes 1,000 one-hour notes, about 160 MB, to a temp folder and times their launch and list; DELIA_SCALE_TESTS=1"]
fn a_thousand_hour_long_notes_load_and_list_within_their_bounds() {
    assert!(
        std::env::var("DELIA_SCALE_TESTS").as_deref() == Ok("1"),
        "a_thousand_hour_long_notes_load_and_list_within_their_bounds writes about 160 MB: set DELIA_SCALE_TESTS=1 to run it"
    );
    let _alone = ALONE.lock().unwrap_or_else(|e| e.into_inner());
    // Measured in the unoptimized test build on the owner's PC (Intel Core Ultra 7 255H, 32 GB, NVMe SSD) on
    // 2026-11-07, slowest of three runs. The launch load parses 157 MB on one thread: 3.4 s, bound three times that,
    // rounded up, for a CPU a third as fast. The list is mostly two file checks a note, which a disk filter such as an
    // antivirus slows most: 18 ms, bound about five times that.
    const LAUNCH_MS: u128 = 11_000;
    const LIST_MS: u128 = 100;
    // Counted, so the same on every PC: 394 KB held after the launch and 152 KB asked for by a list. One transcript is
    // 157 KB, so a few of them held or copied fail.
    const HELD_BYTES: usize = 1_000_000;
    const ASKED_BYTES: usize = 500_000;
    const NOTES: usize = 1_000;

    let (root, store, transcript) = hour_calls("scale", NOTES);
    let files: u64 = std::fs::read_dir(&root)
        .unwrap()
        .map(|entry| {
            std::fs::metadata(entry.unwrap().path().join("note.json"))
                .unwrap()
                .len()
        })
        .sum();
    eprintln!("{NOTES} note files, {files} bytes, the largest {transcript} bytes");

    let watch = Instant::now();
    let (notes, held) = held_by(|| open(store, &root, Arc::new(|_| ())));
    let launch_ms = watch.elapsed().as_millis();
    eprintln!("launch load: {launch_ms} ms, {held} bytes held");

    // What the list command does: the headers, then each note's audio and the engine it waits for.
    let watch = Instant::now();
    let ((list, unreadable), asked) = asked_by(|| notes.list());
    let kept = list.iter().filter(|n| notes.audio_kept(&n.id)).count();
    let waiting = list.iter().filter(|n| notes.waiting(&n.id)).count();
    let list_ms = watch.elapsed().as_millis();
    eprintln!("list: {list_ms} ms, {asked} bytes asked for by the headers");

    assert_eq!((list.len(), unreadable, kept, waiting), (NOTES, 0, 0, 0));
    assert!(
        launch_ms <= LAUNCH_MS,
        "the launch load took {launch_ms} ms"
    );
    assert!(list_ms <= LIST_MS, "the list took {list_ms} ms");
    assert!(held <= HELD_BYTES, "{held} bytes held after the launch");
    assert!(asked <= ASKED_BYTES, "the list asked for {asked} bytes");
    drop(list);
    drop(notes);
    let _ = std::fs::remove_dir_all(root);
}
