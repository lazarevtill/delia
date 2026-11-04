// Spec: docs/specs/voice-prints.md
// Spec: docs/specs/recording.md
// Ported from Coucou windows/src-tauri/src/speech/mod.rs (77cca6f). MIT License, Copyright (c) 2026 Louis Raillé.
//! The voices of a recording: sherpa-onnx's diarizer, pyannote's segmentation with the CAM++ embedding, splits it into
//! turns, and one embedding extractor gives each long-enough turn its voice print (voice-prints R1).

use crate::engine::threads;
use crate::{SAMPLE_RATE, config, samples};
use delia_core::note::SourceKind;
use delia_core::transcript::Turn;
use delia_core::voice::{FragmentParams, linking_parts, merging_fragments, print_of, print_span};
use sherpa_onnx::{
    OfflineSpeakerDiarization, OfflineSpeakerDiarizationConfig, SpeakerEmbeddingExtractor,
    SpeakerEmbeddingExtractorConfig,
};
use std::io;
use std::path::{Path, PathBuf};

const SEGMENTATION: &str = "segmentation.int8.onnx";
const EMBEDDING: &str = "embedding.onnx";

/// The diarizer's model set in `shared/config/models.json`.
pub fn diarizer_set() -> &'static str {
    &config().diarizer.set
}

/// Whether the diarizer's model set is installed (models R6).
pub fn diarizer_installed(models_dir: &Path) -> bool {
    delia_net::set_installed(models_dir, diarizer_set())
}

/// The sha256 of the embedding model, stored with each print (voice-prints R4).
pub fn embedding_model() -> &'static str {
    delia_net::set_files(diarizer_set())
        .iter()
        .find(|file| file.file() == EMBEDDING)
        .map(|file| file.sha256.as_str())
        .expect("models.json lists the diarizer's embedding")
}

/// R2: the fragment merge's settings.
pub fn fragment_params() -> FragmentParams {
    let d = &config().diarizer;
    FragmentParams {
        longest_s: d.fragment_longest_seconds,
        total_s: d.fragment_total_seconds,
        share: d.fragment_share,
    }
}

/// Recording R33: the source whose voices are told apart, from the (words, seconds) of the computer's sound and of
/// the microphone: the computer's sound with at least `callWords` words, else the microphone with at least
/// `roomWords`; none when neither has enough or that source is longer than `maxSeconds`.
pub fn voices_source(system: (usize, f64), microphone: (usize, f64)) -> Option<SourceKind> {
    let d = &config().diarizer;
    let (source, (_, seconds)) = if system.0 >= d.call_words {
        (SourceKind::System, system)
    } else if microphone.0 >= d.room_words {
        (SourceKind::Microphone, microphone)
    } else {
        return None;
    };
    (seconds <= d.max_seconds).then_some(source)
}

/// Voice-prints R6: how alike, as a cosine, two voices of different parts must be to be one person.
// shortcut: 0.5 sits in the gap measured on clean read speech by diarizer_joins_the_same_voice_across_parts (the same
// reader across parts at 0.853 or more, different speakers at 0.210 or less); recalibrate on real calls.
pub fn link_similarity() -> f64 {
    config().diarizer.link_similarity
}

/// Why a source could not be diarized in parts: its audio could not be read, or the diarizer failed on a part.
#[derive(Debug)]
pub enum PartsError {
    Read(io::Error),
    Diarize(String),
}

