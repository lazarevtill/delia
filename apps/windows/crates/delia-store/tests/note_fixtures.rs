//! Reads every shared fixture in `shared/fixtures/note/` (docs/specs/note.md, section Fixtures).

use std::path::{Path, PathBuf};

use delia_core::markdown::{MarkdownLabels, markdown};
use delia_store::note_file::{parse_note, write_note};

fn fixtures() -> PathBuf {
    PathBuf::from(concat!(
        env!("CARGO_MANIFEST_DIR"),
        "/../../../../shared/fixtures/note"
    ))
}

/// The `.json` files in one fixture folder, as (file name, bytes), in name order.
fn json_files(dir: &Path) -> Vec<(String, Vec<u8>)> {
    let mut files: Vec<_> = std::fs::read_dir(dir)
        .unwrap_or_else(|e| panic!("{}: {e}", dir.display()))
        .map(|entry| entry.unwrap().path())
        .filter(|path| path.extension().is_some_and(|ext| ext == "json"))
        .map(|path| {
            let name = path.file_name().unwrap().to_string_lossy().into_owned();
            let bytes = std::fs::read(&path).unwrap_or_else(|e| panic!("{name}: {e}"));
            (name, bytes)
        })
        .collect();
    files.sort();
    assert!(!files.is_empty(), "{} has no fixtures", dir.display());
    files
}

// spec: note R1 R2
#[test]
fn valid_notes_round_trip_byte_for_byte() {
    for (name, bytes) in json_files(&fixtures().join("valid")) {
        let note = parse_note(&bytes).unwrap_or_else(|e| panic!("{name}: {e}"));
        assert!(
            write_note(&note) == bytes,
            "{name}: written back differently:\n{}",
            String::from_utf8_lossy(&write_note(&note))
        );
    }
}

// spec: note R3
#[test]
fn invalid_notes_are_rejected() {
    // Each fixture holds one fault; its error must name that fault, not some other problem.
    let expected = [
        ("bad-id.json", "../evil"),
        ("bad-peak.json", "peakPermille"),
        ("bad-q15.json", "40000"),
        ("bad-status.json", "done"),
        ("bad-warning.json", "loud"),
        ("delete-failed-code.json", "delete-failed"),
        ("duplicate-key.json", "duplicate field `title`"),
        ("float-time.json", "1.5"),
        ("line-ends-before-start.json", "ends before it starts"),
        ("low-q15.json", "-32768"),
        ("missing-edited.json", "edited"),
        ("missing-key.json", "language"),
        ("missing-my-notes.json", "myNotes"),
        ("missing-nullable-key.json", "endMs"),
        ("missing-voice-print.json", "voicePrint"),
        ("my-notes-not-text.json", "myNotes"),
        ("newer-version.json", "made by a newer Delia"),
        ("not-json.json", "EOF"),
        ("unknown-key.json", "titleEdited"),
        ("unknown-speaker.json", "p9"),
        ("v1-with-my-notes.json", "myNotes"),
        ("v2-draft.json", "draft"),
        ("v3-edited.json", "edited"),
    ];
    let files = json_files(&fixtures().join("invalid"));
    assert_eq!(
        files
            .iter()
            .map(|(name, _)| name.as_str())
            .collect::<Vec<_>>(),
        expected.iter().map(|(name, _)| *name).collect::<Vec<_>>(),
    );
    for ((name, bytes), (_, fault)) in files.iter().zip(expected) {
        match parse_note(bytes) {
            Ok(_) => panic!("{name} was accepted"),
            Err(e) => assert!(e.to_string().contains(fault), "{name}: {e}"),
        }
    }
}

// spec: note R10
#[test]
fn older_notes_are_written_as_the_current_version() {
    let root = fixtures();
    for version in [1, 2, 3] {
        for (name, bytes) in json_files(&root.join("migrate").join(format!("v{version}"))) {
            assert!(
                String::from_utf8_lossy(&bytes).contains(&format!("\"schemaVersion\": {version},")),
                "v{version}/{name} is a version {version} note"
            );
            let note = parse_note(&bytes).unwrap_or_else(|e| panic!("v{version}/{name}: {e}"));
            let expected = std::fs::read(root.join("valid").join(&name)).unwrap();
            assert!(
                write_note(&note) == expected,
                "v{version}/{name}: written as:\n{}",
                String::from_utf8_lossy(&write_note(&note))
            );
        }
    }
}

// spec: note R4
#[test]
fn export_fixtures_match() {
    let root = fixtures();
    for (name, bytes) in json_files(&root.join("export")) {
        let case: serde_json::Value = serde_json::from_slice(&bytes).unwrap();
        let path = |key: &str| {
            root.join(
                case[key]
                    .as_str()
                    .unwrap_or_else(|| panic!("{name}: {key}")),
            )
        };
        let note = parse_note(&std::fs::read(path("note")).unwrap()).unwrap();
        let labels = MarkdownLabels {
            transcript: case["labels"]["transcript"].as_str().unwrap(),
            minutes: case["labels"]["minutes"].as_str().unwrap(),
            my_notes: case["labels"]["myNotes"].as_str().unwrap(),
            summary: "", // a note with no summary has no summary section (summary R17)
        };
        let expected = std::fs::read_to_string(path("markdown")).unwrap();
        assert_eq!(markdown(&note, None, &labels), expected, "{name}");
    }
}
