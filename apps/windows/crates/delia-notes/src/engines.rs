// Spec: docs/specs/recording.md
// Ported from Coucou windows/src-tauri/src/speech/mod.rs (77cca6f). MIT License, Copyright (c) 2026 Louis Raillé.
//! The speech engine behind the notes: whether it is installed, and one decoder per run, behind a trait so the runner
//! can be tested without a model (R6, R25).

use delia_core::transcript::{TimedWord, Turn};
use delia_speech::{Recognizer, SpeechError};
use std::path::PathBuf;
use std::sync::Arc;

/// One chunk of 16 kHz mono audio, starting `offset_seconds` into the recording, decoded into words on the
/// recording's timeline. `None` is a failed chunk.
pub trait Decoder: Send + Sync {
    fn decode(&self, chunk: &[f32], offset_seconds: f64) -> Option<Vec<TimedWord>>;
}

/// The engines a note is transcribed with: the speech engine and the diarizer.
pub trait Engines: Send + Sync {
    /// Whether the engine's model set is installed (R25), as setup reports it.
    fn installed(&self) -> bool;
    /// A newly loaded decoder of the engine. An error names the reason and fails the run as `decode-failed`. The
    /// notes share one between the runner and the live transcript (R34).
    fn decoder(&self) -> Result<Arc<dyn Decoder>, String>;
    /// Whether the diarizer's model set is installed: a run diarizes only then (R33).
    fn diarizer_installed(&self) -> bool;
    /// The voices of 16 kHz mono audio as turns, each long enough one with its voice print (voice-prints R1). An
    /// error names the reason and fails the run as `diarize-failed`.
    fn diarize(&self, samples: &[f32]) -> Result<Vec<Turn>, String>;
    /// The sha256 of the embedding model, stored with each print (voice-prints R4).
    fn embedding_model(&self) -> String;
}

/// Delia's own engines: the recognizer of `delia-speech`, from the models folder that guided setup filled.
pub struct SpeechEngines {
    pub models_dir: PathBuf,
}

impl Engines for SpeechEngines {
    /// Speech R12: the engine's set, or until it is installed one it replaces.
    fn installed(&self) -> bool {
        delia_speech::engine_set(&self.models_dir).is_some()
    }

    fn decoder(&self) -> Result<Arc<dyn Decoder>, String> {
        let set = delia_speech::engine_set(&self.models_dir).unwrap_or(delia_speech::model_set());
        let recognizer = Recognizer::load_set(&self.models_dir, set)
            .and_then(|r| {
                delia_speech::warm_up(|chunk, offset| r.decode(chunk, offset)).map(|()| r)
            })
            .map_err(|e| match e {
                SpeechError::ModelMissing(set) => format!("the model set {set} is not installed"),
                SpeechError::LoadFailed(reason) => reason,
            })?;
        Ok(Arc::new(recognizer))
    }

    fn diarizer_installed(&self) -> bool {
        delia_speech::diarizer_installed(&self.models_dir)
    }

    fn diarize(&self, samples: &[f32]) -> Result<Vec<Turn>, String> {
        let mut turns = delia_speech::diarize(&self.models_dir, samples)?;
        delia_speech::turn_prints(&self.models_dir, samples, &mut turns)?;
        Ok(turns)
    }

    fn embedding_model(&self) -> String {
        delia_speech::embedding_model().to_string()
    }
}

impl Decoder for Recognizer {
    fn decode(&self, chunk: &[f32], offset_seconds: f64) -> Option<Vec<TimedWord>> {
        Recognizer::decode(self, chunk, offset_seconds)
    }
}
