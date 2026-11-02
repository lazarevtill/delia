//! Replays every shared fixture in `shared/fixtures/recording/` (docs/specs/recording.md, section Fixtures).

use std::path::PathBuf;

use delia_core::note::{ErrorCode, NoteStatus};
use delia_core::pipeline::{Pipeline, PipelineEffect, PipelineEvent, Stage};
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
    for case in fixture.cases {
        assert_eq!(
            Pipeline::new(status(&case.status)).stage(),
            &stage(case.stage),
            "start-stages.json: status {:?}",
            case.status
        );
    }
}

// spec: recording R1 R2 R3 R4 R5 R6 R7 R8 R9 R10 R11 R12
#[test]
fn recording_fixtures() {
    let dir = PathBuf::from(concat!(
        env!("CARGO_MANIFEST_DIR"),
        "/../../../../shared/fixtures/recording"
    ));
    let mut count = 0;
    for path in std::fs::read_dir(&dir).unwrap_or_else(|e| panic!("{}: {e}", dir.display())) {
        let path = path.unwrap().path();
        let file = path.file_name().unwrap().to_string_lossy().into_owned();
        let text = std::fs::read_to_string(&path).unwrap_or_else(|e| panic!("{file}: {e}"));
        if file == "start-stages.json" {
            start_stages(&text);
        } else {
            replay(&file, &text);
        }
        count += 1;
    }
    assert!(count > 0, "no fixture in {}", dir.display());
}