/// Recording R33: the turns of a source of `total` samples that `read(offset, len)` gives, diarized by `diarize` one
/// part of at most `part` samples at a time, so memory stays the same however long the source. A source that fits
/// one part is diarized whole and its turns merged (voice-prints R2), as without parts. A longer one is cut where
/// speech R2 cuts a chunk: in the middle of the quietest `cut.quietWindowSeconds` window of each part's last
/// `cut.searchSeconds`, which is read on its own; each part's turns move to the source's timeline and are merged, and
/// the parts are joined into persons by voice print (voice-prints R6) at `link_similarity`. `progress` hears where
/// each part starts.
pub fn diarize_in_parts(
    total: usize,
    part: usize,
    link_similarity: f64,
    mut read: impl FnMut(usize, usize) -> io::Result<Vec<f32>>,
    mut diarize: impl FnMut(&[f32]) -> Result<Vec<Turn>, String>,
    mut progress: impl FnMut(usize),
) -> Result<Vec<Turn>, PartsError> {
    let mut read_exact = |offset: usize, len: usize| match read(offset, len) {
        Ok(audio) if audio.len() == len => Ok(audio),
        Ok(_) => Err(PartsError::Read(io::ErrorKind::UnexpectedEof.into())),
        Err(e) => Err(PartsError::Read(e)),
    };
    let cut = &config().cut;
    let part = part.max(1);
    let (window, search) = (
        samples(cut.quiet_window_seconds),
        samples(cut.search_seconds).min(part),
    );
    let mut parts = Vec::new();
    let mut start = 0;
    while total - start > part {
        let tail = read_exact(start + part - search, search)?;
        let len = part - search + delia_core::cut::quietest(&tail, window, search);
        parts.push((start, len));
        start += len;
    }
    parts.push((start, total - start));
    let mut found = Vec::with_capacity(parts.len());
    for (offset, len) in parts {
        progress(offset);
        let audio = read_exact(offset, len)?;
        let mut turns = diarize(&audio).map_err(PartsError::Diarize)?;
        drop(audio);
        let shift = offset as f64 / f64::from(SAMPLE_RATE);
        for turn in &mut turns {
            turn.start += shift;
            turn.end += shift;
        }
        found.push(merging_fragments(turns, &fragment_params()));
    }
    Ok(match found.len() {
        1 => found.pop().unwrap_or_default(),
        _ => linking_parts(found, link_similarity),
    })
}

fn model(models_dir: &Path, file: &str) -> PathBuf {
    models_dir.join(diarizer_set()).join(file)
}

fn cpu_threads() -> i32 {
    threads(
        config().threads,
        std::thread::available_parallelism().map_or(1, |n| n.get()),
    )
}

/// The turns of 16 kHz mono `samples`, sorted by start, with no prints; none for a recording under `minSeconds`.
pub fn diarize(models_dir: &Path, samples_16k: &[f32]) -> Result<Vec<Turn>, String> {
    if samples_16k.len() < samples(config().diarizer.min_seconds) {
        return Ok(Vec::new());
    }
    if !diarizer_installed(models_dir) {
        return Err(format!("the model set {} is not installed", diarizer_set()));
    }
    let mut cfg = OfflineSpeakerDiarizationConfig::default();
    cfg.segmentation.pyannote.model = Some(
        model(models_dir, SEGMENTATION)
            .to_string_lossy()
            .into_owned(),
    );
    cfg.segmentation.num_threads = cpu_threads();
    cfg.embedding.model = Some(model(models_dir, EMBEDDING).to_string_lossy().into_owned());
    cfg.embedding.num_threads = cpu_threads();
    cfg.clustering.num_clusters = -1;
    // shortcut: clusterDistance 0.6 is the smallest value that keeps the two readers of two-voices.wav apart (0.5 split one
    // reader in two; 0.6 to 0.8 gave two voices, 94.9 % right). Clean read speech put the error-minimizing similarity at
    // 0.47–0.51 (hw-tests B4) and Coucou's 0.7 let 23 % of different-speaker pairs through; recalibrate on real calls.
    cfg.clustering.threshold = config().diarizer.cluster_distance;
    let diarizer = OfflineSpeakerDiarization::create(&cfg)
        .ok_or_else(|| "sherpa-onnx could not create the diarizer".to_string())?;
    let result = diarizer
        .process(samples_16k)
        .ok_or_else(|| "the diarizer gave no result".to_string())?;
    Ok(result
        .sort_by_start_time()
        .into_iter()
        .map(|segment| Turn {
            speaker: segment.speaker.to_string(),
            start: f64::from(segment.start),
            end: f64::from(segment.end),
            print: None,
        })
        .collect())
}

