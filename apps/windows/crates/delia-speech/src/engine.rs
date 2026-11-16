// Spec: docs/specs/speech.md
// Ported from Coucou windows/src-tauri/src/speech/mod.rs (77cca6f). MIT License, Copyright (c) 2026 Louis Raillé.
//! The speech engines and the recognizer: Parakeet through sherpa-onnx on the CPU (R1, R6), and a recording
//! transcribed chunk by chunk (R3, R4, R5).

use crate::chunks::padded;
use crate::{SAMPLE_RATE, config, model_set, plan_chunks, samples, seconds, words_from_tokens};
use delia_core::transcript::TimedWord;
use sherpa_onnx::{OfflineRecognizer, OfflineRecognizerConfig, OfflineTransducerModelConfig};
use std::path::Path;

/// The files of the set, as sherpa-onnx's `nemo_transducer` takes them: encoder, decoder, joiner, tokens.
const FILES: [&str; 4] = [
    "encoder.int8.onnx",
    "decoder.int8.onnx",
    "joiner.int8.onnx",
    "tokens.txt",
];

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
}

impl Recognizer {
    /// The engine's recognizer from `models_dir/<set>/`, on the CPU (R1, R6).
    pub fn load(models_dir: &Path) -> Result<Recognizer, SpeechError> {
        let set = model_set();
        if !delia_net::set_installed(models_dir, set) {
            return Err(SpeechError::ModelMissing(set.to_string()));
        }
        Recognizer::load_dir(&models_dir.join(set))
    }

