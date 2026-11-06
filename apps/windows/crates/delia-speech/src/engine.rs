// Spec: docs/specs/speech.md
// Ported from Coucou windows/src-tauri/src/speech/mod.rs (77cca6f). MIT License, Copyright (c) 2026 Louis Raillé.
//! The speech engines and the recognizer: Parakeet through sherpa-onnx on the CPU (R1, R6), and a recording
//! transcribed chunk by chunk (R3, R4, R5).

use crate::chunks::padded;
use crate::{Engine, SAMPLE_RATE, config, plan_chunks, samples, seconds, words_from_tokens};
use delia_core::note::Language;
use delia_core::transcript::TimedWord;
use sherpa_onnx::{OfflineRecognizer, OfflineRecognizerConfig, OfflineTransducerModelConfig};
use std::path::Path;

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum EngineKind {
    Parakeet,
    GigaAm,
}

impl EngineKind {
    /// R8, R29: Auto starts on Parakeet (the runner may switch it to GigaAM, recording R29); Russian is GigaAM.
    pub fn for_language(language: Language) -> EngineKind {
        match language {
            Language::Auto => EngineKind::Parakeet,
            Language::Russian => EngineKind::GigaAm,
        }
    }

    fn engine(self) -> &'static Engine {
        match self {
            EngineKind::Parakeet => &config().engines.parakeet,
            EngineKind::GigaAm => &config().engines.gigaam,
        }
    }

    /// The model set in `shared/config/models.json`.
    pub fn set(self) -> &'static str {
        &self.engine().set
    }

    pub fn max_chunk_seconds(self) -> f64 {
        self.engine().max_chunk_seconds
    }

    /// The files of the set, as sherpa-onnx's `nemo_transducer` takes them: encoder, decoder, joiner, tokens.
    fn files(self) -> [&'static str; 4] {
        match self {
            EngineKind::Parakeet => [
                "encoder.int8.onnx",
                "decoder.int8.onnx",
                "joiner.int8.onnx",
                "tokens.txt",
            ],
            // GigaAM v3 e2e: the decoder and joiner ship unquantized (speech R8).
            EngineKind::GigaAm => [
                "encoder.int8.onnx",
                "decoder.onnx",
                "joiner.onnx",
                "tokens.txt",
            ],
        }
    }
}

/// R1: the configured thread count, but never more than the `available` logical processors, and at least one.
pub fn threads(configured: i32, available: usize) -> i32 {
    configured
        .min(i32::try_from(available).unwrap_or(i32::MAX))
        .max(1)
}

#[derive(Debug)]
pub enum SpeechError {
    /// A file of the set is missing: `model-missing`. Holds the set.
    ModelMissing(String),
    /// sherpa-onnx could not create the recognizer: `decode-failed`. Holds the reason.
    LoadFailed(String),
}

pub struct Recognizer {
    inner: OfflineRecognizer,
    kind: EngineKind,
}

impl Recognizer {
    /// The engine's recognizer from `models_dir/<set>/`, on the CPU (R1, R6).
    pub fn load(models_dir: &Path, kind: EngineKind) -> Result<Recognizer, SpeechError> {
        let set = kind.set();
        if !delia_net::set_installed(models_dir, set) {
            return Err(SpeechError::ModelMissing(set.to_string()));
        }
        let dir = models_dir.join(set);
        let path = |file: &str| Some(dir.join(file).to_string_lossy().into_owned());
        let [encoder, decoder, joiner, tokens] = kind.files();
        let mut cfg = OfflineRecognizerConfig::default();
        cfg.model_config.transducer = OfflineTransducerModelConfig {
            encoder: path(encoder),
            decoder: path(decoder),
            joiner: path(joiner),
        };
        cfg.model_config.tokens = path(tokens);
        cfg.model_config.model_type = Some("nemo_transducer".into());
        let available = std::thread::available_parallelism().map_or(1, |n| n.get());
        cfg.model_config.num_threads = threads(config().threads, available);
        cfg.model_config.provider = Some("cpu".into());
        let inner = OfflineRecognizer::create(&cfg).ok_or_else(|| {
            SpeechError::LoadFailed(format!(
                "sherpa-onnx could not create the recognizer from {}",
                dir.display()
            ))
        })?;
        Ok(Recognizer { inner, kind })
    }

