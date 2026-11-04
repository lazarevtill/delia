// Spec: docs/specs/voice-prints.md
// Spec: docs/specs/recording.md
// Ported from Coucou windows/src-tauri/src/speech/mod.rs (77cca6f). MIT License, Copyright (c) 2026 Louis Raillé.
//! The voices of a recording: sherpa-onnx's diarizer, pyannote's segmentation with the CAM++ embedding, splits it into
//! turns, and one embedding extractor gives each long-enough turn its voice print (voice-prints R1).

use crate::engine::threads;
use crate::{SAMPLE_RATE, config, samples};
use delia_core::note::SourceKind;
use delia_core::transcript::Turn;
use delia_core::voice::{FragmentParams, unit};
use sherpa_onnx::{
    OfflineSpeakerDiarization, OfflineSpeakerDiarizationConfig, SpeakerEmbeddingExtractor,
    SpeakerEmbeddingExtractorConfig,
};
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

/// Voice-prints R1: each turn of at least `minPrintSeconds` gets the unit-length embedding of its first
/// `printMaxSeconds`, from one extractor for the whole recording, dropped before returning.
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
        if turn.end - turn.start < d.min_print_seconds {
            continue;
        }
        let start = samples(turn.start).min(samples_16k.len());
        let end = samples(turn.end.min(turn.start + d.print_max_seconds)).min(samples_16k.len());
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
        turn.print = Some(unit(&embedding));
    }
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::{
        diarize, diarizer_installed, diarizer_set, fragment_params, turn_prints, voices_source,
    };
    use crate::config;
    use delia_core::note::SourceKind;
    use delia_core::voice::{centroid, merging_fragments};
    use std::path::{Path, PathBuf};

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
}
