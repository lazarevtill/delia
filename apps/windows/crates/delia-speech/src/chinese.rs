// Spec: docs/specs/speech.md
//! The stretches of a chunk that are Chinese (R13). Parakeet has no Chinese and writes such a stretch as words of a
//! European language it is unsure of, or as nothing; SenseVoice reads each of those again and says what language it is.
//! This file holds the rule; `engine.rs` runs the two models.

use crate::{samples, seconds};
use delia_core::text::is_cjk;
use serde::Deserialize;
use std::ops::Range;

/// `chinese` of `shared/config/speech.json` (R13).
#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
pub(crate) struct ChineseCfg {
    pub(crate) set: String,
    pub(crate) frame_seconds: f64,
    pub(crate) pause_seconds: f64,
    pub(crate) quiet_share: f32,
    pub(crate) quiet_level: f32,
    pub(crate) sure: f32,
    pub(crate) min_seconds: f64,
    pub(crate) margin_seconds: f64,
    pub(crate) min_letters: usize,
    pub(crate) letters_per_second: f64,
}

/// R13: the stretches of sound of `chunk`, in samples, between pauses longer than `pauseSeconds`. A frame of `frameSeconds` is sound when
/// its level is over `quietShare` of the chunk's loud level, its 95th percentile, and over `quietLevel`.
pub(crate) fn stretches(chunk: &[f32], cfg: &ChineseCfg) -> Vec<Range<usize>> {
    let frame = samples(cfg.frame_seconds);
    let levels: Vec<f32> = chunk
        .chunks(frame)
        .map(|frame| (frame.iter().map(|s| s * s).sum::<f32>() / frame.len() as f32).sqrt())
        .collect();
    let mut sorted = levels.clone();
    sorted.sort_by(f32::total_cmp);
    let Some(loud) = sorted.get(sorted.len() * 95 / 100) else {
        return Vec::new();
    };
    let quiet = (loud * cfg.quiet_share).max(cfg.quiet_level);
    let pause = samples(cfg.pause_seconds);
    let mut out: Vec<Range<usize>> = Vec::new();
    for (i, _) in levels
        .iter()
        .enumerate()
        .filter(|(_, level)| **level > quiet)
    {
        let (start, end) = (i * frame, ((i + 1) * frame).min(chunk.len()));
        match out.last_mut() {
            Some(last) if start - last.end <= pause => last.end = end,
            _ => out.push(start..end),
        }
    }
    out
}

/// R13: the stretch each token is said in: the one nearest to its time, or the one of the token before it when it goes
/// on that token's word, so no word is ever split.
fn stretch_of_tokens(tokens: &[String], times: &[f32], stretches: &[Range<usize>]) -> Vec<usize> {
    let mut out: Vec<usize> = Vec::with_capacity(tokens.len());
    for (i, token) in tokens.iter().enumerate() {
        let starts = token.starts_with([' ', '▁']);
        let at = match out.last() {
            Some(&before) if !starts => before,
            _ => {
                let at = samples(f64::from(times.get(i).copied().unwrap_or(0.0)).max(0.0));
                let away =
                    |s: &Range<usize>| s.start.saturating_sub(at).max(at.saturating_sub(s.end));
                (0..stretches.len())
                    .min_by_key(|&k| away(&stretches[k]))
                    .unwrap_or(0)
            }
        };
        out.push(at);
    }
    out
}

/// A part of a chunk to read again: its samples, and the tokens Parakeet gave in it.
#[derive(Debug, PartialEq)]
pub(crate) struct Unsure {
    pub(crate) range: Range<usize>,
    pub(crate) tokens: Vec<usize>,
}

