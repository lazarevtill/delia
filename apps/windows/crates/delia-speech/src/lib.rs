// Spec: docs/specs/speech.md
//! The Windows `speech` module (design 6.2, 7.8): one multilingual engine, Parakeet Ultra, on the CPU through
//! sherpa-onnx, the audio cut into the chunks it takes at once, and the words with their times on the recording's
//! timeline.

mod chinese;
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
pub use engine::{
    Recognizer, SpeechError, engine_installed, engine_set, remove_replaced_sets, threads,
    transcribe, warm_up,
};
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
    chinese: chinese::ChineseCfg,
    transcript: TranscriptCfg,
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
    merge_similarity: f64,
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct Cut {
    quiet_window_seconds: f64,
    search_seconds: f64,
}

/// `engines` of the same file: Windows reads only its one engine, `parakeet`; `mac` is the Mac's.
#[derive(Deserialize)]
struct Engines {
    parakeet: Engine,
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct Engine {
    set: String,
    /// The sets an earlier version installed for the engine (R12).
    replaces: Vec<String>,
    max_chunk_seconds: f64,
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

/// The engine's model set in `shared/config/models.json`: `engines.parakeet.set`.
pub fn model_set() -> &'static str {
    &config().engines.parakeet.set
}

/// The sets the engine's set replaces: `engines.parakeet.replaces` (R12).
pub fn replaced_sets() -> &'static [String] {
    &config().engines.parakeet.replaces
}

/// The set that reads Chinese, `chinese.set` (R13).
pub fn chinese_set() -> &'static str {
    &config().chinese.set
}

/// The longest chunk the engine takes at once: `engines.parakeet.maxChunkSeconds` (R2).
pub fn max_chunk_seconds() -> f64 {
    config().engines.parakeet.max_chunk_seconds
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

/// R1: the configured thread count for this computer, as every sherpa-onnx engine uses it.
fn cpu_threads() -> i32 {
    engine::threads(
        config().threads,
        std::thread::available_parallelism().map_or(1, |n| n.get()),
    )
}

/// The models folder of the hardware tests: `DELIA_MODELS_DIR`, else `models` in the data folder setup filled.
#[cfg(test)]
fn hardware_models() -> std::path::PathBuf {
    std::env::var_os("DELIA_MODELS_DIR")
        .map(std::path::PathBuf::from)
        .unwrap_or_else(|| {
            delia_store::DataDir::system()
                .expect("the data folder")
                .root()
                .join("models")
        })
}

/// A sample count as seconds.
fn seconds(samples: usize) -> f64 {
    samples as f64 / f64::from(SAMPLE_RATE)
}

/// Seconds as a whole number of samples, rounded down.
fn samples(seconds: f64) -> usize {
    (seconds * f64::from(SAMPLE_RATE)) as usize
}
