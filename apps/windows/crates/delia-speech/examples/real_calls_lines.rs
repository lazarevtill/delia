//! Spike on branch spike/real-calls, never merged: transcript lines of a real recording labelled with the persons
//! the diarizer found, built by Delia's own transcript builder as for a call's computer sound (recording R18, R19).
//!
//! `real_calls_lines <wav> <found turns json> <parakeet|gigaam> <from s> <seconds> [truth json]`, with
//! `DELIA_MODELS_DIR` set. The found turns come from `real_calls` with `DELIA_REAL_CALLS_OUT`.

use delia_core::transcript::{Turn, build};
use delia_speech::{EngineKind, Recognizer, transcribe, transcript_params};
use std::path::Path;

fn turns(path: &str) -> Vec<Turn> {
    let v: serde_json::Value = serde_json::from_str(&std::fs::read_to_string(path).unwrap()).unwrap();
    v["turns"]
        .as_array()
        .unwrap()
        .iter()
        .map(|t| Turn {
            speaker: t["speaker"].as_str().unwrap().to_string(),
            start: t["startMs"].as_f64().unwrap() / 1000.0,
            end: t["endMs"].as_f64().unwrap() / 1000.0,
            print: None,
        })
        .collect()
}

fn main() {
    let a: Vec<String> = std::env::args().collect();
    let models = std::env::var_os("DELIA_MODELS_DIR").expect("set DELIA_MODELS_DIR");
    let kind = if a[3] == "gigaam" { EngineKind::GigaAm } else { EngineKind::Parakeet };
    let (from, seconds): (f64, f64) = (a[4].parse().unwrap(), a[5].parse().unwrap());
    let found = turns(&a[2]);
    let truth = a.get(6).map(|p| turns(p)).unwrap_or_default();

    let audio = delia_audio::read_wav(Path::new(&a[1])).unwrap();
    let (lo, hi) = ((from * 16_000.0) as usize, (((from + seconds) * 16_000.0) as usize).min(audio.len()));
    let rec = Recognizer::load(Path::new(&models), kind).unwrap_or_else(|_| panic!("{kind:?} is not installed"));
    let mut words = transcribe(&rec, &audio[lo..hi], kind).expect("decoded");
    for w in &mut words {
        w.start += from;
        w.end += from;
    }
    let t = build(&[], &words, &found, &transcript_params(), "Me", &|n| format!("Person {n}"));
    let name = |id: &str| t.speakers.iter().find(|s| s.id == id).map_or(id.to_string(), |s| s.name.clone());
    let voice = |id: &str| t.voices.iter().find(|(_, s)| s == id).map_or("-".to_string(), |(v, _)| v.clone());
    for line in &t.lines {
        let (a, b) = (line.start_ms as f64 / 1000.0, line.end_ms as f64 / 1000.0);
        // The true speaker who talks most over the line, when there are labels.
        let mut by: Vec<(&str, f64)> = Vec::new();
        for x in &truth {
            let o = (b.min(x.end) - a.max(x.start)).max(0.0);
            match by.iter_mut().find(|(s, _)| *s == x.speaker) {
                Some(e) => e.1 += o,
                None => by.push((&x.speaker, o)),
            }
        }
        let who = by.iter().filter(|e| e.1 > 0.0).max_by(|x, y| x.1.total_cmp(&y.1)).map_or("", |e| e.0);
        let truth_note = if truth.is_empty() { String::new() } else { format!(" [truth: {who}]") };
        println!(
            "{:02}:{:04.1} {} ({}){truth_note}: {}",
            (a / 60.0) as u32,
            a % 60.0,
            name(&line.speaker),
            voice(&line.speaker),
            line.text
        );
    }
}
