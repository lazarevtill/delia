//! Spike on branch spike/real-calls, never merged: how Delia's speaker separation does on real recordings.
//!
//! For every `<name>.wav` (16 kHz mono) with a `<name>.json` beside it in `DELIA_REAL_CALLS_DIR`, at each clustering
//! distance of `DELIA_REAL_CALLS_DISTANCES` (default 0.4,0.5,0.6,0.7,0.8), it runs the runner's path (runner.rs
//! `diarize`, engines.rs `SpeechEngines::diarize`): `diarize_in_parts` at `part_samples()` and `link_similarity()`,
//! reading the WAV part by part, with `diarize` + `turn_prints` per part. It prints one `RESULT {json}` line per run.
//!
//! Truth is `{"turns": [{"speaker", "startMs", "endMs"}]}`, scored on 10 ms frames with a 0.25 s collar around every
//! true boundary and without the frames where two or more true speakers talk at once. A file with
//! `{"knownSpeakers": n, "turns": []}` has no labels: only the persons found and how the time spreads over them.
//! `DELIA_REAL_CALLS_OUT`, when set, receives the found turns as `<name>@<distance>.json`.
//!
//! `$env:DELIA_MODELS_DIR=...; $env:DELIA_REAL_CALLS_DIR=...; cargo run -p delia-speech --release --locked --example real_calls`

use delia_core::transcript::Turn;
use delia_core::voice::merging_fragments;
use delia_speech::{
    diarize_in_parts, diarize_with, fragment_params, link_similarity, part_samples, turn_prints,
};
use serde_json::json;
use std::cell::RefCell;
use std::path::{Path, PathBuf};
use std::time::Instant;

const FRAME: f64 = 0.01;
const COLLAR: f64 = 0.25;
const RATE: f64 = 16_000.0;
/// A person holding at least this share of the found speech counts as solid in the report.
const SOLID: f64 = 0.05;

fn main() {
    let models = PathBuf::from(std::env::var_os("DELIA_MODELS_DIR").expect("set DELIA_MODELS_DIR"));
    let dir = PathBuf::from(std::env::var_os("DELIA_REAL_CALLS_DIR").expect("set DELIA_REAL_CALLS_DIR"));
    let out = std::env::var_os("DELIA_REAL_CALLS_OUT").map(PathBuf::from);
    let distances: Vec<f32> = std::env::var("DELIA_REAL_CALLS_DISTANCES")
        .unwrap_or_else(|_| "0.4,0.5,0.6,0.7,0.8".into())
        .split(',')
        .map(|d| d.trim().parse().expect("a distance"))
        .collect();
    self_check();

    let mut wavs: Vec<PathBuf> = std::fs::read_dir(&dir)
        .expect("DELIA_REAL_CALLS_DIR is a folder")
        .filter_map(|e| e.ok().map(|e| e.path()))
        .filter(|p| p.extension().is_some_and(|x| x == "wav") && p.with_extension("json").exists())
        .collect();
    wavs.sort();
    for wav in wavs {
        let name = wav.file_stem().unwrap().to_string_lossy().into_owned();
        let truth: serde_json::Value =
            serde_json::from_str(&std::fs::read_to_string(wav.with_extension("json")).unwrap()).unwrap();
        let labelled: Vec<(String, f64, f64)> = truth["turns"]
            .as_array()
            .map(|turns| {
                turns
                    .iter()
                    .map(|t| {
                        (
                            t["speaker"].as_str().unwrap().to_string(),
                            t["startMs"].as_f64().unwrap() / 1000.0,
                            t["endMs"].as_f64().unwrap() / 1000.0,
                        )
                    })
                    .collect()
            })
            .unwrap_or_default();
        let total = delia_audio::wav_len(&wav).expect("a readable WAV");
        let audio_s = total as f64 / RATE;
        for &distance in &distances {
            let parts: RefCell<Vec<(usize, usize)>> = RefCell::new(Vec::new());
            let started = Instant::now();
            let found = diarize_in_parts(
                total,
                part_samples(),
                link_similarity(),
                |offset, len| delia_audio::read_wav_range(&wav, offset, len),
                |part| {
                    let mut turns = diarize_with(&models, part, distance)?;
                    turn_prints(&models, part, &mut turns)?;
                    let merged = merging_fragments(turns.clone(), &fragment_params());
                    parts.borrow_mut().push((voices(&turns).len(), voices(&merged).len()));
                    Ok(turns)
                },
                |_| {},
            )
            .unwrap_or_else(|e| panic!("{name}: {e:?}"));
            let run_s = started.elapsed().as_secs_f64();
            if let Some(out) = &out {
                write_found(out, &name, distance, &found);
            }
            let persons = voices(&found);
            let time = person_time(&found, audio_s);
            let found_s: f64 = time.iter().sum();
            let solid = time.iter().filter(|t| **t >= SOLID * found_s).count();
            let truth_speakers = {
                let mut s: Vec<&str> = labelled.iter().map(|t| t.0.as_str()).collect();
                s.sort_unstable();
                s.dedup();
                s.len()
            };
            let k = truth["knownSpeakers"].as_u64().map_or(truth_speakers, |k| k as usize);
            let mut sorted = time.clone();
            sorted.sort_by(|a, b| b.total_cmp(a));
            let top_k: f64 = sorted.iter().take(k).sum::<f64>() / found_s.max(1e-9);
            let mut line = json!({
                "name": name, "distance": distance, "audioS": round(audio_s), "runS": round(run_s),
                "peakMB": round(peak_mb()), "peakCommitMB": round(peak_commit_mb()), "parts": *parts.borrow(), "persons": persons.len(),
                "solidPersons": solid, "speakers": k, "labelled": !labelled.is_empty(), "topKShare": round(top_k),
            });
            if !labelled.is_empty() {
                let s = score(&labelled, &found, audio_s);
                for (key, value) in [
                    ("rightShare", s.right),
                    ("der", s.der),
                    ("miss", s.miss),
                    ("falseAlarm", s.fa),
                    ("confusion", s.conf),
                    ("scoredS", s.scored_s),
                ] {
                    line[key] = json!(round(value));
                }
                line["overSplit"] = json!(s.over_split);
                line["overMerge"] = json!(s.over_merge);
            }
            println!("RESULT {line}");
        }
    }
}

