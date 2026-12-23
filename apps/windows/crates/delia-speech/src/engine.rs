// Spec: docs/specs/speech.md
// Ported from Coucou windows/src-tauri/src/speech/mod.rs (77cca6f). MIT License, Copyright (c) 2026 Louis Raillé.
//! The speech engines and the recognizer: Parakeet through sherpa-onnx on the CPU (R1, R6), from the engine's set or,
//! until it is installed, one it replaces (R12), and a recording transcribed chunk by chunk (R3, R4, R5).

use crate::chinese::{is_chinese, stretches, unsure};
use crate::chunks::padded;
use crate::{
    SAMPLE_RATE, chinese_set, config, cpu_threads, model_set, plan_chunks, replaced_sets, samples,
    seconds, words_from_tokens,
};
use delia_core::log::log;
use delia_core::transcript::TimedWord;
use sherpa_onnx::{
    OfflineRecognizer, OfflineRecognizerConfig, OfflineRecognizerResult,
    OfflineSenseVoiceModelConfig, OfflineTransducerModelConfig,
};
use std::path::{Path, PathBuf};
use std::sync::{Mutex, PoisonError, RwLock};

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
    /// R13: what reads Chinese; none for the bench and the tests of the engine's own set.
    chinese: Option<Chinese>,
}

/// R13: SenseVoice, loaded at the first stretch that needs it, so a call with no Chinese never loads it.
struct Chinese {
    models_dir: PathBuf,
    state: Mutex<ChineseState>,
}

enum ChineseState {
    NotLoaded,
    Loaded(OfflineRecognizer),
    Failed,
}

impl Chinese {
    /// What SenseVoice reads in `samples`; `None` while its set is not installed, or when it does not load, which is
    /// logged once and leaves the engine's own words.
    fn read(&self, samples: &[f32]) -> Option<OfflineRecognizerResult> {
        let mut state = self.state.lock().unwrap_or_else(PoisonError::into_inner);
        if matches!(*state, ChineseState::NotLoaded) {
            if !delia_net::set_installed(&self.models_dir, chinese_set()) {
                return None;
            }
            *state = match load_chinese(&self.models_dir.join(chinese_set())) {
                Some(loaded) => ChineseState::Loaded(loaded),
                None => {
                    log("could not load the model that reads Chinese", &[]);
                    ChineseState::Failed
                }
            };
        }
        let ChineseState::Loaded(recognizer) = &*state else {
            return None;
        };
        read(recognizer, samples)
    }
}

/// The recognizer of the set in `dir`, telling the language by itself and writing punctuation and digits.
fn load_chinese(dir: &Path) -> Option<OfflineRecognizer> {
    let path = |file: &str| Some(dir.join(file).to_string_lossy().into_owned());
    let mut cfg = OfflineRecognizerConfig::default();
    cfg.model_config.sense_voice = OfflineSenseVoiceModelConfig {
        model: path("model.int8.onnx"),
        language: Some("auto".into()),
        use_itn: true,
    };
    cfg.model_config.tokens = path("tokens.txt");
    cfg.model_config.num_threads = cpu_threads();
    cfg.model_config.provider = Some("cpu".into());
    OfflineRecognizer::create(&cfg)
}

/// One decode of 16 kHz mono audio, padded to `minDecodeSeconds` (R4). None when sherpa-onnx gives no result.
fn read(recognizer: &OfflineRecognizer, chunk: &[f32]) -> Option<OfflineRecognizerResult> {
    let stream = recognizer.create_stream();
    stream.accept_waveform(
        SAMPLE_RATE as i32,
        &padded(chunk, samples(config().min_decode_seconds)),
    );
    recognizer.decode(&stream);
    stream.get_result()
}

/// `result`'s words on the recording's timeline, its audio `len` samples from `offset` seconds (R5).
fn timed(result: &OfflineRecognizerResult, offset: f64, len: usize) -> Vec<TimedWord> {
    // The real length, not the padded one: no word ends after the audio does.
    words_from_tokens(
        &result.tokens,
        result.timestamps.as_deref().unwrap_or(&[]),
        offset,
        seconds(len),
        config().last_word_seconds,
    )
}

