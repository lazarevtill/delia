// Spec: docs/specs/speech.md
// Ported from Coucou windows/src-tauri/src/speech/audio.rs (77cca6f). MIT License, Copyright (c) 2026 Louis Raillé.
// Ported from Coucou windows/src-tauri/src/speech/mod.rs (77cca6f). MIT License, Copyright (c) 2026 Louis Raillé.
//! Long audio cut into the chunks a model takes at once (R2), the chunks of digital silence (R3), and a short chunk
//! padded for the model (R4).

use crate::{EngineKind, config};
use std::borrow::Cow;
use std::io;

/// A stretch of the recording, in samples. `silent` when every sample is exactly 0.0.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Chunk {
    pub offset: usize,
    pub len: usize,
    pub silent: bool,
}

/// The chunks `kind` decodes, with the silent ones marked (R2, R3).
pub fn plan_chunks(samples: &[f32], kind: EngineKind) -> Vec<Chunk> {
    plan(
        samples.len(),
        crate::samples(kind.max_chunk_seconds()),
        |offset, len| Ok(Cow::Borrowed(&samples[offset..offset + len])),
    )
    .expect("a slice reads whole")
}

/// The chunks `kind` decodes of `total` samples that `read(offset, len)` gives, read one chunk's worth at a time, so
/// a long recording is never held whole (R2, R3). A failed read, or one that comes back short, is an error.
pub fn plan_chunks_from(
    total: usize,
    kind: EngineKind,
    mut read: impl FnMut(usize, usize) -> io::Result<Vec<f32>>,
) -> io::Result<Vec<Chunk>> {
    plan(
        total,
        crate::samples(kind.max_chunk_seconds()),
        |offset, len| read(offset, len).map(Cow::Owned),
    )
}

/// R2, R3: the chunks of at most `max` samples of `total`, each read once through `read`.
fn plan<'a>(
    total: usize,
    max: usize,
    mut read: impl FnMut(usize, usize) -> io::Result<Cow<'a, [f32]>>,
) -> io::Result<Vec<Chunk>> {
    let max = max.max(1);
    let mut out = Vec::new();
    let mut start = 0;
    while start < total {
        let want = max.min(total - start);
        let part = read(start, want)?;
        if part.len() != want {
            return Err(io::ErrorKind::UnexpectedEof.into());
        }
        let len = if total - start <= max {
            want
        } else {
            cut(&part)
        };
        out.push(Chunk {
            offset: start,
            len,
            // Only exact digital silence: a threshold would also drop quiet speech.
            silent: part[..len].iter().all(|&s| s == 0.0),
        });
        start += len;
    }
    Ok(out)
}

/// R2: where the chunk whose first `part.len()` samples are `part` ends, when more audio follows: the middle of the
/// quietest `quietWindowSeconds` window in the last `searchSeconds` of `part`.
fn cut(part: &[f32]) -> usize {
    let cut = &config().cut;
    // At least 2 samples, so every cut falls after the chunk's start and the planner always moves on.
    let window = crate::samples(cut.quiet_window_seconds).max(2);
    let limit = part.len();
    let mut best = limit;
    let mut best_energy = f64::MAX;
    let mut at = limit - crate::samples(cut.search_seconds).min(limit);
    while at + window <= limit {
        let energy: f64 = part[at..at + window]
            .iter()
            .map(|&s| f64::from(s) * f64::from(s))
            .sum();
        if energy < best_energy {
            best_energy = energy;
            best = at + window / 2;
        }
        at += window / 2;
    }
    best
}

/// R4: a chunk shorter than `min` samples, padded with digital silence to `min`. A few samples would abort the
/// process inside the model, which needs at least one feature frame.
pub(crate) fn padded(chunk: &[f32], min: usize) -> Cow<'_, [f32]> {
    if chunk.len() >= min {
        return Cow::Borrowed(chunk);
    }
    let mut input = chunk.to_vec();
    input.resize(min, 0.0);
    Cow::Owned(input)
}

#[cfg(test)]
mod tests {
    use super::{Chunk, padded, plan, plan_chunks, plan_chunks_from};
    use crate::{EngineKind, SAMPLE_RATE};
    use std::borrow::Cow;

    const RATE: usize = SAMPLE_RATE as usize;

    fn tone(seconds: f64) -> Vec<f32> {
        (0..(RATE as f64 * seconds) as usize)
            .map(|i| {
                (2.0 * std::f64::consts::PI * 300.0 * i as f64 / RATE as f64).sin() as f32 * 0.5
            })
            .collect()
    }

    #[test]
    fn long_audio_is_cut_in_the_quiet() {
        // spec: speech R2
        let mut samples = tone(25.0);
        samples.extend(vec![0.0; RATE]); // a pause from 25 s to 26 s
        samples.extend(tone(20.0));
        let parts = split_for_model(&samples, 28.0);
        assert_eq!(parts.len(), 2);
        let cut = parts[1].0 as f64 / RATE as f64;
        assert!((25.0..=26.0).contains(&cut), "cut at {cut}");
        assert_eq!(parts.iter().map(|p| p.1).sum::<usize>(), samples.len());
        assert_eq!(split_for_model(&samples[..1000], 28.0), [(0, 1000)]);
    }

