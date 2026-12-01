// Spec: docs/specs/note.md
// Replays shared/fixtures/auto-stop/file/ through a note's stop file (R25).

use delia_store::notes::NoteStore;
use delia_store::stop_file::{StopFile, StopReason};
use std::fs;
use std::path::{Path, PathBuf};

fn fixtures() -> PathBuf {
    Path::new(env!("CARGO_MANIFEST_DIR")).join("../../../../shared/fixtures/auto-stop/file")
}

/// A note store in a fresh folder, with one note's folder, removed on drop.
struct Store {
    root: PathBuf,
    store: NoteStore,
    id: String,
}

impl Store {
    fn new(name: &str) -> Store {
        let root = std::env::temp_dir().join(format!("delia-stop-{}-{name}", std::process::id()));
        let _ = fs::remove_dir_all(&root);
        let store = NoteStore::at(root.clone()).unwrap();
        let id = store.create(1_763_380_000_000).unwrap();
        Store { root, store, id }
    }

    fn file(&self) -> PathBuf {
        self.root.join(&self.id).join("stop.json")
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

// spec: note R25 recording R34. A recording that stopped after a long quiet says so, a reason only Windows writes.
#[test]
fn a_quiet_stop_reads_and_writes_back_byte_for_byte() {
    let bytes = fs::read(
        Path::new(env!("CARGO_MANIFEST_DIR"))
            .join("../../../../shared/fixtures/quiet/file/quiet.json"),
    )
    .unwrap();
    let s = Store::new("quiet");
    fs::write(s.file(), &bytes).unwrap();
    assert_eq!(
        s.store.read_stop(&s.id).unwrap(),
        Some(StopFile {
            reason: StopReason::Quiet
        })
    );
    fs::remove_file(s.file()).unwrap();
    s.store
        .save_stop(
            &s.id,
            &StopFile {
                reason: StopReason::Quiet,
            },
        )
        .unwrap();
    assert_eq!(fs::read(s.file()).unwrap(), bytes);
}

// spec: note R25
#[test]
fn every_valid_file_reads_and_writes_back_byte_for_byte() {
    for (name, bytes) in each("valid") {
        let s = Store::new("valid");
        fs::write(s.file(), &bytes).unwrap();
        let file = s
            .store
            .read_stop(&s.id)
            .unwrap()
            .unwrap_or_else(|| panic!("{name} did not read"));
        fs::remove_file(s.file()).unwrap();
        s.store.save_stop(&s.id, &file).unwrap();
        assert_eq!(fs::read(s.file()).unwrap(), bytes, "{name}");
    }
}

// spec: note R25
#[test]
fn a_file_this_version_cannot_read_gives_no_reason_and_stays_as_it_is() {
    let mut files = each("invalid");
    files.push((
        "newer.json".into(),
        fs::read(fixtures().join("newer.json")).unwrap(),
    ));
    for (name, bytes) in files {
        let s = Store::new("invalid");
        fs::write(s.file(), &bytes).unwrap();
        assert_eq!(s.store.read_stop(&s.id).unwrap(), None, "{name}");
        assert_eq!(
            fs::read(s.file()).unwrap(),
            bytes,
            "{name} is left as it is"
        );
    }
}

// spec: note R25
#[test]
fn no_file_gives_no_reason_and_a_newer_versions_file_is_never_replaced() {
    let s = Store::new("newer");
    assert_eq!(s.store.read_stop(&s.id).unwrap(), None);
    let newer = fs::read(fixtures().join("newer.json")).unwrap();
    fs::write(s.file(), &newer).unwrap();
    let call_ended = StopFile {
        reason: StopReason::CallEnded,
    };
    assert!(s.store.save_stop(&s.id, &call_ended).is_err());
    assert_eq!(fs::read(s.file()).unwrap(), newer);
}