/// R13: the words of a chunk, `result` being the engine's: each part the engine is unsure of that `read_again` finds
/// to be Chinese has those words in place of the engine's.
fn with_chinese(
    mut result: OfflineRecognizerResult,
    chunk: &[f32],
    offset: f64,
    read_again: impl Fn(&[f32]) -> Option<OfflineRecognizerResult>,
) -> Vec<TimedWord> {
    let cfg = &config().chinese;
    let mut times = result.timestamps.take().unwrap_or_default();
    times.resize(result.tokens.len(), 0.0);
    let parts = unsure(
        chunk.len(),
        &stretches(chunk, cfg),
        &result.tokens,
        &times,
        &result.ys_log_probs,
        cfg,
    );
    let mut chinese = Vec::new();
    let mut replaced = vec![false; result.tokens.len()];
    for part in parts {
        let len = part.range.len();
        let start = offset + seconds(part.range.start);
        let Some(again) = read_again(&chunk[part.range]) else {
            continue;
        };
        if is_chinese(&again.lang, &again.text, len, cfg) {
            chinese.extend(timed(&again, start, len));
            for i in part.tokens {
                replaced[i] = true;
            }
        }
    }
    let mut left = replaced.iter();
    result.tokens.retain(|_| !left.next().expect("one each"));
    let mut left = replaced.iter();
    times.retain(|_| !left.next().expect("one each"));
    result.timestamps = Some(times);
    let mut words = timed(&result, offset, chunk.len());
    words.extend(chinese);
    words.sort_by(|a, b| a.start.total_cmp(&b.start));
    words
}

/// R12: the engine's set when it is installed, else the first installed set it replaces, else none.
fn installed_set<'a>(
    set: &'a str,
    replaced: &'a [String],
    installed: impl Fn(&str) -> bool,
) -> Option<&'a str> {
    std::iter::once(set)
        .chain(replaced.iter().map(String::as_str))
        .find(|&s| installed(s))
}

/// R12: whether notes have a set to be transcribed with, the engine's or one it replaces, by `installed`.
pub fn engine_installed(installed: impl Fn(&str) -> bool) -> bool {
    installed_set(model_set(), replaced_sets(), installed).is_some()
}

/// R12: checking and loading the set notes use share this lock, and deleting the sets the engine's set replaces takes
/// it alone, so a check never sees the engine's set not yet in place and a replaced one already gone, and a set is
/// never deleted between its choice and its load. sherpa-onnx reads the files while it loads, so a loaded set may go.
static SETS: RwLock<()> = RwLock::new(());

/// R12: the set notes are transcribed with in `models_dir`, by the manifest's sizes (models R6).
pub fn engine_set(models_dir: &Path) -> Option<&'static str> {
    let _check = SETS.read().unwrap_or_else(PoisonError::into_inner);
    installed_engine_set(models_dir)
}

/// `engine_set` for a caller that holds `SETS`.
fn installed_engine_set(models_dir: &Path) -> Option<&'static str> {
    installed_set(model_set(), replaced_sets(), |set| {
        delia_net::set_installed(models_dir, set)
    })
}

/// R12: `load` given the set notes are transcribed with, while no replaced set can be deleted.
fn with_engine_set<T>(models_dir: &Path, load: impl FnOnce(&str) -> T) -> T {
    let _load = SETS.read().unwrap_or_else(PoisonError::into_inner);
    load(installed_engine_set(models_dir).unwrap_or(model_set()))
}

/// R12: deletes the folders of the sets the engine's set replaces, once that set is installed; before, nothing.
pub fn remove_replaced_sets(models_dir: &Path) -> std::io::Result<()> {
    let _alone = SETS.write().unwrap_or_else(PoisonError::into_inner);
    if !delia_net::set_installed(models_dir, model_set()) {
        return Ok(());
    }
    for set in replaced_sets() {
        match std::fs::remove_dir_all(models_dir.join(set)) {
            Err(e) if e.kind() != std::io::ErrorKind::NotFound => return Err(e),
            _ => {}
        }
    }
    Ok(())
}

impl Recognizer {
    /// The engine's recognizer from `models_dir/<set>/`, on the CPU (R1, R6).
    pub fn load(models_dir: &Path) -> Result<Recognizer, SpeechError> {
        Recognizer::load_set(models_dir, model_set())
    }

