//! Opt-in file-to-ready-note qualification; no microphone, desktop input or network access.
#![cfg(target_os = "linux")]
use delia_core::note::NoteStatus;
use delia_notes::{Labels, Notes, Power, SpeechEngines};
use delia_store::notes::NoteStore;
use std::{path::PathBuf, sync::Arc, time::Duration};

struct NoDevices;
impl Power for NoDevices {
    fn keep_awake(&self) -> Box<dyn Send> {
        Box::new(())
    }
}

// spec: import R3; speech R7; note R1. The real decoder, inference and note writer run together.
#[test]
#[ignore = "model: loads verified speech models, imports a public fixture and saves a ready note; DELIA_HW_TESTS=1 and DELIA_MODELS_DIR required"]
fn linux_import_reaches_a_saved_ready_note_with_real_models() {
    assert_eq!(std::env::var("DELIA_HW_TESTS").as_deref(), Ok("1"));
    let models = PathBuf::from(
        std::env::var_os("DELIA_MODELS_DIR").expect("explicit isolated models folder"),
    );
    let root = std::env::temp_dir().join(format!("delia-linux-pipeline-{}", std::process::id()));
    assert!(!root.exists(), "use a fresh test folder");
    let store = NoteStore::at(root.clone()).unwrap();
    let temp = store.import_temp().unwrap();
    let fixture = PathBuf::from(env!("CARGO_MANIFEST_DIR"))
        .join("../../../../shared/fixtures/speech/librispeech-6930-75918.wav");
    let config: serde_json::Value =
        serde_json::from_str(include_str!("../../../../../shared/config/import.json")).unwrap();
    let max_rate = config["maxSampleRate"].as_u64().unwrap() as u32;
    let duration = delia_audio::import_file(&fixture, &temp, u64::MAX, max_rate).unwrap();
    let notes = Notes::open(
        store,
        Arc::new(SpeechEngines { models_dir: models }),
        Arc::new(NoDevices),
        Labels {
            me: "Me".into(),
            person: "Person {0}".into(),
            others: "Others".into(),
            call: vec!["Call {0}".into()],
            names: vec![],
        },
        u64::MAX,
        Arc::new(|_| ()),
    );
    let id = notes
        .import(
            "Public speech fixture".into(),
            1_000,
            "2026-12-04 00:00".into(),
            &temp,
            duration,
        )
        .unwrap();
    assert!(notes.wait_idle(Duration::from_secs(180)));
    let saved = NoteStore::at(root.clone()).unwrap().load(&id).unwrap();
    assert_eq!(saved.status, NoteStatus::Ready);
    assert!(!saved.lines.is_empty());
    assert!(
        saved
            .lines
            .iter()
            .any(|line| line.text.to_lowercase().contains("princess"))
    );
    drop(notes);
    std::fs::remove_dir_all(root).unwrap();
}