    /// The engine's recognizer from its files in `dir`, configured as `load` configures it, without the manifest
    /// check: how the speech bench measures a set that `models.json` does not pin (docs/development/hardware-tests.md).
    pub fn load_dir(dir: &Path) -> Result<Recognizer, SpeechError> {
        let path = |file: &str| Some(dir.join(file).to_string_lossy().into_owned());
        let [encoder, decoder, joiner, tokens] = FILES;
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
        Ok(Recognizer { inner })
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

/// The level of the warm-up's near-silence: not 0.0, since R3 never decodes a silent chunk.
const WARM_UP_LEVEL: f32 = 0.001;

/// R3: `decode` given `minDecodeSeconds` of near-silence once, at offset 0, right after an engine loads, so its first
/// real chunk finds it ready. A warm-up that gives no result is a load failure.
pub fn warm_up(
    decode: impl FnOnce(&[f32], f64) -> Option<Vec<TimedWord>>,
) -> Result<(), SpeechError> {
    decode(
        &vec![WARM_UP_LEVEL; samples(config().min_decode_seconds)],
        0.0,
    )
    .map(|_| ())
    .ok_or_else(|| SpeechError::LoadFailed("the first decode gave no result".into()))
}

/// Every chunk of `samples` decoded in order, the silent ones skipped (R3). None if any chunk fails: a failed chunk
/// never becomes a complete transcript.
pub fn transcribe(rec: &Recognizer, samples: &[f32]) -> Option<Vec<TimedWord>> {
    let mut words = Vec::new();
    for chunk in plan_chunks(samples) {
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
    use super::{FILES, Recognizer, SpeechError, threads, transcribe};
    use crate::{max_chunk_seconds, model_set};
    use delia_core::text::{normalized_words, word_distance};
    use delia_core::transcript::TimedWord;
    use std::path::{Path, PathBuf};
    use std::time::Instant;

    #[test]
    fn the_warm_up_decodes_near_silence_once_at_the_floor() {
        // spec: speech R3
        let mut calls = Vec::new();
        let result = super::warm_up(|chunk, offset| {
            calls.push((chunk.to_vec(), offset));
            Some(Vec::new())
        });
        assert!(result.is_ok());
        assert_eq!(calls.len(), 1);
        let (chunk, offset) = &calls[0];
        assert_eq!(*offset, 0.0);
        assert_eq!(
            chunk.len(),
            crate::samples(crate::config().min_decode_seconds)
        );
        // Near-silence, not silence: R3 never decodes a chunk of zeros.
        assert!(chunk.iter().all(|&s| s == 0.001));
    }

    #[test]
    fn a_warm_up_with_no_result_is_a_load_failure() {
        // spec: speech R3
        assert!(matches!(
            super::warm_up(|_, _| None),
            Err(SpeechError::LoadFailed(_))
        ));
    }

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
        let result = Recognizer::load(&dir);
        std::fs::remove_dir_all(&dir).unwrap();
        match result {
            Err(SpeechError::ModelMissing(set)) => assert_eq!(set, "parakeet-tdt-0.6b-v3-int8"),
            Err(e) => panic!("{e:?}"),
            Ok(_) => panic!("loaded from an empty folder"),
        }
    }

    #[test]
    fn the_engine_files_are_in_the_model_manifest() {
        let mut listed: Vec<&str> = delia_net::set_files(model_set())
            .iter()
            .map(|f| f.file())
            .collect();
        listed.sort_unstable();
        let mut files = FILES;
        files.sort_unstable();
        assert_eq!(
            files.to_vec(),
            listed,
            "the recognizer's files are the set's files in models.json"
        );
        assert_eq!(max_chunk_seconds(), 14.96);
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
        assert!(
            delia_net::set_installed(&models, model_set()),
            "{} is not installed in {}: run Delia's setup first",
            model_set(),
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
        let rec = Recognizer::load(&models).unwrap_or_else(|e| panic!("{e:?}"));
        let loaded = started.elapsed();
        let words = transcribe(&rec, &samples).expect("every chunk decodes");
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

    /// Parakeet on the 40 s Russian reference, from the models folder setup filled.
    #[test]
    #[ignore = "hardware: loads the Parakeet model from the models folder and transcribes the 40 s Russian reference on the CPU; DELIA_HW_TESTS=1"]
    fn parakeet_reads_the_russian_reference() {
        // spec: speech R9
        let rec = hardware_recognizer("parakeet_reads_the_russian_reference");
        let reference =
            normalized_words(&std::fs::read_to_string(fixture("fleurs-ru.txt")).unwrap());
        assert!(reference.len() == 60, "the Russian reference as built");
        let samples = delia_audio::read_wav(&fixture("fleurs-ru.wav")).unwrap();
        let words = transcribe(&rec, &samples).expect("every chunk decodes");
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
    fn hardware_recognizer(test: &str) -> Recognizer {
        assert!(
            std::env::var("DELIA_HW_TESTS").as_deref() == Ok("1"),
            "{test} loads the {} model: set DELIA_HW_TESTS=1 to run it",
            model_set()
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
            delia_net::set_installed(&models, model_set()),
            "{} is not installed in {}: run Delia's setup first",
            model_set(),
            models.display()
        );
        Recognizer::load(&models).unwrap_or_else(|e| panic!("{e:?}"))
    }

    /// Parakeet on the 38 s Spanish reference, from the models folder setup filled.
    #[test]
    #[ignore = "hardware: loads the Parakeet model from the models folder and transcribes the 38 s Spanish reference on the CPU; DELIA_HW_TESTS=1"]
    fn parakeet_reads_the_spanish_reference() {
        // spec: speech R10
        let rec = hardware_recognizer("parakeet_reads_the_spanish_reference");
        let reference =
            normalized_words(&std::fs::read_to_string(fixture("fleurs-es.txt")).unwrap());
        assert!(
            reference.len() == 52 && reference[0] == "esto" && reference[51] == "m",
            "the Spanish reference as built"
        );
        let samples = delia_audio::read_wav(&fixture("fleurs-es.wav")).unwrap();
        let words = transcribe(&rec, &samples).expect("every chunk decodes");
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

    /// The words normalized as R7 counts them, each with its word's start.
    fn normalized(words: &[TimedWord]) -> Vec<(String, f64)> {
        words
            .iter()
            .flat_map(|w| {
                normalized_words(&w.text)
                    .into_iter()
                    .map(move |t| (t, w.start))
            })
            .collect()
    }

    /// R11: the start offsets of the exact matches, in order, in a minimum-edit alignment of the normalized decoded
    /// words with the reference. Among alignments with the fewest edits, the one with the smallest sum of matched
    /// start offsets wins, so a repeated word is matched to its own occurrence.
    fn word_time_offsets(words: &[TimedWord], reference: &[(String, f64)]) -> Vec<f64> {
        #[derive(Clone, Copy)]
        enum Step {
            Diagonal,
            Deletion,
            Insertion,
        }
        let decoded = normalized(words);
        let (n, m) = (reference.len(), decoded.len());
        // cost[i][j]: the edits and the summed start offsets of the best alignment of reference[..i] with decoded[..j].
        let mut cost: Vec<Vec<(usize, f64)>> = (0..=n)
            .map(|i| {
                (0..=m)
                    .map(|j| (if i == 0 || j == 0 { i + j } else { 0 }, 0.0))
                    .collect()
            })
            .collect();
        let mut step = vec![vec![Step::Diagonal; m + 1]; n + 1];
        for (i, (want, at)) in reference.iter().enumerate() {
            for (j, (got, start)) in decoded.iter().enumerate() {
                let same = want == got;
                let (edits, offsets) = cost[i][j];
                let mut best = if same {
                    (edits, offsets + (start - at).abs())
                } else {
                    (edits + 1, offsets)
                };
                let mut chosen = Step::Diagonal;
                let deletion = (cost[i][j + 1].0 + 1, cost[i][j + 1].1);
                let insertion = (cost[i + 1][j].0 + 1, cost[i + 1][j].1);
                // Tuples compare the edits first and the offsets only when the edits tie.
                if deletion < best {
                    best = deletion;
                    chosen = Step::Deletion;
                }
                if insertion < best {
                    best = insertion;
                    chosen = Step::Insertion;
                }
                cost[i + 1][j + 1] = best;
                step[i + 1][j + 1] = chosen;
            }
        }
        let (mut i, mut j, mut offsets) = (n, m, Vec::new());
        while i > 0 || j > 0 {
            match (i, j) {
                (0, _) => j -= 1,
                (_, 0) => i -= 1,
                _ => match step[i][j] {
                    Step::Diagonal => {
                        if reference[i - 1].0 == decoded[j - 1].0 {
                            offsets.push((decoded[j - 1].1 - reference[i - 1].1).abs());
                        }
                        i -= 1;
                        j -= 1;
                    }
                    Step::Deletion => i -= 1,
                    Step::Insertion => j -= 1,
                },
            }
        }
        offsets.reverse();
        offsets
    }

    /// `librispeech-6930-75918.words.json`: the English reference's words with their times.
    fn word_fixture() -> Vec<TimedWord> {
        let fixture: serde_json::Value = serde_json::from_str(
            &std::fs::read_to_string(fixture("librispeech-6930-75918.words.json")).unwrap(),
        )
        .unwrap();
        let ms = |w: &serde_json::Value, key: &str| w[key].as_f64().unwrap() / 1000.0;
        fixture["words"]
            .as_array()
            .unwrap()
            .iter()
            .map(|w| TimedWord {
                text: w["text"].as_str().unwrap().to_string(),
                start: ms(w, "startMs"),
                end: ms(w, "endMs"),
            })
            .collect()
    }

    #[test]
    fn word_matching_recovers_across_insertions_and_deletions() {
        // spec: speech R11
        let word = |text: String, start: f64| TimedWord {
            text,
            start,
            end: start + 0.5,
        };
        let reference: Vec<TimedWord> = (0..10)
            .map(|k| word(format!("word{k}"), f64::from(k)))
            .collect();
        // Words 2 to 5 are missing, and four extra words stand where they were.
        let words: Vec<TimedWord> = [0, 1]
            .into_iter()
            .map(|k| word(format!("word{k}"), f64::from(k)))
            .chain((0..4).map(|k| word(format!("extra{k}"), 2.0)))
            .chain([6, 7, 8, 9].map(|k| word(format!("word{k}"), f64::from(k))))
            .collect();
        assert_eq!(word_time_offsets(&words, &normalized(&reference)), [0.0; 6]);
    }

    #[test]
    fn word_matching_keeps_the_surviving_repeated_word_at_its_reference_time() {
        // spec: speech R7 R11
        let fixture = word_fixture();
        let reference = normalized(&fixture);
        // Drop words 8 and 9 (one-based), "tents the": the "the" before them must match its own reference.
        assert_eq!([&*fixture[7].text, &*fixture[8].text], ["tents", "the"]);
        let words: Vec<TimedWord> = fixture
            .iter()
            .enumerate()
            .filter(|(k, _)| !(7..=8).contains(k))
            .map(|(_, w)| w.clone())
            .collect();
        let offsets = word_time_offsets(&words, &reference);
        assert_eq!(offsets.len(), 124);
        assert!(
            offsets.iter().all(|&o| o == 0.0),
            "every remaining word keeps its exact reference start: {offsets:?}"
        );
    }

    /// Parakeet's word times on the 47 s English reference, against the reference's aligned words.
    #[test]
    #[ignore = "hardware: loads the Parakeet model from the models folder and checks the word times of the 47 s English reference on the CPU; DELIA_HW_TESTS=1"]
    fn parakeet_times_the_words() {
        // spec: speech R11
        let rec = hardware_recognizer("parakeet_times_the_words");
        let reference = normalized(&word_fixture());
        assert!(
            reference.len() == 126 && reference[0].0 == "concord" && reference[125].0 == "france",
            "the fixture as built"
        );
        let samples = delia_audio::read_wav(&fixture("librispeech-6930-75918.wav")).unwrap();
        let words = transcribe(&rec, &samples).expect("every chunk decodes");
        let offsets = word_time_offsets(&words, &reference);
        let within = offsets.iter().filter(|&&o| o <= 0.5).count();
        let worst = offsets.iter().copied().fold(0.0, f64::max);
        println!(
            "{} of {} reference words matched, {within} within 0.5 s, worst {worst:.2} s",
            offsets.len(),
            reference.len()
        );
        let duration = crate::seconds(samples.len());
        for w in &words {
            assert!(
                w.start.is_finite()
                    && w.end.is_finite()
                    && 0.0 <= w.start
                    && w.start <= w.end
                    && w.end <= duration + 1e-9,
                "every word has finite times within the audio: {w:?}"
            );
        }
        for pair in words.windows(2) {
            assert!(
                pair[0].end <= pair[1].start + 1e-9,
                "words are in order: {:?} then {:?}",
                pair[0],
                pair[1]
            );
        }
        assert!(
            offsets.len() * 10 >= reference.len() * 9,
            "at least 90 % of the reference words are found in order"
        );
        assert_eq!(
            within,
            offsets.len(),
            "every matched word starts within 0.5 s of the reference"
        );
    }
}