    /// The words of one chunk of 16 kHz mono audio that starts `offset_seconds` into the recording, padded to
    /// `minDecodeSeconds` for the model (R4) and timed on the recording (R5). None when sherpa-onnx gives no result.
    pub fn decode(&self, chunk: &[f32], offset_seconds: f64) -> Option<Vec<TimedWord>> {
        let stream = self.inner.create_stream();
        stream.accept_waveform(
            SAMPLE_RATE as i32,
            &padded(chunk, samples(config().min_decode_seconds)),
        );
        self.inner.decode(&stream);
        let result = stream.get_result()?;
        let times = result.timestamps.as_deref().unwrap_or(&[]);
        // The real length, not the padded one: no word ends after the audio does.
        Some(words_from_tokens(
            &result.tokens,
            times,
            offset_seconds,
            seconds(chunk.len()),
            config().last_word_seconds,
        ))
    }
}

/// Every chunk of `samples` decoded in order, the silent ones skipped (R3). None if any chunk fails: a failed chunk
/// never becomes a complete transcript.
pub fn transcribe(rec: &Recognizer, samples: &[f32], kind: EngineKind) -> Option<Vec<TimedWord>> {
    debug_assert_eq!(
        rec.kind, kind,
        "chunks are cut for the engine that decodes them"
    );
    let mut words = Vec::new();
    for chunk in plan_chunks(samples, kind) {
        if !chunk.silent {
            words.extend(rec.decode(
                &samples[chunk.offset..chunk.offset + chunk.len],
                seconds(chunk.offset),
            )?);
        }
    }
    Some(words)
}

#[cfg(test)]
mod tests {
    use super::{EngineKind, Recognizer, SpeechError, threads, transcribe};
    use delia_core::note::Language;
    use delia_core::text::{normalized_words, word_distance};
    use std::path::{Path, PathBuf};
    use std::time::Instant;

    #[test]
    fn threads_are_capped_by_the_cpu() {
        // spec: speech R1
        assert_eq!(threads(4, 2), 2);
        assert_eq!(threads(4, 16), 4);
        assert_eq!(threads(4, 4), 4);
    }

    #[test]
    fn missing_model_is_model_missing() {
        // spec: speech R6
        let dir = std::env::temp_dir().join(format!("delia-speech-{}-empty", std::process::id()));
        std::fs::create_dir_all(&dir).unwrap();
        let result = Recognizer::load(&dir, EngineKind::Parakeet);
        std::fs::remove_dir_all(&dir).unwrap();
        match result {
            Err(SpeechError::ModelMissing(set)) => assert_eq!(set, "parakeet-tdt-0.6b-v3-int8"),
            Err(e) => panic!("{e:?}"),
            Ok(_) => panic!("loaded from an empty folder"),
        }
    }

    #[test]
    fn the_engine_files_are_in_the_model_manifest() {
        for kind in [EngineKind::Parakeet, EngineKind::GigaAm] {
            let mut listed: Vec<&str> = delia_net::set_files(kind.set())
                .iter()
                .map(|f| f.file())
                .collect();
            listed.sort_unstable();
            let mut files = kind.files();
            files.sort_unstable();
            assert_eq!(
                files.to_vec(),
                listed,
                "the recognizer's files are the set's files in models.json"
            );
        }
        assert_eq!(EngineKind::Parakeet.max_chunk_seconds(), 28.0);
        assert_eq!(EngineKind::GigaAm.max_chunk_seconds(), 20.0);
    }

    // spec: speech R8
    #[test]
    fn language_picks_the_engine() {
        assert_eq!(
            EngineKind::for_language(Language::Auto),
            EngineKind::Parakeet
        );
        assert_eq!(
            EngineKind::for_language(Language::Russian),
            EngineKind::GigaAm
        );
        assert_eq!(EngineKind::GigaAm.set(), "gigaam-v3-e2e-rnnt");
    }