fn round(x: f64) -> f64 {
    (x * 1000.0).round() / 1000.0
}

fn voices(turns: &[Turn]) -> Vec<String> {
    let mut v: Vec<String> = turns.iter().map(|t| t.speaker.clone()).collect();
    v.sort_unstable();
    v.dedup();
    v
}

fn write_found(out: &Path, name: &str, distance: f32, found: &[Turn]) {
    std::fs::create_dir_all(out).unwrap();
    let turns: Vec<serde_json::Value> = found
        .iter()
        .map(|t| json!({"speaker": t.speaker, "startMs": (t.start * 1000.0).round(), "endMs": (t.end * 1000.0).round()}))
        .collect();
    let path = out.join(format!("{name}@{distance}.json"));
    std::fs::write(path, json!({ "turns": turns }).to_string()).unwrap();
}

fn frame(t: f64) -> usize {
    (t.max(0.0) / FRAME).round() as usize
}

/// One bit per speaker on every 10 ms frame of `end_s` seconds.
fn masks(turns: impl Iterator<Item = (usize, f64, f64)>, end_s: f64) -> Vec<u128> {
    let n = frame(end_s) + 1;
    let mut m = vec![0u128; n];
    for (who, start, end) in turns {
        assert!(who < 128, "at most 128 speakers");
        for f in m.iter_mut().take(frame(end).min(n)).skip(frame(start)) {
            *f |= 1 << who;
        }
    }
    m
}

/// Seconds of found speech per person, in `voices` order.
fn person_time(found: &[Turn], end_s: f64) -> Vec<f64> {
    let names = voices(found);
    let m = masks(
        found.iter().map(|t| (names.binary_search(&t.speaker).unwrap(), t.start, t.end)),
        end_s,
    );
    (0..names.len())
        .map(|p| m.iter().filter(|f| *f & (1 << p) != 0).count() as f64 * FRAME)
        .collect()
}

