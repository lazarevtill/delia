// Spec: docs/specs/recording.md
//! The recording pipeline state machine (R1 to R12): the stage and an event give the next stage and the effects.
//! The app carries out each effect and reports its outcome as the next event.

use crate::note::{ErrorCode, NoteStatus};

#[derive(Clone, Debug, PartialEq, Eq)]
pub enum Stage {
    Recording,
    Preparing,
    Transcribing { source: usize, chunk: usize },
    Diarizing,
    Saving,
    DeletingAudio,
    Done,
    Failed,
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub enum PipelineEvent {
    Stop,
    Retry,
    /// One list per source, the microphone first, one flag per chunk in time order: true for exact digital silence.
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
        code: ErrorCode,
        detail: String,
    },
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub enum PipelineEffect {
    MarkProcessing,
    PrepareAudio,
    Decode { source: usize, chunk: usize },
    Diarize,
    SaveReady,
    DeleteAudio,
    MarkFailed { code: ErrorCode, detail: String },
}

pub struct Pipeline {
    stage: Stage,
    silent: Vec<Vec<bool>>,
    diarize: bool,
}

impl Pipeline {
    /// R11: the note's saved status sets the starting stage.
    pub fn new(status: NoteStatus) -> Pipeline {
        let stage = match status {
            NoteStatus::Recording | NoteStatus::Processing => Stage::Recording,
            // A draft has no recording: nothing runs until Record attaches one (note R13).
            NoteStatus::Ready | NoteStatus::Draft => Stage::Done,
            NoteStatus::Failed => Stage::Failed,
        };
        Pipeline {
            stage,
            silent: Vec::new(),
            diarize: false,
        }
    }

    /// Applies one event and returns the effects the app must carry out, in order.
    pub fn handle(&mut self, event: PipelineEvent) -> Vec<PipelineEffect> {
        use PipelineEffect as Fx;
        use PipelineEvent as Ev;
        let (stage, effects) = match (&self.stage, event) {
            // R1, R9
            (Stage::Recording, Ev::Stop) | (Stage::Failed, Ev::Retry) => {
                (Stage::Preparing, vec![Fx::MarkProcessing, Fx::PrepareAudio])
            }
            // R10
            (Stage::Preparing, Ev::AudioPrepared { silent, .. }) if silent.is_empty() => (
                Stage::Failed,
                vec![Fx::MarkFailed {
                    code: ErrorCode::AudioMissing,
                    detail: String::new(),
                }],
            ),
            // R2, R3: the flags are kept only from an accepted audioPrepared
            (Stage::Preparing, Ev::AudioPrepared { silent, diarize }) => {
                self.silent = silent;
                self.diarize = diarize;
                self.next(None)
            }
            (
                &Stage::Transcribing { source, chunk },
                Ev::ChunkDone {
                    source: s,
                    chunk: c,
                },
            ) if (s, c) == (source, chunk) => self.next(Some((source, chunk))),
            // R4
            (Stage::Diarizing, Ev::Diarized) => (Stage::Saving, vec![Fx::SaveReady]),
            // R5
            (Stage::Saving, Ev::Saved) => (Stage::DeletingAudio, vec![Fx::DeleteAudio]),
            (Stage::DeletingAudio, Ev::AudioDeleted) => (Stage::Done, Vec::new()),
            // R8: the ready note is already saved
            (Stage::DeletingAudio, Ev::StepFailed { .. }) => (Stage::Done, Vec::new()),
            // R6, R7
            (
                Stage::Preparing | Stage::Transcribing { .. } | Stage::Diarizing | Stage::Saving,
                Ev::StepFailed { code, detail },
            ) => (Stage::Failed, vec![Fx::MarkFailed { code, detail }]),
            // R12
            _ => return Vec::new(),
        };
        self.stage = stage;
        effects
    }

    pub fn stage(&self) -> &Stage {
        &self.stage
    }

    /// R2 to R4: decode the first non-silent chunk after `after`, across sources in order; with none left,
    /// diarize when asked to, otherwise save.
    fn next(&self, after: Option<(usize, usize)>) -> (Stage, Vec<PipelineEffect>) {
        let next = self
            .silent
            .iter()
            .enumerate()
            .flat_map(|(s, chunks)| {
                chunks
                    .iter()
                    .enumerate()
                    .map(move |(c, &silent)| (s, c, silent))
            })
            .find(|&(s, c, silent)| !silent && after.is_none_or(|a| (s, c) > a));
        match next {
            Some((source, chunk, _)) => (
                Stage::Transcribing { source, chunk },
                vec![PipelineEffect::Decode { source, chunk }],
            ),
            None if self.diarize => (Stage::Diarizing, vec![PipelineEffect::Diarize]),
            None => (Stage::Saving, vec![PipelineEffect::SaveReady]),
        }
    }
}