    // spec: speech R6
    #[test]
    fn missing_gigaam_is_model_missing() {
        let dir =
            std::env::temp_dir().join(format!("delia-speech-{}-gigaam-empty", std::process::id()));
        std::fs::create_dir_all(&dir).unwrap();
        let result = Recognizer::load(&dir, EngineKind::GigaAm);
        std::fs::remove_dir_all(&dir).unwrap();
        match result {
            Err(SpeechError::ModelMissing(set)) => assert_eq!(set, "gigaam-v3-e2e-rnnt"),
            Err(e) => panic!("{e:?}"),
            Ok(_) => panic!("loaded from an empty folder"),
        }
    }

    /// Parakeet on the 47 s English reference, from the models folder setup filled.
    #[test]
    #[ignore = "hardware: loads the Parakeet model from the models folder and transcribes the 47 s English reference on the CPU; DELIA_HW_TESTS=1"]
    fn parakeet_reads_the_reference() {
        // spec: speech R7
        assert!(
            std::env::var("DELIA_HW_TESTS").as_deref() == Ok("1"),
            "parakeet_reads_the_reference loads the 670 MB Parakeet model: set DELIA_HW_TESTS=1 to run it"
        );
        let models = std::env::var_os("DELIA_MODELS_DIR")
            .map(PathBuf::from)
            .unwrap_or_else(|| {
                delia_store::DataDir::system()
                    .expect("the data folder")
                    .root()
                    .join("models")
            });
        let kind = EngineKind::Parakeet;
        assert!(
            delia_net::set_installed(&models, kind.set()),
            "{} is not installed in {}: run Delia's setup first",
            kind.set(),
            models.display()
        );
        let fixtures = Path::new(concat!(
            env!("CARGO_MANIFEST_DIR"),
            "/../../../../shared/fixtures/speech"
        ));
        let samples = delia_audio::read_wav(&fixtures.join("librispeech-6930-75918.wav")).unwrap();
        let reference = normalized_words(
            &std::fs::read_to_string(fixtures.join("librispeech-6930-75918.txt")).unwrap(),
        );

        let started = Instant::now();
        let rec = Recognizer::load(&models, kind).unwrap_or_else(|e| panic!("{e:?}"));
        let loaded = started.elapsed();
        let words = transcribe(&rec, &samples, kind).expect("every chunk decodes");
        let decoded = started.elapsed() - loaded;

        let text = words
            .iter()
            .map(|w| w.text.as_str())
            .collect::<Vec<_>>()
            .join(" ");
        let errors = word_distance(&reference, &normalized_words(&text));
        let wer = errors as f64 / reference.len() as f64;
        println!("{text}");
        println!(
            "{} words, {errors} errors against {} reference words: WER {:.2} %",
            words.len(),
            reference.len(),
            wer * 100.0
        );
        println!(
            "load {:.2} s, transcribe {:.2} s for {:.2} s of audio",
            loaded.as_secs_f64(),
            decoded.as_secs_f64(),
            crate::seconds(samples.len())
        );
        assert!(wer <= 0.06, "WER {:.2} % is over 6 %", wer * 100.0);
    }

