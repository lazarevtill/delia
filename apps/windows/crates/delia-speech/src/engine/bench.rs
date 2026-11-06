// Throwaway speech bench of the spike/speech-bench branch; never merged.
//! One engine loaded from the four files of an explicit folder, without the manifest check, then either loads timed
//! (`load`) or a list of items transcribed through Delia's own chunk plan and `transcribe` (`transcribe`). One run per
//! process; the result is one JSON file. Driven by `tools/speech-bench.py`.

use super::{EngineKind, Recognizer, threads, transcribe};
use crate::{config, plan_chunks, samples, seconds};
use delia_core::text::{normalized_words, word_distance};
use serde_json::{Value, json};
use sherpa_onnx::{OfflineRecognizer, OfflineRecognizerConfig, OfflineTransducerModelConfig};
use std::io::Write;
use std::path::{Path, PathBuf};
use std::time::Instant;

#[repr(C)]
#[derive(Default)]
struct FileTime {
    low: u32,
    high: u32,
}

/// PROCESS_MEMORY_COUNTERS_EX.
#[repr(C)]
#[derive(Default)]
struct MemoryCounters {
    cb: u32,
    page_fault_count: u32,
    peak_working_set: usize,
    working_set: usize,
    quota_peak_paged_pool: usize,
    quota_paged_pool: usize,
    quota_peak_non_paged_pool: usize,
    quota_non_paged_pool: usize,
    pagefile_usage: usize,
    peak_pagefile_usage: usize,
    private_usage: usize,
}

#[link(name = "kernel32")]
unsafe extern "system" {
    fn GetCurrentProcess() -> isize;
    fn GetProcessTimes(
        process: isize,
        creation: *mut FileTime,
        exit: *mut FileTime,
        kernel: *mut FileTime,
        user: *mut FileTime,
    ) -> i32;
    fn K32GetProcessMemoryInfo(process: isize, counters: *mut MemoryCounters, cb: u32) -> i32;
}

/// The process's user plus kernel CPU time, all threads, in seconds.
fn cpu_seconds() -> f64 {
    let (mut c, mut e, mut k, mut u) = Default::default();
    let ok = unsafe { GetProcessTimes(GetCurrentProcess(), &mut c, &mut e, &mut k, &mut u) };
    assert_ne!(ok, 0, "GetProcessTimes failed");
    let s = |t: &FileTime| ((u64::from(t.high) << 32) | u64::from(t.low)) as f64 / 1e7;
    s(&k) + s(&u)
}

fn memory() -> MemoryCounters {
    let mut m = MemoryCounters {
        cb: size_of::<MemoryCounters>() as u32,
        ..Default::default()
    };
    let ok = unsafe { K32GetProcessMemoryInfo(GetCurrentProcess(), &mut m, m.cb) };
    assert_ne!(ok, 0, "K32GetProcessMemoryInfo failed");
    m
}

fn var(name: &str) -> String {
    std::env::var(name).unwrap_or_else(|_| panic!("{name} is required"))
}

fn available() -> usize {
    std::thread::available_parallelism().map_or(1, |n| n.get())
}

/// The engine from `dir`, configured as `Recognizer::load` configures it, without the manifest check.
fn load(dir: &Path, kind: EngineKind) -> Recognizer {
    let path = |file: &str| {
        let p = dir.join(file);
        assert!(p.is_file(), "{} is missing", p.display());
        Some(p.to_string_lossy().into_owned())
    };
    let [encoder, decoder, joiner, tokens] = kind.files();
    let mut cfg = OfflineRecognizerConfig::default();
    cfg.model_config.transducer = OfflineTransducerModelConfig {
        encoder: path(encoder),
        decoder: path(decoder),
        joiner: path(joiner),
    };
    cfg.model_config.tokens = path(tokens);
    cfg.model_config.model_type = Some("nemo_transducer".into());
    cfg.model_config.num_threads = threads(config().threads, available());
    cfg.model_config.provider = Some("cpu".into());
    let inner = OfflineRecognizer::create(&cfg)
        .unwrap_or_else(|| panic!("sherpa-onnx could not load {}", dir.display()));
    Recognizer { inner, kind }
}

/// The first decode after a load, of 0.3 s of near-silence, as the Mac bench warms up: seconds.
fn warm_up(rec: &Recognizer) -> f64 {
    let started = Instant::now();
    rec.decode(&vec![1e-4; samples(0.3)], 0.0)
        .expect("the warm-up decodes");
    started.elapsed().as_secs_f64()
}

