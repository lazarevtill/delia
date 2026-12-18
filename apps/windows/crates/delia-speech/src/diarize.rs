// Spec: docs/specs/voice-prints.md
// Spec: docs/specs/recording.md
// Ported from Coucou windows/src-tauri/src/speech/mod.rs (77cca6f). MIT License, Copyright (c) 2026 Louis Raillé.
//! The voices of a recording: sherpa-onnx's diarizer, pyannote's segmentation with the CAM++ embedding, splits it into
//! turns, and one embedding extractor gives each long-enough turn its voice print (voice-prints R1).

use crate::{SAMPLE_RATE, config, cpu_threads, samples};
use delia_core::note::SourceKind;
use delia_core::transcript::Turn;
use delia_core::voice::{
    FragmentParams, linking_parts, merging_alike, merging_fragments, print_of, print_span,
};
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

/// Recording R33: the source whose voices are told apart, from the words of the computer's sound and of the
/// microphone: the computer's sound with at least `callWords` words, else the microphone with at least `roomWords`;
/// none when neither has enough.
pub fn voices_source(system_words: usize, microphone_words: usize) -> Option<SourceKind> {
    let d = &config().diarizer;
    if system_words >= d.call_words {
        Some(SourceKind::System)
    } else if microphone_words >= d.room_words {
        Some(SourceKind::Microphone)
    } else {
        None
    }
}

/// Recording R33: the most of a source, in samples, diarized at once.
pub fn part_samples() -> usize {
    samples(config().diarizer.part_seconds)
}

/// Voice-prints R6: how alike, as a cosine, two voices of different parts must be to be one person.
// shortcut: 0.5 is measured across the real 30-minute boundary of a 36.8-minute AMI meeting: 96.0 % of its
// single-speaker speech on the right person. At clusterDistance 0.9 a part's voices carry some of each other, so the
// similarities of different parts' voices no longer split readers from one another (same reader 0.683 or more,
// different 0.757 or less on the fixtures); the most-alike-first, one-per-part rule does. Recalibrate on real calls.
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
/// the parts are joined into persons by voice print (voice-prints R6) at `link_similarity`. Then persons whose prints
/// are alike are one (voice-prints R10). `progress` hears where each part starts.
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
    let persons = match found.len() {
        1 => found.pop().unwrap_or_default(),
        _ => linking_parts(found, link_similarity),
    };
    Ok(merging_alike(persons, config().diarizer.merge_similarity))
}

