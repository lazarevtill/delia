// Spec: docs/specs/recording.md
// Ported from Coucou windows/src-tauri/src/speech/mod.rs (77cca6f). MIT License, Copyright (c) 2026 Louis Raillé.
//! The speech engines behind the notes: whether the engine for a language is installed, and one decoder per run,
//! behind a trait so the runner can be tested without a model (R6, R25).

use delia_core::transcript::{TimedWord, Turn};
use delia_speech::{EngineKind, Recognizer, SpeechError};
use std::path::PathBuf;
use std::sync::Arc;

/// One chunk of 16 kHz mono audio, starting `offset_seconds` into the recording, decoded into words on the
/// recording's timeline. `None` is a failed chunk.
pub trait Decoder: Send + Sync {
    fn decode(&self, chunk: &[f32], offset_seconds: f64) -> Option<Vec<TimedWord>>;
}

/// The engines a note is transcribed with.
pub trait Engines: Send + Sync {
    /// Whether the engine's model set is installed (R25), as setup reports it.
    fn installed(&self, kind: EngineKind) -> bool;
    /// Whether the engine's model set is on its way: its setup step is pending or running (R29).
    fn downloading(&self, kind: EngineKind) -> bool;
    /// A newly loaded decoder of the engine. An error names the reason and fails the run as `decode-failed`. The
    /// notes share one per engine between the runner and the live transcript (R34).
    fn decoder(&self, kind: EngineKind) -> Result<Arc<dyn Decoder>, String>;
    /// Whether the diarizer's model set is installed: a run diarizes only then (R33).
    fn diarizer_installed(&self) -> bool;
    /// The voices of 16 kHz mono audio as turns, each long enough one with its voice print (voice-prints R1). An
    /// error names the reason and fails the run as `diarize-failed`.
    fn diarize(&self, samples: &[f32]) -> Result<Vec<Turn>, String>;
    /// The sha256 of the embedding model, stored with each print (voice-prints R4).
    fn embedding_model(&self) -> String;
}

/// Delia's own engines: the recognizer of `delia-speech`, from the models folder that guided setup filled, and
/// setup's answer to whether an engine is downloading.
pub struct SpeechEngines {
    pub models_dir: PathBuf,
    pub downloading: Box<dyn Fn(EngineKind) -> bool + Send + Sync>,
}

impl Engines for SpeechEngines {
    fn installed(&self, kind: EngineKind) -> bool {
        delia_net::set_installed(&self.models_dir, kind.set())
    }

    fn downloading(&self, kind: EngineKind) -> bool {
        (self.downloading)(kind)
    }

    fn decoder(&self, kind: EngineKind) -> Result<Arc<dyn Decoder>, String> {
        let recognizer = Recognizer::load(&self.models_dir, kind)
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