struct Scored {
    right: f64,
    der: f64,
    miss: f64,
    fa: f64,
    conf: f64,
    scored_s: f64,
    over_split: usize,
    over_merge: usize,
}

fn score(truth: &[(String, f64, f64)], found: &[Turn], end_s: f64) -> Scored {
    let end_s = truth.iter().map(|t| t.2).fold(end_s, f64::max);
    let mut speakers: Vec<&str> = truth.iter().map(|t| t.0.as_str()).collect();
    speakers.sort_unstable();
    speakers.dedup();
    let persons = voices(found);
    let truth_m = masks(
        truth.iter().map(|(s, a, b)| (speakers.binary_search(&s.as_str()).unwrap(), *a, *b)),
        end_s,
    );
    let found_m = masks(
        found.iter().map(|t| (persons.binary_search(&t.speaker).unwrap(), t.start, t.end)),
        end_s,
    );
    let n = truth_m.len();
    // Overlap regions and a collar around every true boundary are not scored.
    let mut scored: Vec<bool> = truth_m.iter().map(|m| m.count_ones() <= 1).collect();
    for (_, a, b) in truth {
        for edge in [*a, *b] {
            for s in scored.iter_mut().take(frame(edge + COLLAR).min(n)).skip(frame(edge - COLLAR)) {
                *s = false;
            }
        }
    }
    // Seconds of each true speaker's scored speech that each person covers.
    let mut cover = vec![vec![0.0f64; persons.len()]; speakers.len()];
    let mut speech = 0.0;
    for f in (0..n).filter(|f| scored[*f] && truth_m[*f].count_ones() == 1) {
        let t = truth_m[f].trailing_zeros() as usize;
        speech += FRAME;
        for (p, c) in cover[t].iter_mut().enumerate() {
            if found_m[f] & (1 << p) != 0 {
                *c += FRAME;
            }
        }
    }
    let mapping = best_mapping(&cover);
    let (mut right, mut miss, mut fa, mut conf) = (0.0, 0.0, 0.0, 0.0);
    for f in (0..n).filter(|f| scored[*f]) {
        let (r, h) = (truth_m[f].count_ones() as i64, found_m[f].count_ones() as i64);
        let correct = (r == 1
            && mapping[truth_m[f].trailing_zeros() as usize].is_some_and(|p| found_m[f] & (1 << p) != 0))
            as i64;
        right += correct as f64 * FRAME;
        miss += (r - h).max(0) as f64 * FRAME;
        fa += (h - r).max(0) as f64 * FRAME;
        conf += (r.min(h) - correct) as f64 * FRAME;
    }
    // A person stands for the true speaker it covers most; a true speaker is found mostly in one person.
    let argmax = |v: &mut dyn Iterator<Item = (usize, f64)>| {
        v.filter(|(_, x)| *x > 0.0).max_by(|a, b| a.1.total_cmp(&b.1)).map(|(i, _)| i)
    };
    let home_of_person: Vec<Option<usize>> = (0..persons.len())
        .map(|p| argmax(&mut (0..speakers.len()).map(|t| (t, cover[t][p]))))
        .collect();
    let home_of_speaker: Vec<Option<usize>> =
        (0..speakers.len()).map(|t| argmax(&mut cover[t].iter().copied().enumerate())).collect();
    let over_split = (0..speakers.len())
        .filter(|t| home_of_person.iter().filter(|h| **h == Some(*t)).count() > 1)
        .count();
    let over_merge = (0..persons.len())
        .filter(|p| home_of_speaker.iter().filter(|h| **h == Some(*p)).count() > 1)
        .count();
    let speech_d = speech.max(1e-9);
    Scored {
        right: right / speech_d,
        der: (miss + fa + conf) / speech_d,
        miss: miss / speech_d,
        fa: fa / speech_d,
        conf: conf / speech_d,
        scored_s: speech,
        over_split,
        over_merge,
    }
}

