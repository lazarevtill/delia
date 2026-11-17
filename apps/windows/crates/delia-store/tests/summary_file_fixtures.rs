// Spec: docs/specs/summary.md
// Replays shared/fixtures/summary/file/ through a note's summary file, and summary/export/ through the Markdown export.

use delia_core::markdown::{MarkdownLabels, markdown};
use delia_store::note_file::parse_note;
use delia_store::notes::NoteStore;
use delia_store::summary_file::{Answer, Loaded, Summary, SummaryFile};
use std::fs;
use std::path::{Path, PathBuf};

fn fixtures() -> PathBuf {
    Path::new(env!("CARGO_MANIFEST_DIR")).join("../../../../shared/fixtures/summary/file")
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
            std::env::temp_dir().join(format!("delia-summary-{}-{name}", std::process::id()));
        let _ = fs::remove_dir_all(&root);
        let store = NoteStore::at(root.clone()).unwrap();
        let id = store.create(1_763_380_000_000).unwrap();
        Store { root, store, id }
    }

    fn file(&self) -> PathBuf {
        self.root.join(&self.id).join("summary.json")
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

// spec: summary R10
#[test]
fn every_valid_file_reads_and_writes_back_byte_for_byte() {
    for (name, bytes) in each("valid") {
        let s = Store::new("valid");
        fs::write(s.file(), &bytes).unwrap();
        let Loaded::File(file) = s.store.load_summary(&s.id).unwrap() else {
            panic!("{name} did not read");
        };
        fs::remove_file(s.file()).unwrap();
        s.store.save_summary(&s.id, &file).unwrap();
        assert_eq!(fs::read(s.file()).unwrap(), bytes, "{name}");
    }
}

// spec: summary R11
#[test]
fn every_invalid_file_is_set_aside_and_reads_as_none() {
    for (name, bytes) in each("invalid") {
        let s = Store::new("invalid");
        let bad = s.root.join(&s.id).join("summary.json.bad");
        fs::write(&bad, b"an earlier bad file").unwrap();
        fs::write(s.file(), &bytes).unwrap();
        assert_eq!(s.store.load_summary(&s.id).unwrap(), Loaded::None, "{name}");
        assert!(!s.file().exists(), "{name}: moved away");
        assert_eq!(
            fs::read(&bad).unwrap(),
            bytes,
            "{name}: it replaced the earlier .bad"
        );
    }
}

// spec: summary R11
#[test]
fn a_file_a_newer_version_wrote_is_left_alone_and_never_written_over() {
    let s = Store::new("newer");
    let bytes = fs::read(fixtures().join("newer.json")).unwrap();
    fs::write(s.file(), &bytes).unwrap();
    assert_eq!(s.store.load_summary(&s.id).unwrap(), Loaded::Newer);
    let refused = s.store.save_summary(&s.id, &SummaryFile::default());
    assert_eq!(refused.unwrap_err().kind(), std::io::ErrorKind::InvalidData);
    assert_eq!(fs::read(s.file()).unwrap(), bytes, "untouched");
    assert!(!s.root.join(&s.id).join("summary.json.bad").exists());
}

// spec: summary R10 R11
#[test]
fn a_note_without_a_file_has_none_and_a_saved_one_reads_back() {
    let s = Store::new("roundtrip");
    assert_eq!(s.store.load_summary(&s.id).unwrap(), Loaded::None);
    let mut file = SummaryFile {
        summary: Some(Summary {
            text: "Ship on Friday.".into(),
            template: "one-on-one".into(),
            preset: "anthropic".into(),
            model: "claude-opus-5-5".into(),
            created_ms: 1,
        }),
        ..SummaryFile::default()
    };
    file.follow_ups.insert(
        "email".into(),
        Answer {
            text: "Subject: Friday".into(),
            preset: "lmstudio".into(),
            model: "".into(),
            created_ms: 2,
        },
    );
    s.store.save_summary(&s.id, &file).unwrap();
    assert_eq!(s.store.load_summary(&s.id).unwrap(), Loaded::File(file));
    // The note's id is checked as everywhere else: no call reaches outside the notes folder.
    assert!(s.store.load_summary("../outside").is_err());
    // Deleting the note deletes its summary with its folder.
    s.store.delete(&s.id).unwrap();
    assert!(!s.file().exists());
}

// spec: summary R10
#[test]
fn a_save_the_reader_would_reject_is_refused_and_the_earlier_file_stays() {
    let s = Store::new("refused");
    let good = fs::read(fixtures().join("valid/full.json")).unwrap();
    fs::write(s.file(), &good).unwrap();
    let Loaded::File(mut file) = s.store.load_summary(&s.id).unwrap() else {
        panic!("full.json did not read");
    };
    let mut blank = file.follow_ups["actions"].clone();
    blank.text = " ".into();
    file.follow_ups.insert("actions".into(), blank);
    let refused = s.store.save_summary(&s.id, &file);
    assert_eq!(refused.unwrap_err().kind(), std::io::ErrorKind::InvalidData);
    assert_eq!(fs::read(s.file()).unwrap(), good, "the earlier file stays");
}

// spec: summary R17
#[test]
fn export_fixtures_match() {
    let area = fixtures().join("..");
    let mut cases: Vec<_> = fs::read_dir(area.join("export"))
        .unwrap()
        .map(|e| e.unwrap().path())
        .filter(|path| path.extension().is_some_and(|ext| ext == "json"))
        .collect();
    cases.sort();
    assert!(!cases.is_empty(), "no export fixture");
    for path in cases {
        let name = path.file_name().unwrap().to_string_lossy().into_owned();
        let case: serde_json::Value = serde_json::from_slice(&fs::read(&path).unwrap()).unwrap();
        let file = |key: &str| {
            area.join(
                case[key]
                    .as_str()
                    .unwrap_or_else(|| panic!("{name}: {key}")),
            )
        };
        let note = parse_note(&fs::read(file("note")).unwrap()).unwrap();
        let label = |key: &str| case["labels"][key].as_str().unwrap();
        let labels = MarkdownLabels {
            transcript: label("transcript"),
            minutes: label("minutes"),
            my_notes: label("myNotes"),
            summary: label("summary"),
        };
        let expected = fs::read_to_string(file("markdown")).unwrap();
        assert_eq!(
            markdown(&note, case["summary"].as_str(), &labels),
            expected,
            "{name}"
        );
    }
}

// spec: summary R11
#[test]
fn a_peek_tells_no_file_from_one_it_cannot_read_and_sets_nothing_aside() {
    use delia_store::notes::Peeked;
    let s = Store::new("peek");
    assert_eq!(s.store.peek_summary(&s.id).unwrap(), Peeked::Missing);
    let (_, good) = each("valid")
        .into_iter()
        .find(|(name, _)| name == "full.json")
        .unwrap();
    fs::write(s.file(), &good).unwrap();
    assert!(matches!(
        s.store.peek_summary(&s.id).unwrap(),
        Peeked::File(_)
    ));
    for bad in [
        b"not json".to_vec(),
        fs::read(fixtures().join("newer.json")).unwrap(),
    ] {
        fs::write(s.file(), &bad).unwrap();
        assert_eq!(s.store.peek_summary(&s.id).unwrap(), Peeked::Unreadable);
        assert_eq!(fs::read(s.file()).unwrap(), bad, "left in place");
    }
}