fn model(models_dir: &Path, file: &str) -> PathBuf {
    models_dir.join(diarizer_set()).join(file)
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
    // shortcut: clusterDistance 0.9 is measured on 7 labelled real English recordings (AMI meetings, PriMock57
    // consultations, CC BY 4.0): 79.7 % of single-speaker speech on the right person against 64.5 % at 0.6, which split a
    // two-person call into 4 to 9 persons; a real two-person call merged at 1.05 and the AMI clip at 1.1. Recalibrate on
    // labelled Russian and Spanish calls and on real Zoom, Teams and Meet loopback audio.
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
        link_similarity, part_samples, turn_prints, voices_source,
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

    // spec: recording R33 voice-prints R10
    #[test]
    fn voices_the_diarizer_split_but_whose_prints_are_alike_are_one_person() {
        let audio = speech(25.0, &[]);
        let two = |_: &[f32]| {
            let turn = |speaker: &str, start: f64, print: [f32; 2]| Turn {
                speaker: speaker.into(),
                start,
                end: start + 5.0,
                print: Some(print.to_vec()),
            };
            Ok(vec![
                turn("A", 0.0, [1.0, 0.0]),
                turn("B", 5.0, [0.99, 0.141]),
                turn("C", 10.0, [0.0, 1.0]),
            ])
        };
        let turns = diarize_in_parts(
            audio.len(),
            30 * RATE,
            0.5,
            |offset, len| Ok(audio[offset..offset + len].to_vec()),
            two,
            |_| {},
        )
        .unwrap();
        let names: Vec<&str> = turns.iter().map(|t| t.speaker.as_str()).collect();
        assert_eq!(names, ["A", "A", "C"]);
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
    fn the_voices_come_from_a_call_then_a_room() {
        let d = &config().diarizer;
        let (call, room) = (d.call_words, d.room_words);
        assert_eq!(voices_source(call, room), Some(SourceKind::System));
        assert_eq!(voices_source(call, 0), Some(SourceKind::System));
        assert_eq!(voices_source(call - 1, room), Some(SourceKind::Microphone));
        assert_eq!(voices_source(call - 1, room - 1), None);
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
        let models = crate::hardware_models();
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

    /// Four speech fixtures in a row, diarized in 60 s parts: the two-voice reference (readers 6930 and 1320), the
    /// Russian reference (FLEURS readers, not named), reader 6930's English reference, and the two-voice reference
    /// again. Prints how alike the voices of different parts are.
    #[test]
    #[ignore = "hardware: loads the diarizer from the models folder and diarizes about 3 minutes of the speech fixtures in 30 s parts on the CPU; DELIA_HW_TESTS=1"]
    fn diarizer_joins_the_same_voice_across_parts() {
        // spec: voice-prints R6 recording R33
        use std::cell::{Cell, RefCell};
        assert!(
            std::env::var("DELIA_HW_TESTS").as_deref() == Ok("1"),
            "diarizer_joins_the_same_voice_across_parts loads the diarizer: set DELIA_HW_TESTS=1 to run it"
        );
        let models = crate::hardware_models();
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
            60 * RATE,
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
            right >= 0.85 * english,
            "{right:.1} s of {english:.1} s right"
        );
    }

    /// A recording's truth: (speaker, start, end) in seconds, from `{"turns": [{"speaker", "startMs", "endMs"}]}`.
    fn read_truth(path: &Path) -> Vec<(String, f64, f64)> {
        let truth: serde_json::Value =
            serde_json::from_str(&std::fs::read_to_string(path).unwrap()).unwrap();
        truth["turns"]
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
            .collect()
    }

    /// The runner's diarization of `audio`, with the configured parts and settings.
    fn diarized(models: &Path, audio: &[f32]) -> Vec<Turn> {
        diarize_in_parts(
            audio.len(),
            part_samples(),
            link_similarity(),
            |from, len| Ok(audio[from..from + len].to_vec()),
            |part| {
                let mut turns = diarize(models, part)?;
                turn_prints(models, part, &mut turns)?;
                Ok(turns)
            },
            |_| {},
        )
        .unwrap()
    }

    /// How `turns` name the people of `truth`, sampled every 10 ms where exactly one person speaks.
    struct Scores {
        people: usize,
        persons: usize,
        /// Seconds of single-speaker speech.
        single: f64,
        /// Seconds of it on the right person under the best one-to-one mapping, which a split person cannot hide behind.
        right: f64,
        /// Persons holding two people or more, each giving it at least a fifth of its time.
        mixed: usize,
    }

    fn scores(truth: &[(String, f64, f64)], turns: &[Turn], show: bool) -> Scores {
        let mut people: Vec<&str> = truth.iter().map(|t| t.0.as_str()).collect();
        people.sort_unstable();
        people.dedup();
        let mut persons: Vec<&str> = turns.iter().map(|t| t.speaker.as_str()).collect();
        persons.sort_unstable();
        persons.dedup();
        let mut both = vec![vec![0.0f64; persons.len()]; people.len()];
        let (step, mut single, mut at) = (0.01, 0.0, 0.0);
        let end = truth.iter().map(|t| t.2).fold(0.0, f64::max);
        while at < end {
            let now: Vec<&str> = truth
                .iter()
                .filter(|(_, a, b)| *a <= at && at < *b)
                .map(|(s, _, _)| s.as_str())
                .collect();
            if let [only] = now[..] {
                single += step;
                let s = people.iter().position(|x| *x == only).unwrap();
                for t in turns.iter().filter(|t| t.start <= at && at < t.end) {
                    let p = persons.iter().position(|x| *x == t.speaker).unwrap();
                    both[s][p] += step;
                }
            }
            at += step;
        }
        fn best(both: &[Vec<f64>], s: usize, used: &mut [bool]) -> f64 {
            if s == both.len() {
                return 0.0;
            }
            let mut top = best(both, s + 1, used);
            for p in 0..used.len() {
                if !used[p] {
                    used[p] = true;
                    top = top.max(both[s][p] + best(both, s + 1, used));
                    used[p] = false;
                }
            }
            top
        }
        let right = best(&both, 0, &mut vec![false; persons.len()]);
        let mut mixed = 0;
        for (p, person) in persons.iter().enumerate() {
            let total: f64 = both.iter().map(|row| row[p]).sum();
            if both
                .iter()
                .filter(|row| row[p] >= 0.2 * total && total > 1.0)
                .count()
                > 1
            {
                mixed += 1;
            }
            if show {
                let row: Vec<String> = people
                    .iter()
                    .enumerate()
                    .map(|(s, name)| format!("{name} {:.1}", both[s][p]))
                    .collect();
                println!("  person {person}: {}", row.join(", "));
            }
        }
        Scores {
            people: people.len(),
            persons: persons.len(),
            single,
            right,
            mixed,
        }
    }

    fn models_dir() -> PathBuf {
        let models = crate::hardware_models();
        assert!(
            diarizer_installed(&models),
            "{} is not installed in {}",
            diarizer_set(),
            models.display()
        );
        models
    }

    /// 150 s of a real four-person meeting (AMI ES2004a, headset mix, 285 s to 435 s), diarized as the runner does: at
    /// most one extra person, and most of the single-speaker speech on the right person. The diarizer itself puts the
    /// two quietest speakers' short turns into one mixed voice, before any merge of Delia's; that is printed as a
    /// known gap, and becomes an assertion when a model or clustering change fixes it.
    #[test]
    #[ignore = "hardware: loads the diarizer from the models folder and diarizes 150 s of a real meeting on the CPU; DELIA_HW_TESTS=1"]
    fn diarizer_keeps_the_people_of_a_meeting_apart() {
        // spec: recording R33
        assert!(
            std::env::var("DELIA_HW_TESTS").as_deref() == Ok("1"),
            "diarizer_keeps_the_people_of_a_meeting_apart loads the diarizer: set DELIA_HW_TESTS=1 to run it"
        );
        let fixtures = Path::new(concat!(
            env!("CARGO_MANIFEST_DIR"),
            "/../../../../shared/fixtures/speech"
        ));
        let audio = delia_audio::read_wav(&fixtures.join("ami-es2004a.wav")).unwrap();
        let truth = read_truth(&fixtures.join("ami-es2004a.json"));
        let found = scores(&truth, &diarized(&models_dir(), &audio), true);
        println!(
            "{} persons for {} people; {:.1} % of {:.1} s of single-speaker speech on the right person; {} mixed (known gap); clusterDistance {}",
            found.persons,
            found.people,
            found.right * 100.0 / found.single,
            found.single,
            found.mixed,
            config().diarizer.cluster_distance
        );
        assert!(
            found.persons >= found.people && found.persons <= found.people + 1,
            "{} persons for {} people",
            found.persons,
            found.people
        );
        assert!(
            found.right >= 0.8 * found.single,
            "{:.1} s of {:.1} s right",
            found.right,
            found.single
        );
    }

    /// Every `<name>.wav` with its `<name>.json` truth in `DELIA_REAL_CALLS_DIR`, real recordings kept outside the repo
    /// (docs/development/hardware-tests.md says where to get them): taken together, at least 75 % of their
    /// single-speaker speech is on the right person. A guard against going back, not a quality target: the 7 English
    /// recordings measured 79.7 % at clusterDistance 0.9 and 64.5 % at 0.6.
    #[test]
    #[ignore = "hardware: loads the diarizer and diarizes every recording in DELIA_REAL_CALLS_DIR on the CPU; DELIA_HW_TESTS=1"]
    fn diarizer_names_the_people_of_real_recordings() {
        // spec: recording R33 voice-prints R6
        assert!(
            std::env::var("DELIA_HW_TESTS").as_deref() == Ok("1"),
            "diarizer_names_the_people_of_real_recordings loads the diarizer: set DELIA_HW_TESTS=1 to run it"
        );
        let dir = PathBuf::from(
            std::env::var_os("DELIA_REAL_CALLS_DIR")
                .expect("DELIA_REAL_CALLS_DIR names a folder of <name>.wav and <name>.json pairs"),
        );
        let models = models_dir();
        let mut names: Vec<PathBuf> = std::fs::read_dir(&dir)
            .unwrap()
            .map(|e| e.unwrap().path())
            .filter(|p| p.extension().is_some_and(|x| x == "wav"))
            .collect();
        names.sort();
        assert!(!names.is_empty(), "no WAV in {}", dir.display());
        let (mut single, mut right) = (0.0, 0.0);
        for wav in &names {
            let audio = delia_audio::read_wav(wav).unwrap();
            let truth = read_truth(&wav.with_extension("json"));
            let found = scores(&truth, &diarized(&models, &audio), false);
            println!(
                "{}: {:.1} min, {} persons for {} people, {:.1} % right, {} mixed",
                wav.file_name().unwrap().to_string_lossy(),
                audio.len() as f64 / RATE as f64 / 60.0,
                found.persons,
                found.people,
                found.right * 100.0 / found.single,
                found.mixed
            );
            single += found.single;
            right += found.right;
        }
        println!(
            "{} recordings: {:.1} % of {:.0} s of single-speaker speech on the right person; clusterDistance {}",
            names.len(),
            right * 100.0 / single,
            single,
            config().diarizer.cluster_distance
        );
        assert!(
            right >= 0.75 * single,
            "{right:.0} s of {single:.0} s right"
        );
    }
}