    /// The recognizer notes are transcribed with: the engine's set or, until it is installed, one it replaces (R12).
    /// With it, what reads the Chinese in a call (R13).
    pub fn load_engine(models_dir: &Path) -> Result<Recognizer, SpeechError> {
        let engine = with_engine_set(models_dir, |set| Recognizer::load_set(models_dir, set))?;
        Ok(Recognizer {
            chinese: Some(Chinese {
                models_dir: models_dir.to_path_buf(),
                state: Mutex::new(ChineseState::NotLoaded),
            }),
            ..engine
        })
    }

    /// The recognizer of `set` from `models_dir/<set>/` (R1, R6).
    fn load_set(models_dir: &Path, set: &str) -> Result<Recognizer, SpeechError> {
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
        cfg.model_config.num_threads = cpu_threads();
        cfg.model_config.provider = Some("cpu".into());
        let inner = OfflineRecognizer::create(&cfg).ok_or_else(|| {
            SpeechError::LoadFailed(format!(
                "sherpa-onnx could not create the recognizer from {}",
                dir.display()
            ))
        })?;
        Ok(Recognizer {
            inner,
            chinese: None,
        })
    }

    /// The words of one chunk of 16 kHz mono audio that starts `offset_seconds` into the recording, padded to
    /// `minDecodeSeconds` for the model (R4) and timed on the recording (R5), its Chinese read by the model that knows it
    /// (R13). None when sherpa-onnx gives no result.
    pub fn decode(&self, chunk: &[f32], offset_seconds: f64) -> Option<Vec<TimedWord>> {
        let result = read(&self.inner, chunk)?;
        Some(match &self.chinese {
            Some(chinese) => with_chinese(result, chunk, offset_seconds, |part| chinese.read(part)),
            None => timed(&result, offset_seconds, chunk.len()),
        })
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
    use super::{
        FILES, Recognizer, SETS, SpeechError, engine_set, installed_set, remove_replaced_sets,
        threads, transcribe, with_chinese, with_engine_set,
    };
    use crate::{chinese_set, max_chunk_seconds, model_set, replaced_sets, samples};
    use delia_core::text::{normalized_words, word_distance};
    use delia_core::transcript::TimedWord;
    use sherpa_onnx::OfflineRecognizerResult;
    use std::cell::RefCell;
    use std::path::{Path, PathBuf};
    use std::time::Instant;

    fn result(
        lang: &str,
        tokens: &[&str],
        times: &[f32],
        log_prob: f32,
    ) -> OfflineRecognizerResult {
        OfflineRecognizerResult {
            text: tokens.concat(),
            tokens: tokens.iter().map(|t| t.to_string()).collect(),
            timestamps: Some(times.to_vec()),
            durations: None,
            lang: lang.into(),
            lang_probs: Vec::new(),
            ys_log_probs: vec![log_prob; tokens.len()],
        }
    }

    // spec: speech R13
    #[test]
    fn the_chinese_of_a_chunk_takes_the_place_of_the_engines_words() {
        // A second of sound, a second of silence, and a second of sound again, 10 s into the recording.
        let mut chunk = vec![0.0f32; samples(3.0)];
        for (i, s) in chunk.iter_mut().enumerate() {
            if i < samples(1.0) || i >= samples(2.0) {
                *s = if i % 2 == 0 { 0.3 } else { -0.3 };
            }
        }
        let engine = || {
            let mut heard = result("", &[" So", " dja", "ka"], &[0.2, 2.1, 2.5], 0.0);
            heard.ys_log_probs = vec![-0.01, -1.0, -1.0];
            heard
        };
        let texts = |words: &[TimedWord]| {
            words
                .iter()
                .map(|w| (w.text.clone(), (w.start * 10.0).round() / 10.0))
                .collect::<Vec<_>>()
        };
        let asked = RefCell::new(Vec::new());
        let words = with_chinese(engine(), &chunk, 10.0, |part| {
            asked.borrow_mut().push(part.len());
            Some(result("<|zh|>", &["你", "好", "吗"], &[0.1, 0.3, 0.5], 0.0))
        });
        assert_eq!(
            texts(&words),
            [
                ("So".to_string(), 10.2),
                ("你".to_string(), 12.0),
                ("好".to_string(), 12.2),
                ("吗".to_string(), 12.4)
            ]
        );
        assert_eq!(
            *asked.borrow(),
            [samples(1.1)],
            "only the unsure part, once"
        );

        let own = [("So".to_string(), 10.2), ("djaka".to_string(), 12.1)];
        let kept = with_chinese(engine(), &chunk, 10.0, |_| {
            Some(result("<|ja|>", &["は", "い"], &[0.1, 0.3], 0.0))
        });
        assert_eq!(texts(&kept), own, "another language changes nothing");
        let kept = with_chinese(engine(), &chunk, 10.0, |_| None);
        assert_eq!(texts(&kept), own, "the set is not installed yet");
    }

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
            Err(SpeechError::ModelMissing(set)) => assert_eq!(set, "parakeet-tdt-0.6b-ultra-int8"),
            Err(e) => panic!("{e:?}"),
            Ok(_) => panic!("loaded from an empty folder"),
        }
    }

    #[test]
    fn the_engine_set_is_its_own_once_installed_else_one_it_replaces() {
        // spec: speech R12
        let replaced = ["old".to_string(), "older".to_string()];
        assert_eq!(installed_set("new", &replaced, |_| true), Some("new"));
        assert_eq!(installed_set("new", &replaced, |s| s != "new"), Some("old"));
        assert_eq!(
            installed_set("new", &replaced, |s| s == "older"),
            Some("older")
        );
        assert_eq!(installed_set("new", &replaced, |_| false), None);
        assert_eq!(installed_set("new", &[], |s| s != "new"), None);
    }

    #[test]
    fn the_sets_the_engine_replaces_are_in_the_model_manifest() {
        // spec: speech R12, models R6: a replaced set is found installed by its manifest sizes.
        assert_eq!(replaced_sets(), ["parakeet-tdt-0.6b-v3-int8"]);
        for set in replaced_sets() {
            assert_ne!(set, model_set());
            let mut listed: Vec<&str> =
                delia_net::set_files(set).iter().map(|f| f.file()).collect();
            listed.sort_unstable();
            let mut files = FILES;
            files.sort_unstable();
            assert_eq!(files.to_vec(), listed, "{set}");
        }
    }

    /// Each file of `set` in `models`, of its manifest size; `set_len` only reserves the size, so it writes nothing.
    fn fake_set(models: &Path, set: &str) {
        std::fs::create_dir_all(models.join(set)).unwrap();
        for f in delia_net::set_files(set) {
            std::fs::File::create(models.join(set).join(f.file()))
                .unwrap()
                .set_len(f.size)
                .unwrap();
        }
    }

    #[test]
    fn a_replaced_set_transcribes_until_the_engines_own_is_installed_and_then_goes() {
        // spec: speech R12
        let models =
            std::env::temp_dir().join(format!("delia-speech-{}-replaced", std::process::id()));
        let _ = std::fs::remove_dir_all(&models);
        let old = replaced_sets()
            .first()
            .expect("speech.json names a set the engine replaces");
        assert_eq!(engine_set(&models), None);
        remove_replaced_sets(&models).expect("nothing to delete is no error");

        fake_set(&models, old);
        assert_eq!(engine_set(&models), Some(old.as_str()));
        remove_replaced_sets(&models).unwrap();
        assert!(
            models.join(old).is_dir(),
            "kept while the engine's own set is not installed"
        );

        fake_set(&models, model_set());
        assert_eq!(engine_set(&models), Some(model_set()));
        remove_replaced_sets(&models).unwrap();
        assert!(!models.join(old).exists(), "deleted once it is");
        assert_eq!(engine_set(&models), Some(model_set()));
        remove_replaced_sets(&models).expect("deleting again is no error");
        std::fs::remove_dir_all(&models).unwrap();
    }

    #[test]
    fn a_set_chosen_for_a_load_is_deleted_only_after_the_load() {
        // spec: speech R12: the engine's set lands while a run loads the one it replaces.
        let models =
            std::env::temp_dir().join(format!("delia-speech-{}-loading", std::process::id()));
        let _ = std::fs::remove_dir_all(&models);
        let old = replaced_sets()
            .first()
            .expect("speech.json names a set the engine replaces");
        fake_set(&models, old);
        let (inside, loading) = std::sync::mpsc::channel();
        let (release, released) = std::sync::mpsc::channel::<()>();
        let load = {
            let models = models.clone();
            std::thread::spawn(move || {
                with_engine_set(&models, |set| {
                    inside.send(set.to_string()).unwrap();
                    released.recv().unwrap();
                    models.join(set).is_dir()
                })
            })
        };
        assert_eq!(loading.recv().unwrap(), *old);
        fake_set(&models, model_set());
        let (removed, removal) = std::sync::mpsc::channel();
        let remove = {
            let models = models.clone();
            std::thread::spawn(move || removed.send(remove_replaced_sets(&models)).unwrap())
        };
        assert!(
            removal
                .recv_timeout(std::time::Duration::from_millis(300))
                .is_err(),
            "the deletion waits for the load"
        );
        release.send(()).unwrap();
        assert!(
            load.join().unwrap(),
            "the chosen set was there for its whole load"
        );
        removal.recv().unwrap().unwrap();
        remove.join().unwrap();
        assert!(!models.join(old).exists(), "and is deleted after it");
        std::fs::remove_dir_all(&models).unwrap();
    }

    #[test]
    fn the_set_notes_use_is_checked_between_deletions_never_during_one() {
        // spec: speech R12: a check never sees the engine's set not yet in place and the replaced one already gone.
        let models =
            std::env::temp_dir().join(format!("delia-speech-{}-checked", std::process::id()));
        let _ = std::fs::remove_dir_all(&models);
        let old = replaced_sets()
            .first()
            .expect("speech.json names a set the engine replaces");
        fake_set(&models, old);
        let deleting = SETS.write().unwrap();
        let (sent, checked) = std::sync::mpsc::channel();
        let check = {
            let models = models.clone();
            std::thread::spawn(move || sent.send(engine_set(&models).map(str::to_string)).unwrap())
        };
        assert!(
            checked
                .recv_timeout(std::time::Duration::from_millis(300))
                .is_err(),
            "the check waits for the deletion"
        );
        drop(deleting);
        assert_eq!(checked.recv().unwrap().as_deref(), Some(old.as_str()));
        check.join().unwrap();
        std::fs::remove_dir_all(&models).unwrap();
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
        let models = crate::hardware_models();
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
        let models = crate::hardware_models();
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

    /// A call of the English reference and then the Mandarin one, from the models folder setup filled.
    #[test]
    #[ignore = "hardware: loads the Parakeet and SenseVoice models from the models folder and transcribes 81 s of English and Mandarin on the CPU; DELIA_HW_TESTS=1"]
    fn the_chinese_in_a_call_is_read() {
        // spec: speech R13
        drop(hardware_recognizer("the_chinese_in_a_call_is_read"));
        let models = crate::hardware_models();
        assert!(
            delia_net::set_installed(&models, chinese_set()),
            "{} is not installed in {}",
            chinese_set(),
            models.display()
        );
        let rec = Recognizer::load_engine(&models).unwrap_or_else(|e| panic!("{e:?}"));
        let mut audio = delia_audio::read_wav(&fixture("librispeech-6930-75918.wav")).unwrap();
        let turn = crate::seconds(audio.len());
        audio.extend(delia_audio::read_wav(&fixture("fleurs-zh.wav")).unwrap());
        let started = Instant::now();
        let words = transcribe(&rec, &audio).expect("every chunk decodes");
        println!("transcribe {:.2} s", started.elapsed().as_secs_f64());
        for (name, allowed, said) in [
            (
                "librispeech-6930-75918.txt",
                0.06,
                words.iter().filter(|w| w.start < turn).collect::<Vec<_>>(),
            ),
            (
                "fleurs-zh.txt",
                0.10,
                words.iter().filter(|w| w.start >= turn).collect(),
            ),
        ] {
            let reference = normalized_words(&std::fs::read_to_string(fixture(name)).unwrap());
            let text = said
                .iter()
                .map(|w| w.text.as_str())
                .collect::<Vec<_>>()
                .join(" ");
            println!("{text}");
            let share =
                word_distance(&reference, &normalized_words(&text)) as f64 / reference.len() as f64;
            println!(
                "{name}: {:.2} % of {} wrong",
                share * 100.0,
                reference.len()
            );
            assert!(share <= allowed, "{name}: {:.2} %", share * 100.0);
        }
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