/// The one-to-one assignment of true speakers to persons that covers the most time, by exhaustive search.
// shortcut: exhaustive over persons per speaker (persons^speakers); fine for the 2-4 speakers here, use the
// Hungarian method for meetings with many more.
fn best_mapping(cover: &[Vec<f64>]) -> Vec<Option<usize>> {
    fn go(t: usize, cover: &[Vec<f64>], used: &mut Vec<bool>, cur: &mut Vec<Option<usize>>, best: &mut (f64, Vec<Option<usize>>)) {
        if t == cover.len() {
            let total: f64 = cur.iter().enumerate().filter_map(|(t, p)| p.map(|p| cover[t][p])).sum();
            if total > best.0 {
                *best = (total, cur.clone());
            }
            return;
        }
        cur.push(None);
        go(t + 1, cover, used, cur, best);
        cur.pop();
        for p in 0..used.len() {
            if !used[p] && cover[t][p] > 0.0 {
                used[p] = true;
                cur.push(Some(p));
                go(t + 1, cover, used, cur, best);
                cur.pop();
                used[p] = false;
            }
        }
    }
    let persons = cover.first().map_or(0, Vec::len);
    let mut best = (-1.0, vec![None; cover.len()]);
    go(0, cover, &mut vec![false; persons], &mut Vec::new(), &mut best);
    best.1
}

/// The process's peak working set so far, in MiB, models included.
fn peak_mb() -> f64 {
    peaks().0
}

/// The process's peak committed private memory so far, in MiB: steadier than the working set, which the OS trims.
fn peak_commit_mb() -> f64 {
    peaks().1
}

fn peaks() -> (f64, f64) {
    #[repr(C)]
    #[derive(Default)]
    struct Counters {
        cb: u32,
        page_fault_count: u32,
        peak_working_set_size: usize,
        working_set_size: usize,
        quota_peak_paged_pool_usage: usize,
        quota_paged_pool_usage: usize,
        quota_peak_non_paged_pool_usage: usize,
        quota_non_paged_pool_usage: usize,
        pagefile_usage: usize,
        peak_pagefile_usage: usize,
    }
    #[link(name = "kernel32")]
    unsafe extern "system" {
        fn GetCurrentProcess() -> isize;
        fn K32GetProcessMemoryInfo(process: isize, counters: *mut Counters, cb: u32) -> i32;
    }
    let mut c = Counters { cb: size_of::<Counters>() as u32, ..Default::default() };
    // SAFETY: a valid pseudo-handle and a correctly sized, writable struct.
    let ok = unsafe { K32GetProcessMemoryInfo(GetCurrentProcess(), &mut c, c.cb) };
    let mb = |bytes: usize| if ok == 0 { f64::NAN } else { bytes as f64 / 1_048_576.0 };
    (mb(c.peak_working_set_size), mb(c.peak_pagefile_usage))
}

/// The scorer on two hand-made cases, so a wrong number is not a scoring bug.
fn self_check() {
    let turn = |s: &str, a: f64, b: f64| Turn { speaker: s.into(), start: a, end: b, print: None };
    let truth = vec![("A".to_string(), 0.0, 10.0), ("B".to_string(), 10.0, 20.0)];
    // B split in two persons: A right, half of B right (collars trim 0.25 s at each true boundary).
    let s = score(&truth, &[turn("X", 0.0, 10.0), turn("Y", 10.0, 15.0), turn("Z", 15.0, 20.0)], 20.0);
    assert!((s.right - 0.75).abs() < 1e-6 && (s.der - 0.25).abs() < 1e-6, "split case: {} {}", s.right, s.der);
    assert_eq!((s.over_split, s.over_merge), (1, 0));
    // A and B merged into one person.
    let s = score(&truth, &[turn("X", 0.0, 20.0)], 20.0);
    assert!((s.right - 0.5).abs() < 1e-6 && (s.der - 0.5).abs() < 1e-6, "merge case: {} {}", s.right, s.der);
    assert_eq!((s.over_split, s.over_merge), (0, 1));
    // Overlap is not scored; found speech in a true pause is a false alarm.
    let truth = vec![("A".to_string(), 0.0, 10.0), ("B".to_string(), 5.0, 15.0)];
    let s = score(&truth, &[turn("X", 0.0, 5.0), turn("Y", 10.0, 20.0)], 20.0);
    assert!((s.right - 1.0).abs() < 1e-6 && s.fa > 4.0 / 9.5, "overlap case: {} {}", s.right, s.fa);
}
