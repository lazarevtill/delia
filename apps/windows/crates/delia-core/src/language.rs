// Spec: docs/specs/recording.md
//! R29: how Auto decides from the microphone's first speech whether a call is Russian. Decoding is the app's job.

use crate::transcript::TimedWord;

/// Whether the words heard so far span `detect_seconds` of speech, counted from the first word: enough to decide.
pub fn heard_enough(words: &[TimedWord], detect_seconds: f64) -> bool {
    match (words.first(), words.last()) {
        (Some(first), Some(last)) => last.end - first.start >= detect_seconds,
        _ => false,
    }
}

/// Whether at least `cyrillic_share` of the letters of the words within `detect_seconds` of the first word are
/// Cyrillic. No letters at all is not Russian.
pub fn sounds_russian(words: &[TimedWord], detect_seconds: f64, cyrillic_share: f64) -> bool {
    let Some(start) = words.first().map(|w| w.start) else {
        return false;
    };
    let mut letters = 0usize;
    let mut cyrillic = 0usize;
    for word in words.iter().filter(|w| w.start < start + detect_seconds) {
        for c in word.text.chars().filter(|c| c.is_alphabetic()) {
            letters += 1;
            if ('\u{0400}'..='\u{04FF}').contains(&c) {
                cyrillic += 1;
            }
        }
    }
    letters > 0 && cyrillic as f64 / letters as f64 >= cyrillic_share
}