#[test]
#[ignore = "bench: loads one engine from DELIA_BENCH_MODELS and writes DELIA_BENCH_OUT; driven by tools/speech-bench.py; DELIA_HW_TESTS=1"]
fn speech_bench() {
    assert!(
        std::env::var("DELIA_HW_TESTS").as_deref() == Ok("1"),
        "speech_bench loads a model: set DELIA_HW_TESTS=1"
    );
    let kind = match var("DELIA_BENCH_ENGINE").as_str() {
        "parakeet" => EngineKind::Parakeet,
        "gigaam" => EngineKind::GigaAm,
        other => panic!("unknown engine {other}"),
    };
    let dir = PathBuf::from(var("DELIA_BENCH_MODELS"));
    let out = PathBuf::from(var("DELIA_BENCH_OUT"));
    let mode = var("DELIA_BENCH_MODE");
    let mut result = json!({
        "mode": mode,
        "engine": format!("{kind:?}"),
        "models": dir.display().to_string(),
        "files": kind.files().map(|f| dir.join(f).display().to_string()),
        "threads": threads(config().threads, available()),
        "logicalProcessors": available(),
        "maxChunkSeconds": kind.max_chunk_seconds(),
        "minDecodeSeconds": config().min_decode_seconds,
    });

    match mode.as_str() {
        "load" => {
            let count: usize = var("DELIA_BENCH_LOADS").parse().expect("a load count");
            let mut loads = Vec::new();
            for _ in 0..count {
                let (cpu, started) = (cpu_seconds(), Instant::now());
                let rec = load(&dir, kind);
                let load_s = started.elapsed().as_secs_f64();
                let load_cpu = cpu_seconds() - cpu;
                loads.push(json!({"loadSeconds": load_s, "loadCpuSeconds": load_cpu, "firstDecodeSeconds": warm_up(&rec)}));
                drop(rec);
            }
            result["loads"] = Value::Array(loads);
        }
        "transcribe" => {
            let items: Vec<Value> = serde_json::from_str(
                &std::fs::read_to_string(var("DELIA_BENCH_ITEMS")).expect("the items file"),
            )
            .expect("the items JSON");
            let started = Instant::now();
            let rec = load(&dir, kind);
            result["loadSeconds"] = json!(started.elapsed().as_secs_f64());
            result["warmupSeconds"] = json!(warm_up(&rec));
            let mut done = Vec::new();
            for item in &items {
                let field = |k: &str| item[k].as_str().unwrap_or_else(|| panic!("item {k}"));
                let audio = delia_audio::read_wav(Path::new(field("wav"))).expect("the WAV");
                let reference = normalized_words(
                    &std::fs::read_to_string(field("reference")).expect("the reference"),
                );
                let chunks = plan_chunks(&audio, kind);
                let (cpu, started) = (cpu_seconds(), Instant::now());
                let words = transcribe(&rec, &audio, kind);
                let decode_s = started.elapsed().as_secs_f64();
                let decode_cpu = cpu_seconds() - cpu;
                let audio_s = seconds(audio.len());
                let mut row = json!({
                    "id": field("id"),
                    "language": field("language"),
                    "audioSeconds": audio_s,
                    "chunks": chunks.len(),
                    "silentChunks": chunks.iter().filter(|c| c.silent).count(),
                    "decodeSeconds": decode_s,
                    "decodeCpuSeconds": decode_cpu,
                    "rtf": decode_s / audio_s,
                    "referenceWords": reference.len(),
                });
                match words {
                    Some(words) => {
                        let text = words
                            .iter()
                            .map(|w| w.text.as_str())
                            .collect::<Vec<_>>()
                            .join(" ");
                        let errors = word_distance(&reference, &normalized_words(&text));
                        row["errors"] = json!(errors);
                        row["wer"] = json!(errors as f64 / reference.len() as f64);
                        row["text"] = json!(text);
                    }
                    // A failed chunk fails the item, as it fails a transcription in the product.
                    None => row["failed"] = json!(true),
                }
                eprintln!("{} {:.2} s in {:.2} s", field("id"), audio_s, decode_s);
                done.push(row);
            }
            result["items"] = Value::Array(done);
        }
        other => panic!("unknown mode {other}"),
    }

    let m = memory();
    result["processCpuSeconds"] = json!(cpu_seconds());
    result["peakPrivateBytes"] = json!(m.peak_pagefile_usage);
    result["peakWorkingSetBytes"] = json!(m.peak_working_set);
    result["privateBytesAtEnd"] = json!(m.private_usage);
    let mut file = std::fs::File::create_new(&out)
        .unwrap_or_else(|e| panic!("{} exists or cannot be created: {e}", out.display()));
    writeln!(file, "{}", serde_json::to_string_pretty(&result).unwrap()).unwrap();
}
