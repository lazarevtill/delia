// Spec: docs/specs/voice-prints.md
// Ported from Coucou windows/src-tauri/src/notes/builder.rs (77cca6f). MIT License, Copyright (c) 2026 Louis Raillé.
//! Voice prints: which part of a turn a print is taken from and when an embedding makes one (R1), a voice's centroid
//! (R3), the merging of a call's fragment voices into its solid ones (R2, R5), the print as a note stores it (R4), the
//! voices of a long source diarized in parts joined into persons (R6), and alike persons merged into one (R10).

use crate::transcript::{Turn, distance};
use std::collections::{BTreeMap, HashMap, HashSet};

/// R2: when a voice is solid, from `shared/config/speech.json`.
#[derive(Clone, Debug, PartialEq)]
pub struct FragmentParams {
    pub longest_s: f64,
    pub total_s: f64,
    pub share: f64,
}

/// `v` scaled to unit length; a zero vector stays as it is.
pub fn unit(v: &[f32]) -> Vec<f32> {
    let norm = v.iter().map(|x| f64::from(*x).powi(2)).sum::<f64>().sqrt();
    if norm == 0.0 {
        return v.to_vec();
    }
    v.iter().map(|x| (f64::from(*x) / norm) as f32).collect()
}

/// R1: the part of a turn its print is taken from, as (start, end) in seconds: its first `print_max_s` at most; `None`
/// for a turn shorter than `min_print_s`.
pub fn print_span(turn: &Turn, min_print_s: f64, print_max_s: f64) -> Option<(f64, f64)> {
    (length(turn) >= min_print_s).then(|| (turn.start, turn.end.min(turn.start + print_max_s)))
}

/// R1: an embedding as a print, scaled to unit length; `None` when a component is not a finite number, which the
/// embedding model can give, so the turn counts as unprinted.
pub fn print_of(embedding: &[f32]) -> Option<Vec<f32>> {
    embedding
        .iter()
        .all(|x| x.is_finite())
        .then(|| unit(embedding))
}

fn length(turn: &Turn) -> f64 {
    (turn.end - turn.start).max(0.0)
}

fn cosine(a: &[f32], b: &[f32]) -> f64 {
    unit(a)
        .iter()
        .zip(unit(b))
        .map(|(x, y)| f64::from(*x) * f64::from(y))
        .sum()
}

/// R3: the mean of the voice's turn prints, weighted by turn length and scaled to unit length; `None` when no turn of
/// the voice has a print.
pub fn centroid(turns: &[Turn], speaker: &str) -> Option<Vec<f32>> {
    let mut sum: Option<Vec<f64>> = None;
    for turn in turns.iter().filter(|t| t.speaker == speaker) {
        let Some(print) = &turn.print else {
            continue;
        };
        let total = sum.get_or_insert_with(|| vec![0.0; print.len()]);
        for (t, p) in total.iter_mut().zip(print) {
            *t += length(turn) * f64::from(*p);
        }
    }
    sum.map(|total| unit(&total.iter().map(|x| *x as f32).collect::<Vec<_>>()))
}

/// R2, R5: each turn of a voice that is not solid moves to a solid voice, by print against the solid voices'
/// centroids when it can, otherwise to the solid voice whose turn is nearest in time. Nothing moves when no voice, or
/// every voice, is solid. Turn times never change.
pub fn merging_fragments(turns: Vec<Turn>, params: &FragmentParams) -> Vec<Turn> {
    // (total, longest) per voice, in name order so ties always go the same way.
    let mut voices: BTreeMap<&str, (f64, f64)> = BTreeMap::new();
    for turn in &turns {
        let voice = voices.entry(&turn.speaker).or_default();
        voice.0 += length(turn);
        voice.1 = voice.1.max(length(turn));
    }
    let all: f64 = voices.values().map(|(total, _)| total).sum();
    let solid: Vec<&str> = voices
        .iter()
        .filter(|(_, (total, longest))| {
            *longest >= params.longest_s || *total >= params.total_s.max(all * params.share)
        })
        .map(|(voice, _)| *voice)
        .collect();
    if solid.is_empty() || solid.len() == voices.len() {
        return turns;
    }
    let centroids: Option<Vec<(&str, Vec<f32>)>> = solid
        .iter()
        .map(|voice| centroid(&turns, voice).map(|c| (*voice, c)))
        .collect();
    let moved: Vec<String> = turns
        .iter()
        .map(|turn| {
            if solid.contains(&turn.speaker.as_str()) {
                return turn.speaker.clone();
            }
            if let (Some(print), Some(centroids)) = (&turn.print, &centroids) {
                let mut best: Option<(&str, f64)> = None;
                for (voice, c) in centroids {
                    let score = cosine(print, c);
                    if best.is_none_or(|(_, top)| score > top) {
                        best = Some((voice, score));
                    }
                }
                if let Some((voice, _)) = best {
                    return voice.to_string();
                }
            }
            let mid = (turn.start + turn.end) / 2.0;
            turns
                .iter()
                .filter(|t| solid.contains(&t.speaker.as_str()))
                .min_by(|a, b| distance(mid, a).total_cmp(&distance(mid, b)))
                .map_or_else(|| turn.speaker.clone(), |t| t.speaker.clone())
        })
        .collect();
    turns
        .into_iter()
        .zip(moved)
        .map(|(mut turn, speaker)| {
            turn.speaker = speaker;
            turn
        })
        .collect()
}

