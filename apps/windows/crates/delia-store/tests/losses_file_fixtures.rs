// Spec: docs/specs/note.md
// Replays shared/fixtures/losses/file/ through a note's losses file (R29).

use delia_store::notes::NoteStore;
use std::fs;
use std::path::{Path, PathBuf};

fn each(folder: &str) -> Vec<PathBuf> {
    let root =
        Path::new(env!("CARGO_MANIFEST_DIR")).join("../../../../shared/fixtures/losses/file");
    let found: Vec<PathBuf> = fs::read_dir(root.join(folder))
        .unwrap()
        .map(|entry| entry.unwrap().path())
        .filter(|path| path.is_file())
        .collect();
    assert!(!found.is_empty(), "no fixture in {folder}");
    found
}

/// Runs `check` on a store in a fresh folder with one note, and the path of its losses file.
fn with_note(name: &str, check: impl FnOnce(&NoteStore, &str, &Path)) {
    let root = std::env::temp_dir().join(format!("delia-losses-{}-{name}", std::process::id()));
    let _ = fs::remove_dir_all(&root);
    let store = NoteStore::at(root.clone()).unwrap();
    let id = store.create(1_763_380_000_000).unwrap();
    check(&store, &id, &root.join(&id).join("losses.json"));
    fs::remove_dir_all(&root).unwrap();
}

// spec: note R29
#[test]
fn every_valid_file_reads_and_writes_back_byte_for_byte() {
    for path in each("valid") {
        with_note("valid", |store, id, file| {
            assert_eq!(store.read_losses(id).unwrap(), None, "no file yet");
            fs::copy(&path, file).unwrap();
            let read = store.read_losses(id).unwrap();
            let read = read.unwrap_or_else(|| panic!("{} did not read", path.display()));
            fs::remove_file(file).unwrap();
            store.save_losses(id, &read).unwrap();
            assert_eq!(
                fs::read(file).unwrap(),
                fs::read(&path).unwrap(),
                "{}",
                path.display()
            );
        });
    }
}

// spec: note R29
#[test]
fn a_file_this_version_cannot_read_gives_nothing_and_stays_as_it_is() {
    for path in each("invalid").into_iter().chain(each("")) {
        with_note("invalid", |store, id, file| {
            fs::copy(&path, file).unwrap();
            assert_eq!(store.read_losses(id).unwrap(), None, "{}", path.display());
            assert_eq!(
                fs::read(file).unwrap(),
                fs::read(&path).unwrap(),
                "left as it is"
            );
        });
    }
}
