// Spec: docs/specs/speech.md
// Spec: docs/specs/recording.md
//! Where a stretch of speech is cut so that both pieces decode: in the middle of its quietest window (speech R2,
//! recording R34). A cut in the middle of a word can leave the recognizer with no words for a whole piece.

/// The middle of the quietest `window`-sample window in the last `search` samples of `part`, stepping half a window
/// at a time; the first of equally quiet windows wins. `part.len()` when no window fits. `window` is at least 2, so
/// the cut always falls after the start of `part`.
pub fn quietest(part: &[f32], window: usize, search: usize) -> usize {
    let window = window.max(2);
    let limit = part.len();
    let mut best = limit;
    let mut best_energy = f64::MAX;
    let mut at = limit - search.min(limit);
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

#[cfg(test)]
mod tests {
    use super::quietest;

    // spec: speech R2
    #[test]
    fn the_cut_falls_in_the_middle_of_the_quietest_window_of_the_search() {
        let mut part = vec![0.5f32; 100];
        part[70..80].fill(0.0);
        assert_eq!(quietest(&part, 10, 40), 75);
        // A quiet window before the search span does not count.
        let mut early = vec![0.5f32; 100];
        early[10..20].fill(0.0);
        assert_eq!(
            quietest(&early, 10, 40),
            65,
            "the first of equally loud windows"
        );
        assert_eq!(quietest(&[0.5; 3], 10, 40), 3, "no window fits");
    }
}