    /// GigaAM on the 40 s Russian reference, from the models folder setup filled.
    #[test]
    #[ignore = "hardware: loads the GigaAM model from the models folder and transcribes the 40 s Russian reference on the CPU; DELIA_HW_TESTS=1"]
    fn gigaam_reads_the_russian_reference() {
        // spec: speech R9
        assert!(
            std::env::var("DELIA_HW_TESTS").as_deref() == Ok("1"),
            "gigaam_reads_the_russian_reference loads the 230 MB GigaAM model: set DELIA_HW_TESTS=1 to run it"
        );
        let models = std::env::var_os("DELIA_MODELS_DIR")
            .map(PathBuf::from)
            .unwrap_or_else(|| {
                delia_store::DataDir::system()
                    .expect("the data folder")
                    .root()
                    .join("models")
            });
        let kind = EngineKind::GigaAm;
        assert!(
            delia_net::set_installed(&models, kind.set()),
            "{} is not installed in {}: run Delia's setup first",
            kind.set(),
            models.display()
        );
        let fixtures = Path::new(concat!(
            env!("CARGO_MANIFEST_DIR"),
            "/../../../../shared/fixtures/speech"
        ));
        let samples = delia_audio::read_wav(&fixtures.join("fleurs-ru.wav")).unwrap();
        let reference =
            normalized_words(&std::fs::read_to_string(fixtures.join("fleurs-ru.txt")).unwrap());

        let started = Instant::now();
        let rec = Recognizer::load(&models, kind).unwrap_or_else(|e| panic!("{e:?}"));
        let loaded = started.elapsed();
        let words = transcribe(&rec, &samples, kind).expect("every chunk decodes");
        let text = words
            .iter()
            .map(|w| w.text.as_str())
            .collect::<Vec<_>>()
            .join(" ");
        let errors = word_distance(&reference, &normalized_words(&text));
        let wer = errors as f64 / reference.len() as f64;
        println!("{text}");
        println!(
            "{} words, {errors} errors against {} reference words: WER {:.2} %",
            words.len(),
            reference.len(),
            wer * 100.0
        );
        println!(
            "load {:.2} s, transcribe {:.2} s for {:.2} s of audio",
            loaded.as_secs_f64(),
            (started.elapsed() - loaded).as_secs_f64(),
            crate::seconds(samples.len())
        );
        assert!(errors <= 7, "WER {:.2} % is over 12 %", wer * 100.0);
    }

    /// The speech fixtures of `shared/fixtures/speech`.
    fn fixture(name: &str) -> PathBuf {
        Path::new(concat!(
            env!("CARGO_MANIFEST_DIR"),
            "/../../../../shared/fixtures/speech"
        ))
        .join(name)
    }

    /// The engine for the hardware test `test`, which runs only with DELIA_HW_TESTS=1, loaded from the models folder
    /// setup filled: `DELIA_MODELS_DIR`, else `models` in the data folder.
    fn hardware_recognizer(test: &str, kind: EngineKind) -> Recognizer {
        assert!(
            std::env::var("DELIA_HW_TESTS").as_deref() == Ok("1"),
            "{test} loads the {} model: set DELIA_HW_TESTS=1 to run it",
            kind.set()
        );
        let models = std::env::var_os("DELIA_MODELS_DIR")
            .map(PathBuf::from)
            .unwrap_or_else(|| {
                delia_store::DataDir::system()
                    .expect("the data folder")
                    .root()
                    .join("models")
            });
        assert!(
            delia_net::set_installed(&models, kind.set()),
            "{} is not installed in {}: run Delia's setup first",
            kind.set(),
            models.display()
        );
        Recognizer::load(&models, kind).unwrap_or_else(|e| panic!("{e:?}"))
    }

    /// Parakeet on the 38 s Spanish reference, from the models folder setup filled.
    #[test]
    #[ignore = "hardware: loads the Parakeet model from the models folder and transcribes the 38 s Spanish reference on the CPU; DELIA_HW_TESTS=1"]
    fn parakeet_reads_the_spanish_reference() {
        // spec: speech R10
        let rec = hardware_recognizer("parakeet_reads_the_spanish_reference", EngineKind::Parakeet);
        let reference =
            normalized_words(&std::fs::read_to_string(fixture("fleurs-es.txt")).unwrap());
        assert!(
            reference.len() == 52 && reference[0] == "esto" && reference[51] == "m",
            "the Spanish reference as built"
        );
        let samples = delia_audio::read_wav(&fixture("fleurs-es.wav")).unwrap();
        let words = transcribe(&rec, &samples, EngineKind::Parakeet).expect("every chunk decodes");
        let text = words
            .iter()
            .map(|w| w.text.as_str())
            .collect::<Vec<_>>()
            .join(" ");
        let errors = word_distance(&reference, &normalized_words(&text));
        let wer = errors as f64 / reference.len() as f64;
        println!("{text}");
        println!(
            "{} words, {errors} errors against {} reference words: WER {:.2} %",
            words.len(),
            reference.len(),
            wer * 100.0
        );
        assert!(wer <= 0.10, "WER {:.2} % is over 10 %", wer * 100.0);
    }
}
