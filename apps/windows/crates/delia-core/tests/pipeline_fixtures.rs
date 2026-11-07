//! Replays every shared fixture in `shared/fixtures/recording/` (docs/specs/recording.md, section Fixtures).

use std::path::PathBuf;

use delia_core::language::{heard_enough, sounds_russian};
use delia_core::note::{ErrorCode, NoteStatus};
use delia_core::pipeline::{Pipeline, PipelineEffect, PipelineEvent, Stage};
use delia_core::retention::{KeptAudio, next_to_sweep};
use delia_core::transcript::TimedWord;
use serde::Deserialize;
use serde::de::IgnoredAny;

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct TraceFixture {
    #[serde(rename = "rules")]
    _rules: IgnoredAny,
    status: String,
    start: StageJson,
    trace: Vec<Entry>,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct Entry {
    event: Event,
    effects: Vec<Effect>,
    stage: StageJson,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct StartStages {
    #[serde(rename = "rules")]
    _rules: IgnoredAny,
    cases: Vec<Case>,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct Case {
    status: String,
    stage: StageJson,
}

#[derive(Deserialize)]
#[serde(tag = "type", rename_all = "camelCase", deny_unknown_fields)]
enum StageJson {
    Recording,
    Preparing,
    Transcribing { source: usize, chunk: usize },
    Diarizing,
    Saving,
    DeletingAudio,
    Done,
    Failed,
}

#[derive(Deserialize)]
#[serde(tag = "type", rename_all = "camelCase", deny_unknown_fields)]
enum Event {
    Stop,
    Retry,
    AudioPrepared {
        silent: Vec<Vec<bool>>,
        diarize: bool,
    },
    ChunkDone {
        source: usize,
        chunk: usize,
    },
    Diarized,
    Saved,
    AudioDeleted,
    StepFailed {
        code: String,
        detail: String,
    },
}

#[derive(Deserialize)]
#[serde(tag = "type", rename_all = "camelCase", deny_unknown_fields)]
enum Effect {
    MarkProcessing,
    PrepareAudio,
    Decode { source: usize, chunk: usize },
    Diarize,
    SaveReady,
    DeleteAudio,
    MarkFailed { code: String, detail: String },
}

fn status(name: &str) -> NoteStatus {
    NoteStatus::parse(name).unwrap_or_else(|| panic!("unknown status {name:?}"))
}

fn code(name: &str) -> ErrorCode {
    ErrorCode::parse(name).unwrap_or_else(|| panic!("unknown error code {name:?}"))
}

fn stage(stage: StageJson) -> Stage {
    match stage {
        StageJson::Recording => Stage::Recording,
        StageJson::Preparing => Stage::Preparing,
        StageJson::Transcribing { source, chunk } => Stage::Transcribing { source, chunk },
        StageJson::Diarizing => Stage::Diarizing,
        StageJson::Saving => Stage::Saving,
        StageJson::DeletingAudio => Stage::DeletingAudio,
        StageJson::Done => Stage::Done,
        StageJson::Failed => Stage::Failed,
    }
}

fn event(event: Event) -> PipelineEvent {
    match event {
        Event::Stop => PipelineEvent::Stop,
        Event::Retry => PipelineEvent::Retry,
        Event::AudioPrepared { silent, diarize } => {
            PipelineEvent::AudioPrepared { silent, diarize }
        }
        Event::ChunkDone { source, chunk } => PipelineEvent::ChunkDone { source, chunk },
        Event::Diarized => PipelineEvent::Diarized,
        Event::Saved => PipelineEvent::Saved,
        Event::AudioDeleted => PipelineEvent::AudioDeleted,
        Event::StepFailed { code: c, detail } => PipelineEvent::StepFailed {
            code: code(&c),
            detail,
        },
    }
}

fn effect(effect: Effect) -> PipelineEffect {
    match effect {
        Effect::MarkProcessing => PipelineEffect::MarkProcessing,
        Effect::PrepareAudio => PipelineEffect::PrepareAudio,
        Effect::Decode { source, chunk } => PipelineEffect::Decode { source, chunk },
        Effect::Diarize => PipelineEffect::Diarize,
        Effect::SaveReady => PipelineEffect::SaveReady,
        Effect::DeleteAudio => PipelineEffect::DeleteAudio,
        Effect::MarkFailed { code: c, detail } => PipelineEffect::MarkFailed {
            code: code(&c),
            detail,
        },
    }
}

fn replay(file: &str, text: &str) {
    let fixture: TraceFixture =
        serde_json::from_str(text).unwrap_or_else(|e| panic!("{file}: {e}"));
    assert!(!fixture.trace.is_empty(), "{file}: no trace entry");
    let mut pipeline = Pipeline::new(status(&fixture.status));
    assert_eq!(pipeline.stage(), &stage(fixture.start), "{file}: start");
    for (i, entry) in fixture.trace.into_iter().enumerate() {
        let at = format!("{file}, trace entry {i}");
        let expected: Vec<PipelineEffect> = entry.effects.into_iter().map(effect).collect();
        assert_eq!(
            pipeline.handle(event(entry.event)),
            expected,
            "{at}: effects"
        );
        assert_eq!(pipeline.stage(), &stage(entry.stage), "{at}: stage");
    }
}

fn start_stages(text: &str) {
    let fixture: StartStages =
        serde_json::from_str(text).unwrap_or_else(|e| panic!("start-stages.json: {e}"));
    assert!(!fixture.cases.is_empty(), "start-stages.json: no cases");
    for case in fixture.cases {
        assert_eq!(
            Pipeline::new(status(&case.status)).stage(),
            &stage(case.stage),
            "start-stages.json: status {:?}",
            case.status
        );
    }
}

// spec: recording R1 R2 R3 R4 R5 R6 R7 R8 R9 R10 R11 R12 R29 R31
#[test]
fn recording_fixtures() {
    let dir = PathBuf::from(concat!(
        env!("CARGO_MANIFEST_DIR"),
        "/../../../../shared/fixtures/recording"
    ));
    let mut traces = 0;
    let mut seen = Vec::new();
    for path in std::fs::read_dir(&dir).unwrap_or_else(|e| panic!("{}: {e}", dir.display())) {
        let path = path.unwrap().path();
        let file = path.file_name().unwrap().to_string_lossy().into_owned();
        let text = std::fs::read_to_string(&path).unwrap_or_else(|e| panic!("{file}: {e}"));
        match file.as_str() {
            "start-stages.json" => start_stages(&text),
            "retention.json" => retention(&text),
            "auto-language.json" => auto_language(&text),
            // R36: the WAV timeline of a pause, replayed by delia-audio's track tests, where the timeline is.
            "pause.json" => {}
            // R39: a sleep on the WAV timeline, replayed there too.
            "sleep.json" => {}
            // R37: the tray menu, replayed by the shell's tray tests, where the menu is.
            "tray-menu.json" => {}
            // R40: the island's placement, buttons and model, replayed by the shell's island tests, where it is.
            "island.json" => {}
            _ => {
                replay(&file, &text);
                traces += 1;
            }
        }
        seen.push(file);
    }
    assert!(traces > 0, "no trace fixture in {}", dir.display());
    for file in ["start-stages.json", "retention.json", "auto-language.json"] {
        assert!(
            seen.iter().any(|f| f == file),
            "no {file} in {}",
            dir.display()
        );
    }
}

/// The text a replay panicked with, or `None` when it did not panic.
fn panic_text(run: impl FnOnce() + std::panic::UnwindSafe) -> Option<String> {
    let panic = std::panic::catch_unwind(run).err()?;
    panic
        .downcast_ref::<String>()
        .cloned()
        .or_else(|| panic.downcast_ref::<&str>().map(|s| s.to_string()))
}

#[test]
fn a_fixture_with_nothing_to_replay_fails() {
    let trace =
        r#"{"rules": [], "status": "recording", "start": {"type": "recording"}, "trace": []}"#;
    let message = panic_text(|| replay("empty.json", trace));
    assert!(
        message.as_ref().is_some_and(|m| m.contains("no trace")),
        "an empty trace must fail, but the replay said {message:?}"
    );
    let message = panic_text(|| start_stages(r#"{"rules": [], "cases": []}"#));
    assert!(
        message.as_ref().is_some_and(|m| m.contains("no cases")),
        "empty cases must fail, but the replay said {message:?}"
    );
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct Retention {
    #[serde(rename = "rules")]
    _rules: IgnoredAny,
    cases: Vec<RetentionCase>,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields, rename_all = "camelCase")]
struct RetentionCase {
    name: String,
    budget: u64,
    notes: Vec<RetentionNote>,
    swept: Vec<String>,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields, rename_all = "camelCase")]
struct RetentionNote {
    id: String,
    start_ms: i64,
    status: String,
    bytes: u64,
    #[serde(default)]
    stuck: bool,
}

/// R31: `retention.json` replays the sweep with every delete succeeding.
fn retention(text: &str) {
    let fixture: Retention =
        serde_json::from_str(text).unwrap_or_else(|e| panic!("retention.json: {e}"));
    assert!(!fixture.cases.is_empty(), "retention.json: no cases");
    for case in fixture.cases {
        let mut notes: Vec<KeptAudio> = case
            .notes
            .iter()
            .map(|n| KeptAudio {
                id: n.id.clone(),
                start_ms: n.start_ms,
                ready: NoteStatus::parse(&n.status)
                    .unwrap_or_else(|| panic!("{}: status {:?}", case.name, n.status))
                    == NoteStatus::Ready,
                bytes: n.bytes,
                stuck: n.stuck,
            })
            .collect();
        let mut swept = Vec::new();
        while let Some(id) = next_to_sweep(&notes, case.budget).map(str::to_string) {
            let note = notes.iter_mut().find(|n| n.id == id).unwrap();
            note.bytes = 0;
            swept.push(id);
        }
        assert_eq!(swept, case.swept, "retention.json: {}", case.name);
    }
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields, rename_all = "camelCase")]
struct AutoLanguage {
    #[serde(rename = "rules")]
    _rules: IgnoredAny,
    detect_seconds: f64,
    cyrillic_share: f64,
    cases: Vec<AutoLanguageCase>,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct AutoLanguageCase {
    name: String,
    words: Vec<WordJson>,
    enough: bool,
    russian: bool,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct WordJson {
    text: String,
    start: f64,
    end: f64,
}

/// R29: `auto-language.json` pins when Auto has heard enough and when that speech is Russian.
fn auto_language(text: &str) {
    let fixture: AutoLanguage =
        serde_json::from_str(text).unwrap_or_else(|e| panic!("auto-language.json: {e}"));
    assert!(!fixture.cases.is_empty(), "auto-language.json: no cases");
    for case in fixture.cases {
        let words: Vec<TimedWord> = case
            .words
            .into_iter()
            .map(|w| TimedWord {
                text: w.text,
                start: w.start,
                end: w.end,
            })
            .collect();
        assert_eq!(
            heard_enough(&words, fixture.detect_seconds),
            case.enough,
            "auto-language.json: {}: enough",
            case.name
        );
        assert_eq!(
            sounds_russian(&words, fixture.detect_seconds, fixture.cyrillic_share),
            case.russian,
            "auto-language.json: {}: russian",
            case.name
        );
    }
}