/// R13: the parts of a chunk Parakeet is unsure of, neighbouring stretches as one, each with `marginSeconds` around it
/// and at least `minSeconds` of sound: a stretch it gave no token for, or whose tokens' mean log-probability is under
/// that of `sure`. With no probabilities at all, only the stretches without a token.
pub(crate) fn unsure(
    len: usize,
    stretches: &[Range<usize>],
    tokens: &[String],
    times: &[f32],
    log_probs: &[f32],
    cfg: &ChineseCfg,
) -> Vec<Unsure> {
    let of = stretch_of_tokens(tokens, times, stretches);
    let mut runs: Vec<(Range<usize>, usize)> = Vec::new();
    for (k, stretch) in stretches.iter().enumerate() {
        let own = || of.iter().enumerate().filter(move |(_, at)| **at == k);
        let known: Vec<f32> = own()
            .filter_map(|(i, _)| log_probs.get(i).copied())
            .collect();
        let sure = own().next().is_some()
            && (known.is_empty()
                || known.iter().sum::<f32>() / known.len() as f32 >= cfg.sure.ln());
        if sure {
            continue;
        }
        match runs.last_mut() {
            Some((run, sound)) if run.end == k => {
                run.end = k + 1;
                *sound += stretch.len();
            }
            _ => runs.push((k..k + 1, stretch.len())),
        }
    }
    let margin = samples(cfg.margin_seconds);
    runs.into_iter()
        .filter(|(_, sound)| *sound >= samples(cfg.min_seconds))
        .map(|(run, _)| Unsure {
            range: stretches[run.start].start.saturating_sub(margin)
                ..(stretches[run.end - 1].end + margin).min(len),
            tokens: (0..of.len()).filter(|&i| run.contains(&of[i])).collect(),
        })
        .collect()
}

/// R13: whether what SenseVoice read in `len` samples is Chinese: it says Mandarin or Cantonese, and wrote at least
/// `minLetters` Chinese characters, `lettersPerSecond` or more, as speech does and a noise does not.
pub(crate) fn is_chinese(lang: &str, text: &str, len: usize, cfg: &ChineseCfg) -> bool {
    let letters = text.chars().filter(|&c| is_cjk(c)).count();
    matches!(lang, "<|zh|>" | "<|yue|>")
        && letters >= cfg.min_letters
        && letters as f64 >= cfg.letters_per_second * seconds(len)
}

#[cfg(test)]
mod tests {
    use super::{Unsure, is_chinese, stretches, unsure};
    use crate::{config, samples};
    use serde::Deserialize;
    use std::ops::Range;

    #[derive(Deserialize)]
    struct Fixture {
        stretches: Vec<Split>,
        unsure: Vec<Heard>,
        chinese: Vec<Read>,
    }

    #[derive(Deserialize)]
    struct Split {
        name: String,
        sound: Vec<(f64, f32)>,
        stretches: Vec<(f64, f64)>,
    }

    #[derive(Deserialize)]
    struct Heard {
        name: String,
        length: f64,
        stretches: Vec<(f64, f64)>,
        tokens: Vec<String>,
        times: Vec<f32>,
        confidence: Vec<f32>,
        unsure: Vec<Part>,
    }

    #[derive(Deserialize)]
    struct Part {
        range: (f64, f64),
        tokens: Vec<usize>,
    }

    #[derive(Deserialize)]
    struct Read {
        name: String,
        language: String,
        text: String,
        seconds: f64,
        chinese: bool,
    }

    fn fixture() -> Fixture {
        serde_json::from_str(include_str!(
            "../../../../../shared/fixtures/chinese/cases.json"
        ))
        .unwrap()
    }

    fn at(&(from, to): &(f64, f64)) -> Range<usize> {
        samples(from)..samples(to)
    }

    // spec: speech R13
    #[test]
    fn a_chunk_is_split_at_its_pauses() {
        for case in fixture().stretches {
            let chunk: Vec<f32> = case
                .sound
                .iter()
                .flat_map(|&(s, level)| {
                    (0..samples(s)).map(move |i| if i % 2 == 0 { level } else { -level })
                })
                .collect();
            let want: Vec<_> = case.stretches.iter().map(at).collect();
            assert_eq!(stretches(&chunk, &config().chinese), want, "{}", case.name);
        }
    }

    // spec: speech R13
    #[test]
    fn a_stretch_with_unsure_words_or_none_is_read_again() {
        for case in fixture().unsure {
            let found = unsure(
                samples(case.length),
                &case.stretches.iter().map(at).collect::<Vec<_>>(),
                &case.tokens,
                &case.times,
                &case.confidence.iter().map(|c| c.ln()).collect::<Vec<_>>(),
                &config().chinese,
            );
            let want: Vec<Unsure> = case
                .unsure
                .into_iter()
                .map(|part| Unsure {
                    range: at(&part.range),
                    tokens: part.tokens,
                })
                .collect();
            assert_eq!(found, want, "{}", case.name);
        }
    }

    // spec: speech R13
    #[test]
    fn only_dense_chinese_text_said_to_be_chinese_is_taken() {
        for case in fixture().chinese {
            assert_eq!(
                is_chinese(
                    &case.language,
                    &case.text,
                    samples(case.seconds),
                    &config().chinese
                ),
                case.chinese,
                "{}",
                case.name
            );
        }
    }
}
