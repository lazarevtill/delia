// Spec: docs/specs/recording.md
// Ported from Coucou windows/src-tauri/src/speech/mod.rs (77cca6f). MIT License, Copyright (c) 2026 Louis Raillé.
//! The speech engines behind the notes: whether the engine for a language is installed, and one decoder per run,
//! behind a trait so the runner can be tested without a model (R6, R25).

use delia_core::transcript::TimedWord;
use delia_speech::{EngineKind, Recognizer, SpeechError};
use std::path::PathBuf;

/// One chunk of 16 kHz mono audio, starting `offset_seconds` into the recording, decoded into words on the
/// recording's timeline. `None` is a failed chunk.
pub trait Decoder: Send {
    fn decode(&self, chunk: &[f32], offset_seconds: f64) -> Option<Vec<TimedWord>>;
}

/// The engines a note is transcribed with.
pub trait Engines: Send + Sync {
    /// Whether the engine's model set is installed (R25), as setup reports it.
    fn installed(&self, kind: EngineKind) -> bool;
    /// The decoder for one run. An error names the reason and fails the run as `decode-failed`.
    fn decoder(&self, kind: EngineKind) -> Result<Box<dyn Decoder>, String>;
}

/// Delia's own engines: the recognizer of `delia-speech`, from the models folder that guided setup filled.
pub struct SpeechEngines {
    pub models_dir: PathBuf,
}

impl Engines for SpeechEngines {
    fn installed(&self, kind: EngineKind) -> bool {
        delia_net::set_installed(&self.models_dir, kind.set())
    }

    fn decoder(&self, kind: EngineKind) -> Result<Box<dyn Decoder>, String> {
        let recognizer = Recognizer::load(&self.models_dir, kind).map_err(|e| match e {
            SpeechError::ModelMissing(set) => format!("the model set {set} is not installed"),
            SpeechError::LoadFailed(reason) => reason,
        })?;
        Ok(Box::new(recognizer))
    }
}

impl Decoder for Recognizer {
    fn decode(&self, chunk: &[f32], offset_seconds: f64) -> Option<Vec<TimedWord>> {
        Recognizer::decode(self, chunk, offset_seconds)
    }
}