/// R6: the turns of a source diarized in parts, each part's voices already merged (R2), as one list with one voice per
/// person, named `<part>:<voice>` after the part it first speaks in. Part by part, each voice with a centroid joins the
/// earlier voice whose centroid over all its turns so far is most alike, when their cosine is at least
/// `min_similarity`: pairs are taken most alike first, ties by name, and an earlier voice takes at most one voice of
/// each part, which the diarizer already told apart. Any other voice is a person of its own. Turn times and prints
/// never change.
pub fn linking_parts(parts: Vec<Vec<Turn>>, min_similarity: f64) -> Vec<Turn> {
    let names = |turns: &[Turn]| {
        let mut names: Vec<String> = turns.iter().map(|t| t.speaker.clone()).collect();
        names.sort_unstable();
        names.dedup();
        names
    };
    let mut all: Vec<Turn> = Vec::new();
    for (index, part) in parts.into_iter().enumerate() {
        let (voices, earlier) = (names(&part), names(&all));
        let earlier: Vec<(&String, Vec<f32>)> = earlier
            .iter()
            .filter_map(|e| centroid(&all, e).map(|c| (e, c)))
            .collect();
        let mut pairs: Vec<(f64, &String, &String)> = Vec::new();
        for voice in &voices {
            let Some(c) = centroid(&part, voice) else {
                continue;
            };
            for (e, ec) in &earlier {
                let score = cosine(&c, ec);
                if score >= min_similarity {
                    pairs.push((score, voice, e));
                }
            }
        }
        pairs.sort_by(|a, b| {
            b.0.total_cmp(&a.0)
                .then_with(|| a.1.cmp(b.1))
                .then_with(|| a.2.cmp(b.2))
        });
        let mut joined: HashMap<String, String> = HashMap::new();
        let mut taken: HashSet<&String> = HashSet::new();
        for (_, voice, e) in pairs {
            if !joined.contains_key(voice) && taken.insert(e) {
                joined.insert(voice.clone(), e.clone());
            }
        }
        for mut turn in part {
            turn.speaker = joined
                .get(&turn.speaker)
                .cloned()
                .unwrap_or_else(|| format!("{index}:{}", turn.speaker));
            all.push(turn);
        }
    }
    all
}

/// R10: persons whose centroids are at least `min_similarity` alike are one person, as the diarizer can split one voice
/// into several on a call's own sound. The most alike pair goes first, ties by name, the name that sorts first is kept,
/// and the merged person's centroid is taken again from all its turns before the next pair, until no two persons are
/// that alike. A person with no centroid is never merged. Turn times and prints never change.
pub fn merging_alike(mut turns: Vec<Turn>, min_similarity: f64) -> Vec<Turn> {
    loop {
        let mut names: Vec<String> = turns.iter().map(|t| t.speaker.clone()).collect();
        names.sort_unstable();
        names.dedup();
        let centroids: Vec<(&String, Vec<f32>)> = names
            .iter()
            .filter_map(|name| centroid(&turns, name).map(|c| (name, c)))
            .collect();
        let mut best: Option<(f64, String, String)> = None;
        for (i, (a, ca)) in centroids.iter().enumerate() {
            for (b, cb) in &centroids[i + 1..] {
                if ca.len() != cb.len() {
                    continue; // prints of different sizes are never compared
                }
                let score = cosine(ca, cb);
                if score >= min_similarity && best.as_ref().is_none_or(|(top, _, _)| score > *top) {
                    best = Some((score, (*a).clone(), (*b).clone()));
                }
            }
        }
        let Some((_, kept, merged)) = best else {
            return turns;
        };
        for turn in turns.iter_mut().filter(|t| t.speaker == merged) {
            turn.speaker = kept.clone();
        }
    }
}

/// R4: a unit vector as a note stores it: each component × 32767, rounded half away from zero.
pub fn quantize_q15(unit: &[f32]) -> Vec<i16> {
    unit.iter()
        .map(|x| (f64::from(*x) * 32767.0).round().clamp(-32767.0, 32767.0) as i16)
        .collect()
}
