// Spec: docs/specs/speech.md
//! The stretches of a chunk that are Chinese (R13). Parakeet has no Chinese and writes such a stretch as words of a
//! European language it is unsure of, or as nothing; SenseVoice reads each of those again and says what language it is.
//! This file holds the rule; `engine.rs` runs the two models.

use crate::{SAMPLE_RATE, samples, seconds};
use delia_core::text::is_cjk;
use serde::Deserialize;
use std::ops::Range;

/// `chinese` of `shared/config/speech.json` (R13).
#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
pub(crate) struct ChineseCfg {
    pub(crate) set: String,
    pub(crate) pause_seconds: f64,
    pub(crate) quiet_share: f32,
    pub(crate) quiet_level: f32,
    pub(crate) sure: f32,
    pub(crate) min_seconds: f64,
    pub(crate) margin_seconds: f64,
    pub(crate) min_letters: usize,
    pub(crate) letters_per_second: f64,
}

/// The frame the level is read in: 20 ms.
const FRAME: usize = SAMPLE_RATE as usize / 50;

/// R13: the stretches of sound of `chunk`, in samples, between pauses longer than `pauseSeconds`. A frame is sound when
/// its level is over `quietShare` of the chunk's loud level, its 95th percentile, and over `quietLevel`.
pub(crate) fn stretches(chunk: &[f32], cfg: &ChineseCfg) -> Vec<Range<usize>> {
    let levels: Vec<f32> = chunk
        .chunks(FRAME)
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
        let (start, end) = (i * FRAME, ((i + 1) * FRAME).min(chunk.len()));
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
    use std::ops::Range;

    /// Sound of `level` for each `(seconds, level)`.
    fn sound(parts: &[(f64, f32)]) -> Vec<f32> {
        parts
            .iter()
            .flat_map(|&(s, level)| {
                (0..samples(s)).map(move |i| if i % 2 == 0 { level } else { -level })
            })
            .collect()
    }

    fn at(from: f64, to: f64) -> Range<usize> {
        samples(from)..samples(to)
    }

    fn tokens(list: &[&str]) -> Vec<String> {
        list.iter().map(|t| t.to_string()).collect()
    }

    // spec: speech R13
    #[test]
    fn a_chunk_is_split_at_its_pauses() {
        let cfg = &config().chinese;
        let chunk = sound(&[
            (0.5, 0.0),
            (1.0, 0.3),
            (0.2, 0.001),
            (1.0, 0.3),
            (0.6, 0.001),
            (2.0, 0.2),
        ]);
        assert_eq!(stretches(&chunk, cfg), [at(0.5, 2.7), at(3.3, 5.3)]);
        assert!(stretches(&sound(&[(3.0, 0.001)]), cfg).is_empty(), "a hum");
        assert!(stretches(&[], cfg).is_empty());
    }

    // spec: speech R13
    #[test]
    fn a_stretch_with_unsure_words_or_none_is_read_again() {
        let cfg = &config().chinese;
        let three = [at(0.0, 2.0), at(3.0, 5.0), at(6.0, 8.0)];
        let (sure, not) = (0.95f32.ln(), 0.4f32.ln());
        // English, then what Parakeet made of Chinese: a word started in it keeps the token that goes on it.
        let toks = tokens(&["▁so", "▁we", "▁dja", "ka", "▁okay"]);
        let times = [0.5, 1.0, 3.5, 5.9, 6.5];
        assert_eq!(
            unsure(
                samples(9.0),
                &three,
                &toks,
                &times,
                &[sure, sure, not, sure, sure],
                cfg
            ),
            [Unsure {
                range: at(2.9, 5.1),
                tokens: vec![2, 3],
            }]
        );
        // No word at all for the last two: one part.
        assert_eq!(
            unsure(
                samples(8.0),
                &three,
                &toks[..2],
                &times[..2],
                &[sure, sure],
                cfg
            ),
            [Unsure {
                range: at(2.9, 8.0),
                tokens: vec![],
            }]
        );
        assert!(
            unsure(
                samples(2.0),
                &three[..1],
                &toks[..2],
                &times,
                &[sure, sure],
                cfg
            )
            .is_empty()
        );
        assert!(
            unsure(samples(2.0), &three[..1], &toks[..2], &times, &[], cfg).is_empty(),
            "words with no probabilities are left as they are"
        );
        assert!(
            unsure(samples(1.0), &[at(0.0, 0.3)], &[], &[], &[], cfg).is_empty(),
            "a click"
        );
    }

    // spec: speech R13
    #[test]
    fn only_dense_chinese_text_said_to_be_chinese_is_taken() {
        let cfg = &config().chinese;
        assert!(is_chinese("<|zh|>", "我们查过了。", samples(1.5), cfg));
        assert!(is_chinese("<|yue|>", "好呀", samples(0.7), cfg));
        assert!(!is_chinese("<|en|>", "我们查过了。", samples(1.5), cfg));
        assert!(!is_chinese("<|ja|>", "我们查过了。", samples(1.5), cfg));
        assert!(
            !is_chinese("<|zh|>", "嗯。", samples(0.4), cfg),
            "one sound"
        );
        assert!(!is_chinese("<|zh|>", "你好", samples(3.0), cfg), "a noise");
        assert!(!is_chinese("<|zh|>", "Okay.", samples(0.5), cfg));
    }
}