/// Voice-prints R1: each turn gets the print of its `print_span`, from one extractor for the whole recording, dropped
/// before returning.
pub fn turn_prints(
    models_dir: &Path,
    samples_16k: &[f32],
    turns: &mut [Turn],
) -> Result<(), String> {
    let d = &config().diarizer;
    let cfg = SpeakerEmbeddingExtractorConfig {
        model: Some(model(models_dir, EMBEDDING).to_string_lossy().into_owned()),
        num_threads: cpu_threads(),
        ..Default::default()
    };
    let extractor = SpeakerEmbeddingExtractor::create(&cfg).ok_or_else(|| {
        "sherpa-onnx could not create the speaker embedding extractor".to_string()
    })?;
    for turn in turns.iter_mut() {
        let Some((from, to)) = print_span(turn, d.min_print_seconds, d.print_max_seconds) else {
            continue;
        };
        let start = samples(from).min(samples_16k.len());
        let end = samples(to).min(samples_16k.len());
        let Some(stream) = extractor.create_stream() else {
            return Err("sherpa-onnx could not create an embedding stream".into());
        };
        stream.accept_waveform(SAMPLE_RATE as i32, &samples_16k[start..end]);
        stream.input_finished();
        if !extractor.is_ready(&stream) {
            continue; // too little audio for the model: the turn keeps no print, as a short one
        }
        let embedding = extractor
            .compute(&stream)
            .ok_or_else(|| "the speaker embedding extractor gave no result".to_string())?;
        turn.print = print_of(&embedding);
    }
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::{
        PartsError, diarize, diarize_in_parts, diarizer_installed, diarizer_set, fragment_params,
        link_similarity, turn_prints, voices_source,
    };
    use crate::config;
    use delia_core::note::SourceKind;
    use delia_core::transcript::Turn;
    use delia_core::voice::{centroid, merging_fragments};
    use std::path::{Path, PathBuf};

    const RATE: usize = 16_000;

    /// `seconds` of speech at 0.5, silent over each of `dips` (start, end) in seconds.
    fn speech(seconds: f64, dips: &[(f64, f64)]) -> Vec<f32> {
        let mut out = vec![0.5f32; (seconds * RATE as f64) as usize];
        for (from, to) in dips {
            out[(from * RATE as f64) as usize..(to * RATE as f64) as usize].fill(0.0);
        }
        out
    }

    /// One turn of voice A over the whole part, printed `[1, 0]`.
    fn one_voice(part: &[f32]) -> Result<Vec<Turn>, String> {
        Ok(vec![Turn {
            speaker: "A".into(),
            start: 0.0,
            end: part.len() as f64 / RATE as f64,
            print: Some(vec![1.0, 0.0]),
        }])
    }

    // spec: recording R33
    #[test]
    fn a_source_that_fits_one_part_is_diarized_whole_as_before() {
        let audio = speech(25.0, &[]);
        let (mut reads, mut calls, mut starts) = (Vec::new(), Vec::new(), Vec::new());
        let turns = diarize_in_parts(
            audio.len(),
            30 * RATE,
            0.5,
            |offset, len| {
                reads.push((offset, len));
                Ok(audio[offset..offset + len].to_vec())
            },
            |part| {
                calls.push(part.len());
                one_voice(part)
            },
            |start| starts.push(start),
        )
        .unwrap();
        assert_eq!(reads, [(0, 25 * RATE)]);
        assert_eq!((calls, starts), (vec![25 * RATE], vec![0]));
        let names: Vec<&str> = turns.iter().map(|t| t.speaker.as_str()).collect();
        assert_eq!(names, ["A"], "the diarizer's own names, as without parts");
    }

    // spec: recording R33 voice-prints R6
    #[test]
    fn a_long_source_is_diarized_part_by_part_cut_at_its_quiet_points() {
        // Parts of at most 10 s; each is cut in the middle of the quietest 0.1 s of its last 8 s (speech R2's cut).
        let audio = speech(25.0, &[(7.0, 7.2), (14.0, 14.2), (20.0, 20.2)]);
        let (mut calls, mut starts) = (Vec::new(), Vec::new());
        let mut reads = 0;
        let turns = diarize_in_parts(
            audio.len(),
            10 * RATE,
            0.5,
            |offset, len| {
                reads += len;
                Ok(audio[offset..offset + len].to_vec())
            },
            |part| {
                calls.push(part.len());
                one_voice(part)
            },
            |start| starts.push(start),
        )
        .unwrap();
        let at = |s: f64| (s * RATE as f64).round() as usize;
        assert_eq!(starts, [0, at(7.05), at(14.05), at(20.05)]);
        assert_eq!(
            calls,
            [at(7.05), at(7.0), at(6.0), at(25.0) - at(20.05)],
            "one part at a time"
        );
        assert!(
            reads < audio.len() + 3 * at(8.0) + 1,
            "the plan reads only each part's last 8 s"
        );
        let found: Vec<(&str, f64)> = turns
            .iter()
            .map(|t| (t.speaker.as_str(), t.start))
            .collect();
        let expected = [("0:A", 0.0), ("0:A", 7.05), ("0:A", 14.05), ("0:A", 20.05)];
        assert_eq!(found.len(), expected.len());
        for ((name, start), (want_name, want_start)) in found.iter().zip(expected) {
            assert_eq!(
                *name, want_name,
                "the same voice in every part is one person"
            );
            assert!(
                (start - want_start).abs() < 1e-9,
                "{start} on the source's timeline"
            );
        }

        let failed = diarize_in_parts(
            audio.len(),
            10 * RATE,
            0.5,
            |_, _| Ok(Vec::new()),
            one_voice,
            |_| {},
        );
        assert!(
            matches!(failed, Err(PartsError::Read(_))),
            "a short read is an error"
        );
        let failed = diarize_in_parts(
            audio.len(),
            10 * RATE,
            0.5,
            |offset, len| Ok(audio[offset..offset + len].to_vec()),
            |_| Err("no".to_string()),
            |_| {},
        );
        assert!(matches!(failed, Err(PartsError::Diarize(reason)) if reason == "no"));
    }

    // spec: recording R33
    #[test]
    fn the_voices_come_from_a_call_then_a_room_and_never_from_a_source_too_long() {
        let d = &config().diarizer;
        let (call, room, max) = (d.call_words, d.room_words, d.max_seconds);
        let few = (1, 60.0);
        assert_eq!(
            voices_source((call, 60.0), (room, 60.0)),
            Some(SourceKind::System)
        );
        assert_eq!(
            voices_source((call - 1, 60.0), (room, 60.0)),
            Some(SourceKind::Microphone)
        );
        assert_eq!(voices_source((call - 1, 60.0), (room - 1, 60.0)), None);
        assert_eq!(voices_source((call, max), few), Some(SourceKind::System));
        assert_eq!(
            voices_source((call, max + 0.1), (room, 60.0)),
            None,
            "a long call is not diarized, nor its microphone"
        );
        assert_eq!(
            voices_source(few, (room, max)),
            Some(SourceKind::Microphone)
        );
        assert_eq!(voices_source(few, (room, max + 0.1)), None);
    }

    /// The two-voice reference: four LibriSpeech utterances of two readers, in turn.
    #[test]
    #[ignore = "hardware: loads the diarizer from the models folder and tells apart the two voices of the 53 s reference on the CPU; DELIA_HW_TESTS=1"]
    fn diarizer_tells_two_voices_apart() {
        // spec: voice-prints R1 R2 R3
        assert!(
            std::env::var("DELIA_HW_TESTS").as_deref() == Ok("1"),
            "diarizer_tells_two_voices_apart loads the diarizer: set DELIA_HW_TESTS=1 to run it"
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
            diarizer_installed(&models),
            "{} is not installed in {}: run Delia's setup first",
            diarizer_set(),
            models.display()
        );
        let fixtures = Path::new(concat!(
            env!("CARGO_MANIFEST_DIR"),
            "/../../../../shared/fixtures/speech"
        ));
        let samples = delia_audio::read_wav(&fixtures.join("two-voices.wav")).unwrap();
        let truth: serde_json::Value = serde_json::from_str(
            &std::fs::read_to_string(fixtures.join("two-voices.json")).unwrap(),
        )
        .unwrap();
        let truth: Vec<(String, f64, f64)> = truth["turns"]
            .as_array()
            .unwrap()
            .iter()
            .map(|t| {
                (
                    t["speaker"].as_str().unwrap().to_string(),
                    t["startMs"].as_f64().unwrap() / 1000.0,
                    t["endMs"].as_f64().unwrap() / 1000.0,
                )
            })
            .collect();

        let mut turns = diarize(&models, &samples).unwrap();
        turn_prints(&models, &samples, &mut turns).unwrap();
        let turns = merging_fragments(turns, &fragment_params());
        let mut voices: Vec<String> = turns.iter().map(|t| t.speaker.clone()).collect();
        voices.sort();
        voices.dedup();
        let centroids: Vec<(String, Vec<f32>)> = voices
            .iter()
            .filter_map(|v| centroid(&turns, v).map(|c| (v.clone(), c)))
            .collect();
        for turn in &turns {
            let similarity: Vec<String> = centroids
                .iter()
                .map(|(v, c)| {
                    let s: f32 = turn
                        .print
                        .as_ref()
                        .map_or(f32::NAN, |p| p.iter().zip(c).map(|(a, b)| a * b).sum());
                    format!("{v}: {s:.3}")
                })
                .collect();
            println!(
                "{:>6.2}-{:>6.2} s  voice {}  similarity {}",
                turn.start,
                turn.end,
                turn.speaker,
                similarity.join(", ")
            );
        }
        assert_eq!(voices.len(), 2, "voices found: {voices:?}");

        // Each found voice stands for the true speaker it overlaps most; then count the time it got right.
        let overlap = |a: (f64, f64), b: (f64, f64)| (a.1.min(b.1) - a.0.max(b.0)).max(0.0);
        let mut right = 0.0;
        for voice in &voices {
            let mut by_speaker: Vec<(String, f64)> = Vec::new();
            for (speaker, start, end) in &truth {
                let time: f64 = turns
                    .iter()
                    .filter(|t| &t.speaker == voice)
                    .map(|t| overlap((t.start, t.end), (*start, *end)))
                    .sum();
                match by_speaker.iter_mut().find(|(s, _)| s == speaker) {
                    Some(entry) => entry.1 += time,
                    None => by_speaker.push((speaker.clone(), time)),
                }
            }
            right += by_speaker.iter().map(|(_, t)| *t).fold(0.0, f64::max);
        }
        let speech: f64 = truth.iter().map(|(_, start, end)| end - start).sum();
        println!(
            "{:.1} % of {speech:.1} s of speech attributed right",
            right * 100.0 / speech
        );
        assert!(right >= 0.9 * speech, "{right:.1} s of {speech:.1} s right");
    }

    /// Four speech fixtures in a row, diarized in 30 s parts: the two-voice reference (readers 6930 and 1320), the
    /// Russian reference (FLEURS readers, not named), reader 6930's English reference, and the two-voice reference
    /// again. Prints, for calibration, how alike the voices of different parts are.
    #[test]
    #[ignore = "hardware: loads the diarizer from the models folder and diarizes about 3 minutes of the speech fixtures in 30 s parts on the CPU; DELIA_HW_TESTS=1"]
    fn diarizer_joins_the_same_voice_across_parts() {
        // spec: voice-prints R6 recording R33
        use std::cell::{Cell, RefCell};
        assert!(
            std::env::var("DELIA_HW_TESTS").as_deref() == Ok("1"),
            "diarizer_joins_the_same_voice_across_parts loads the diarizer: set DELIA_HW_TESTS=1 to run it"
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
            diarizer_installed(&models),
            "{} is not installed in {}",
            diarizer_set(),
            models.display()
        );
        let fixtures = Path::new(concat!(
            env!("CARGO_MANIFEST_DIR"),
            "/../../../../shared/fixtures/speech"
        ));
        let wav = |name: &str| delia_audio::read_wav(&fixtures.join(name)).unwrap();
        let two_voices = wav("two-voices.wav");
        let two_truth: serde_json::Value = serde_json::from_str(
            &std::fs::read_to_string(fixtures.join("two-voices.json")).unwrap(),
        )
        .unwrap();
        let mut audio: Vec<f32> = Vec::new();
        // (speaker, start, end) in seconds; "ru" for the unnamed FLEURS readers.
        let mut truth: Vec<(String, f64, f64)> = Vec::new();
        let at = |audio: &Vec<f32>| audio.len() as f64 / RATE as f64;
        for piece in ["two", "ru", "6930", "two"] {
            let start = at(&audio);
            match piece {
                "two" => {
                    for t in two_truth["turns"].as_array().unwrap() {
                        truth.push((
                            t["speaker"].as_str().unwrap().to_string(),
                            start + t["startMs"].as_f64().unwrap() / 1000.0,
                            start + t["endMs"].as_f64().unwrap() / 1000.0,
                        ));
                    }
                    audio.extend_from_slice(&two_voices);
                }
                "ru" => {
                    audio.extend_from_slice(&wav("fleurs-ru.wav"));
                    truth.push(("ru".into(), start, at(&audio)));
                }
                _ => {
                    audio.extend_from_slice(&wav("librispeech-6930-75918.wav"));
                    truth.push(("6930".into(), start, at(&audio)));
                }
            }
            audio.extend_from_slice(&[0.0; RATE]);
        }

        let offset = Cell::new(0usize);
        let raw: RefCell<Vec<(usize, Vec<Turn>)>> = RefCell::new(Vec::new());
        let similarity = link_similarity();
        let turns = diarize_in_parts(
            audio.len(),
            30 * RATE,
            similarity,
            |from, len| Ok(audio[from..from + len].to_vec()),
            |part| {
                let mut turns = diarize(&models, part)?;
                turn_prints(&models, part, &mut turns)?;
                raw.borrow_mut().push((offset.get(), turns.clone()));
                Ok(turns)
            },
            |from| offset.set(from),
        )
        .unwrap();

        let overlap = |a: (f64, f64), b: (f64, f64)| (a.1.min(b.1) - a.0.max(b.0)).max(0.0);
        // The true speaker a set of turns overlaps most.
        let majority = |turns: &[&Turn]| -> String {
            let mut by: Vec<(String, f64)> = Vec::new();
            for (speaker, start, end) in &truth {
                let time: f64 = turns
                    .iter()
                    .map(|t| overlap((t.start, t.end), (*start, *end)))
                    .sum();
                match by.iter_mut().find(|(s, _)| s == speaker) {
                    Some(entry) => entry.1 += time,
                    None => by.push((speaker.clone(), time)),
                }
            }
            by.into_iter()
                .max_by(|a, b| a.1.total_cmp(&b.1))
                .map(|(s, _)| s)
                .unwrap_or_default()
        };

        // Calibration: every part voice with a centroid, and how alike the voices of different parts are.
        let mut voices: Vec<(usize, String, Vec<f32>)> = Vec::new();
        for (index, (from, turns)) in raw.borrow().iter().enumerate() {
            let shift = *from as f64 / RATE as f64;
            let shifted: Vec<Turn> = turns
                .iter()
                .cloned()
                .map(|mut t| {
                    t.start += shift;
                    t.end += shift;
                    t
                })
                .collect();
            let merged = merging_fragments(shifted, &fragment_params());
            let mut names: Vec<String> = merged.iter().map(|t| t.speaker.clone()).collect();
            names.sort();
            names.dedup();
            for name in names {
                let mine: Vec<&Turn> = merged.iter().filter(|t| t.speaker == name).collect();
                if let Some(c) = centroid(&merged, &name) {
                    voices.push((index, majority(&mine), c));
                }
            }
        }
        let (mut same, mut different) = (f32::MAX, f32::MIN);
        for (i, a) in voices.iter().enumerate() {
            for b in &voices[i + 1..] {
                if a.0 == b.0 || (a.1 == "ru" && b.1 == "ru") {
                    continue; // the same part, or two unnamed readers
                }
                let cosine: f32 = a.2.iter().zip(&b.2).map(|(x, y)| x * y).sum();
                println!("part {} {} vs part {} {}: {cosine:.3}", a.0, a.1, b.0, b.1);
                if a.1 == b.1 {
                    same = same.min(cosine);
                } else {
                    different = different.max(cosine);
                }
            }
        }
        println!(
            "{} parts; the same reader across parts at least {same:.3}, different speakers at most {different:.3}; linkSimilarity {similarity}",
            raw.borrow().len()
        );

        // Each English reader is one person over the whole recording, and no Russian voice joins one of them.
        let mut persons: Vec<String> = turns.iter().map(|t| t.speaker.clone()).collect();
        persons.sort();
        persons.dedup();
        let mut by_reader: Vec<(String, String)> = Vec::new();
        for person in &persons {
            let mine: Vec<&Turn> = turns.iter().filter(|t| &t.speaker == person).collect();
            let reader = majority(&mine);
            println!("person {person}: mostly {reader}, {} turns", mine.len());
            by_reader.push((reader, person.clone()));
        }
        for reader in ["6930", "1320"] {
            let count = by_reader.iter().filter(|(r, _)| r == reader).count();
            assert_eq!(count, 1, "reader {reader} is {count} persons");
        }
        let english: f64 = truth
            .iter()
            .filter(|(s, _, _)| s != "ru")
            .map(|(_, a, b)| b - a)
            .sum();
        let right: f64 = by_reader
            .iter()
            .filter(|(r, _)| r != "ru")
            .map(|(reader, person)| {
                turns
                    .iter()
                    .filter(|t| &t.speaker == person)
                    .map(|t| {
                        truth
                            .iter()
                            .filter(|(s, _, _)| s == reader)
                            .map(|(_, a, b)| overlap((t.start, t.end), (*a, *b)))
                            .sum::<f64>()
                    })
                    .sum::<f64>()
            })
            .sum();
        println!(
            "{:.1} % of {english:.1} s of English speech attributed right",
            right * 100.0 / english
        );
        assert!(
            right >= 0.9 * english,
            "{right:.1} s of {english:.1} s right"
        );
        assert!(
            same > similarity as f32 && different < similarity as f32,
            "linkSimilarity {similarity} is not between {different:.3} and {same:.3}"
        );
    }
}