    /// R2: the audio as (offset, len) stretches of at most `max_seconds`, as any engine's chunks are cut.
    fn split_for_model(samples: &[f32], max_seconds: f64) -> Vec<(usize, usize)> {
        plan(samples.len(), crate::samples(max_seconds), |offset, len| {
            Ok(Cow::Borrowed(&samples[offset..offset + len]))
        })
        .unwrap()
        .into_iter()
        .map(|chunk| (chunk.offset, chunk.len))
        .collect()
    }

    /// Speech-like noise whose loudness changes every 0.37 s, so every cut lands somewhere different.
    fn noise(len: usize) -> Vec<f32> {
        let mut seed = 20_261_102u32;
        (0..len)
            .map(|i| {
                seed = seed.wrapping_mul(1_664_525).wrapping_add(1_013_904_223);
                let level = 0.05 + ((i / (RATE * 37 / 100)) % 7) as f32 * 0.05;
                (seed >> 8) as f32 / (1u32 << 24) as f32 * 2.0 * level - level
            })
            .collect()
    }

    #[test]
    fn chunks_cover_the_audio_exactly() {
        // spec: speech R2
        let samples = noise(RATE * 100);
        for max in [28.0, 20.0, 15.0] {
            let parts = split_for_model(&samples, max);
            assert!(parts.len() >= (100.0 / max).ceil() as usize);
            let mut next = 0;
            for &(offset, len) in &parts {
                assert_eq!(offset, next, "no gap and no overlap at {max} s");
                assert!(
                    len > 0 && len <= (max * RATE as f64) as usize,
                    "{len} samples at {max} s"
                );
                next = offset + len;
            }
            assert_eq!(next, samples.len());
        }
        assert!(split_for_model(&[], 28.0).is_empty());
        assert_eq!(
            split_for_model(&samples[..RATE * 28], 28.0),
            [(0, RATE * 28)]
        );
    }

    #[test]
    fn chunks_planned_through_a_reader_match_and_read_one_chunk_at_a_time() {
        // spec: speech R2 R3
        let mut samples = noise(RATE * 100);
        samples[RATE * 30..RATE * 90].fill(0.0);
        for kind in [EngineKind::Parakeet, EngineKind::GigaAm] {
            let most = (kind.max_chunk_seconds() * RATE as f64) as usize;
            let mut reads = Vec::new();
            let planned = plan_chunks_from(samples.len(), kind, |offset, len| {
                reads.push(len);
                Ok(samples[offset..offset + len].to_vec())
            })
            .unwrap();
            assert_eq!(planned, plan_chunks(&samples, kind));
            assert!(planned.iter().any(|c| c.silent));
            assert!(reads.iter().all(|&len| len <= most), "{reads:?}");
        }
        // A read that comes back short, as from a WAV that shrank, is an error and not a shorter plan.
        let short = plan_chunks_from(samples.len(), EngineKind::Parakeet, |offset, len| {
            Ok(samples[offset..offset + len / 2].to_vec())
        });
        assert_eq!(short.unwrap_err().kind(), std::io::ErrorKind::UnexpectedEof);
    }

    #[test]
    fn only_exact_digital_silence_is_silent() {
        // spec: speech R3
        let mut samples = vec![0.0; RATE * 80];
        // Quiet audio at the very end must still reach the recognizer.
        let tail = samples.len() - RATE;
        samples[tail..].fill(0.00001);
        let chunks = plan_chunks(&samples, EngineKind::Parakeet);
        assert!(chunks.len() >= 3);
        let (last, rest) = chunks.split_last().unwrap();
        assert!(rest.iter().all(|c| c.silent), "{rest:?}");
        assert!(!last.silent);
        assert!(last.offset < tail && last.offset + last.len == samples.len());
        assert_eq!(
            plan_chunks(&[0.0, 0.00001, 0.0], EngineKind::Parakeet),
            [Chunk {
                offset: 0,
                len: 3,
                silent: false
            }]
        );
        assert_eq!(
            plan_chunks(&[0.0, -0.0, 0.0], EngineKind::Parakeet),
            [Chunk {
                offset: 0,
                len: 3,
                silent: true
            }]
        );
    }

    #[test]
    fn a_short_final_stretch_is_padded_not_dropped() {
        // spec: speech R4
        // The quietest window sits just before the end, so the cut leaves a 0.15 s tail.
        let mut samples = vec![0.1; RATE * 28 + RATE / 10];
        samples[RATE * 28 - RATE / 10..RATE * 28].fill(0.0);
        let chunks = plan_chunks(&samples, EngineKind::Parakeet);
        assert_eq!(chunks.len(), 2);
        let tail = &chunks[1];
        assert!(!tail.silent && tail.len < RATE / 4, "{tail:?}");
        let audio = &samples[tail.offset..tail.offset + tail.len];
        let input = padded(audio, RATE / 4);
        assert_eq!(input.len(), RATE / 4);
        assert_eq!(&input[..audio.len()], audio);
        assert!(input[audio.len()..].iter().all(|&s| s == 0.0));
        let long = vec![0.1; RATE];
        assert_eq!(&*padded(&long, RATE / 4), &long[..]);
    }
}
