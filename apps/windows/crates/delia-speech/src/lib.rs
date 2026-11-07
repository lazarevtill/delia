// Spec: docs/specs/speech.md
//! The Windows `speech` module (design 6.2, 7.8): Parakeet TDT 0.6B v3 on the CPU through sherpa-onnx, the audio cut
//! into the chunks a model takes at once, and the words with their times on the recording's timeline.

mod chunks;
mod diarize;
mod engine;
mod words;

use serde::Deserialize;
use std::sync::LazyLock;

use delia_core::transcript::BuildParams;

pub use chunks::{Chunk, plan_chunks, plan_chunks_from, plan_chunks_up_to};
pub use diarize::{
    PartsError, diarize, diarize_in_parts, diarizer_installed, diarizer_set, embedding_model,
    fragment_params, link_similarity, part_samples, turn_prints, voices_source,
};
pub use engine::{EngineKind, Recognizer, SpeechError, threads, transcribe, warm_up};
use words::words_from_tokens;

/// The rate every model takes: 16 kHz mono.
const SAMPLE_RATE: u32 = 16_000;

/// `shared/config/speech.json`, described in docs/specs/speech.md.
#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct Config {
    threads: i32,
    min_decode_seconds: f64,
    last_word_seconds: f64,
    cut: Cut,
    engines: Engines,
    transcript: TranscriptCfg,
    auto: AutoCfg,
    diarizer: DiarizerCfg,
}

/// `diarizer` of the same file: the voices of a call (recording R33, voice-prints R1 R2).
#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct DiarizerCfg {
    set: String,
    cluster_distance: f32,
    min_seconds: f64,
    min_print_seconds: f64,
    print_max_seconds: f64,
    call_words: usize,
    room_words: usize,
    part_seconds: f64,
    fragment_longest_seconds: f64,
    fragment_total_seconds: f64,
    fragment_share: f64,
    link_similarity: f64,
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct Cut {
    quiet_window_seconds: f64,
    search_seconds: f64,
}

#[derive(Deserialize)]
struct Engines {
    parakeet: Engine,
    gigaam: Engine,
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct Engine {
    set: String,
    max_chunk_seconds: f64,
}

/// `auto` of the same file: how Auto picks the engine (recording R29).
#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct AutoCfg {
    detect_seconds: f64,
    cyrillic_share: f64,
}

/// The transcript settings of the same file, for the builder in `delia-core` (recording R18 to R21).
#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct TranscriptCfg {
    pause_seconds: f64,
    max_line_seconds: f64,
    assign_within_seconds: f64,
    echo_margin_seconds: f64,
    echo_margin_one_word_seconds: f64,
    echo_share: f64,
}

static CONFIG: LazyLock<Config> = LazyLock::new(|| {
    serde_json::from_str(include_str!(concat!(
        env!("CARGO_MANIFEST_DIR"),
        "/../../../../shared/config/speech.json"
    )))
    .expect("shared/config/speech.json is valid; every test reads it")
});

fn config() -> &'static Config {
    &CONFIG
}

/// `auto` of `shared/config/speech.json`: `(detectSeconds, cyrillicShare)` (recording R29).
pub fn auto_routing() -> (f64, f64) {
    let auto = &config().auto;
    (auto.detect_seconds, auto.cyrillic_share)
}

/// `transcript` of `shared/config/speech.json` as the builder's parameters.
pub fn transcript_params() -> BuildParams {
    let t = &config().transcript;
    BuildParams {
        pause_s: t.pause_seconds,
        max_line_s: t.max_line_seconds,
        assign_within_s: t.assign_within_seconds,
        echo_margin_s: t.echo_margin_seconds,
        echo_margin_one_word_s: t.echo_margin_one_word_seconds,
        echo_share: t.echo_share,
    }
}

/// A sample count as seconds.
fn seconds(samples: usize) -> f64 {
    samples as f64 / f64::from(SAMPLE_RATE)
}

/// Seconds as a whole number of samples, rounded down.
fn samples(seconds: f64) -> usize {
    (seconds * f64::from(SAMPLE_RATE)) as usize
}
