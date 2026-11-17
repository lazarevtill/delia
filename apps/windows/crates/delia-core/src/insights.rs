// Spec: docs/specs/insights.md
//! Speaker insights (R1): each speaker's share of the talk, talk time, longest monologue, pace and questions, and the
//! runs of their talk, from a note's transcript lines.

use crate::note::Line;

/// `shared/config/insights.json`.
#[derive(Clone, Copy, Debug)]
pub struct Limits {
    pub monologue_gap_ms: u64,
    pub min_pace_seconds: u64,
    pub fast_wpm: u64,
}

/// R1: one speaker's insights.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct SpeakerInsight {
    pub speaker: String,
    pub talk_ms: u64,
    /// Whole percent of all the talk.
    pub share: u64,
    pub words: u64,
    /// Words a minute; none with less than `min_pace_seconds` of talk.
    pub wpm: Option<u64>,
    pub fast: bool,
    pub longest_ms: u64,
    pub questions: u64,
    /// The runs of the speaker's talk, `[start, end]` in ms from the start of the recording.
    pub segments: Vec<[u64; 2]>,
}

/// R1: the insights of each speaker with a line, most talk first, then in the order the speakers first speak.
pub fn insights(lines: &[Line], limits: Limits) -> Vec<SpeakerInsight> {
    let mut ordered: Vec<&Line> = lines.iter().collect();
    ordered.sort_by_key(|line| line.start_ms);
    let mut all: Vec<SpeakerInsight> = Vec::new();
    // The run going on: the speaker's index in `all`, its start and its end.
    let mut run: Option<(usize, u64, u64)> = None;
    let close = |all: &mut Vec<SpeakerInsight>, run: Option<(usize, u64, u64)>| {
        if let Some((at, start, end)) = run {
            all[at].segments.push([start, end]);
            all[at].longest_ms = all[at].longest_ms.max(end - start);
        }
    };
    for line in ordered {
        let at = match all.iter().position(|it| it.speaker == line.speaker) {
            Some(at) => at,
            None => {
                all.push(SpeakerInsight {
                    speaker: line.speaker.clone(),
                    talk_ms: 0,
                    share: 0,
                    words: 0,
                    wpm: None,
                    fast: false,
                    longest_ms: 0,
                    questions: 0,
                    segments: Vec::new(),
                });
                all.len() - 1
            }
        };
        let end = line.end_ms.max(line.start_ms);
        all[at].talk_ms += end - line.start_ms;
        all[at].words += line
            .text
            .split_whitespace()
            .filter(|word| word.chars().any(char::is_alphanumeric))
            .count() as u64;
        all[at].questions += questions(&line.text);
        match &mut run {
            Some((who, _, run_end))
                if *who == at
                    && line.start_ms.saturating_sub(*run_end) <= limits.monologue_gap_ms =>
            {
                *run_end = (*run_end).max(end);
            }
            _ => {
                close(&mut all, run);
                run = Some((at, line.start_ms, end));
            }
        }
    }
    close(&mut all, run);
    let total: u64 = all.iter().map(|it| it.talk_ms).sum();
    for it in &mut all {
        it.share = if total == 0 {
            0
        } else {
            (100.0 * it.talk_ms as f64 / total as f64).round() as u64
        };
        if it.talk_ms >= limits.min_pace_seconds * 1000 {
            let wpm = (it.words as f64 / (it.talk_ms as f64 / 60_000.0)).round() as u64;
            it.wpm = Some(wpm);
            it.fast = wpm > limits.fast_wpm;
        }
    }
    // A stable sort keeps the order of first speech among equal talk.
    all.sort_by_key(|it| std::cmp::Reverse(it.talk_ms));
    all
}

/// R1: the runs of `?` or `？` in `text`.
fn questions(text: &str) -> u64 {
    let mut count = 0;
    let mut in_run = false;
    for c in text.chars() {
        let mark = c == '?' || c == '？';
        if mark && !in_run {
            count += 1;
        }
        in_run = mark;
    }
    count
}
