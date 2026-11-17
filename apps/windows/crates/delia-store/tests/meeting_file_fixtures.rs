// Spec: docs/specs/people.md
// Replays shared/fixtures/people/file/ through a note's meeting file.

use delia_store::meeting_file::{EventRef, MeetingFile};
use delia_store::notes::NoteStore;
use delia_store::summary_file::Loaded;
use std::fs;
use std::path::{Path, PathBuf};

fn fixtures() -> PathBuf {
    Path::new(env!("CARGO_MANIFEST_DIR")).join("../../../../shared/fixtures/people/file")
}

/// A note store in a fresh folder, with one note's folder, removed on drop.
struct Store {
    root: PathBuf,
    store: NoteStore,
    id: String,
}

impl Store {
    fn new(name: &str) -> Store {
        let root =
            std::env::temp_dir().join(format!("delia-meeting-{}-{name}", std::process::id()));
        let _ = fs::remove_dir_all(&root);
        let store = NoteStore::at(root.clone()).unwrap();
        let id = store.create(1_763_380_000_000).unwrap();
        Store { root, store, id }
    }

    fn file(&self) -> PathBuf {
        self.root.join(&self.id).join("meeting.json")
    }
}

impl Drop for Store {
    fn drop(&mut self) {
        let _ = fs::remove_dir_all(&self.root);
    }
}

fn each(folder: &str) -> Vec<(String, Vec<u8>)> {
    let mut found: Vec<(String, Vec<u8>)> = fs::read_dir(fixtures().join(folder))
        .unwrap()
        .map(|e| {
            let path = e.unwrap().path();
            (
                path.file_name().unwrap().to_string_lossy().into_owned(),
                fs::read(&path).unwrap(),
            )
        })
        .collect();
    found.sort();
    assert!(!found.is_empty(), "no fixture in {folder}");
    found
}

// spec: people R1
#[test]
fn every_valid_file_reads_and_writes_back_byte_for_byte() {
    for (name, bytes) in each("valid") {
        let s = Store::new("valid");
        fs::write(s.file(), &bytes).unwrap();
        let Loaded::File(file) = s.store.load_meeting(&s.id).unwrap() else {
            panic!("{name} did not read");
        };
        assert_eq!(
            s.store.read_meeting(&s.id).unwrap().as_ref(),
            Some(&file),
            "{name}"
        );
        fs::remove_file(s.file()).unwrap();
        s.store.save_meeting(&s.id, &file).unwrap();
        assert_eq!(fs::read(s.file()).unwrap(), bytes, "{name}");
    }
}

// spec: people R2
#[test]
fn every_invalid_file_is_set_aside_and_reads_as_none() {
    for (name, bytes) in each("invalid") {
        let s = Store::new("invalid");
        fs::write(s.file(), &bytes).unwrap();
        assert_eq!(
            s.store.read_meeting(&s.id).unwrap(),
            None,
            "{name}: read only"
        );
        assert!(
            s.file().exists(),
            "{name}: a read-only read sets nothing aside"
        );
        assert_eq!(s.store.load_meeting(&s.id).unwrap(), Loaded::None, "{name}");
        assert!(!s.file().exists(), "{name}: moved away");
        assert_eq!(
            fs::read(s.root.join(&s.id).join("meeting.json.bad")).unwrap(),
            bytes,
            "{name}"
        );
    }
}

// spec: people R2
#[test]
fn a_file_a_newer_version_wrote_is_left_alone_and_never_written_over() {
    let s = Store::new("newer");
    let bytes = fs::read(fixtures().join("newer.json")).unwrap();
    fs::write(s.file(), &bytes).unwrap();
    assert_eq!(s.store.load_meeting(&s.id).unwrap(), Loaded::Newer);
    let refused = s.store.save_meeting(&s.id, &MeetingFile::default());
    assert_eq!(refused.unwrap_err().kind(), std::io::ErrorKind::InvalidData);
    assert_eq!(fs::read(s.file()).unwrap(), bytes, "untouched");
}

// spec: people R1 R2
#[test]
fn a_file_the_reader_would_refuse_is_never_saved() {
    let s = Store::new("refused");
    assert_eq!(s.store.load_meeting(&s.id).unwrap(), Loaded::None);
    let good = MeetingFile {
        attendees: vec!["Ana Ruiz".into()],
        agenda: Some("Release".into()),
        event: Some(EventRef {
            id: "e1".into(),
            start_ms: 1,
            end_ms: 2,
        }),
    };
    s.store.save_meeting(&s.id, &good).unwrap();
    let before = fs::read(s.file()).unwrap();
    let twice = MeetingFile {
        attendees: vec!["Ana Ruiz".into(), "ANA RUIZ".into()],
        ..good.clone()
    };
    let refused = s.store.save_meeting(&s.id, &twice);
    assert_eq!(refused.unwrap_err().kind(), std::io::ErrorKind::InvalidData);
    assert_eq!(
        fs::read(s.file()).unwrap(),
        before,
        "the earlier file stays"
    );
}

// spec: people R4
#[test]
fn a_calendar_event_fills_only_what_the_file_does_not_hold() {
    use delia_store::meeting_file::{FromEvent, Limits, with_event};
    let fixture: serde_json::Value = serde_json::from_str(include_str!(
        "../../../../../shared/fixtures/people/event.json"
    ))
    .unwrap();
    let limits: Limits = serde_json::from_value(fixture["limits"].clone()).unwrap();
    let file = |v: &serde_json::Value| MeetingFile {
        attendees: serde_json::from_value(v["attendees"].clone()).unwrap(),
        agenda: v["agenda"].as_str().map(str::to_string),
        event: serde_json::from_value::<Option<EventRef>>(v["event"].clone()).unwrap(),
    };
    for case in fixture["cases"].as_array().unwrap() {
        let e = &case["event"];
        let attendees: Vec<String> = serde_json::from_value(e["attendees"].clone()).unwrap();
        let event = FromEvent {
            id: e["id"].as_str().unwrap(),
            start_ms: e["startMs"].as_i64().unwrap(),
            end_ms: e["endMs"].as_i64().unwrap(),
            attendees: &attendees,
            agenda: e["agenda"].as_str().unwrap(),
        };
        assert_eq!(
            with_event(&file(&case["file"]), &event, &limits),
            file(&case["expected"]),
            "{}",
            case["name"]
        );
    }
}
