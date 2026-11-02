// Spec: docs/specs/speech.md
//! How a transcript is compared with its reference: normalized words and the word error count (R7).

/// Lowercase, `ё` as `е`, every character that is not a letter or a digit as a space, split on whitespace.
pub fn normalized_words(s: &str) -> Vec<String> {
    let spaced: String = s
        .to_lowercase()
        .chars()
        .map(|c| match c {
            'ё' => 'е',
            c if c.is_alphanumeric() => c,
            _ => ' ',
        })
        .collect();
    spaced.split_whitespace().map(str::to_string).collect()
}

/// The word-level Levenshtein distance: the fewest substitutions, deletions and insertions that turn `reference`
/// into `hypothesis`.
pub fn word_distance(reference: &[String], hypothesis: &[String]) -> usize {
    // One row of the edit table: row[j] is the distance between the reference so far and hypothesis[..j].
    let mut row: Vec<usize> = (0..=hypothesis.len()).collect();
    for (i, r) in reference.iter().enumerate() {
        let mut diagonal = row[0];
        row[0] = i + 1;
        for (j, h) in hypothesis.iter().enumerate() {
            let substitution = diagonal + usize::from(r != h);
            diagonal = row[j + 1];
            row[j + 1] = substitution.min(row[j] + 1).min(diagonal + 1);
        }
    }
    row[hypothesis.len()]
}

#[cfg(test)]
mod tests {
    use super::{normalized_words, word_distance};

    fn words(s: &str) -> Vec<String> {
        s.split_whitespace().map(str::to_string).collect()
    }

    #[test]
    fn normalized_words_follow_the_spike() {
        // spec: speech R7
        assert_eq!(
            normalized_words("Ёлка, DON'T—stop!"),
            ["елка", "don", "t", "stop"]
        );
        assert_eq!(normalized_words("  Twenty-1 \n"), ["twenty", "1"]);
        assert!(normalized_words(" .,— ").is_empty());
    }

    #[test]
    fn word_distance_counts_edits() {
        // spec: speech R7
        assert_eq!(word_distance(&words("a b c"), &words("a b c")), 0);
        assert_eq!(word_distance(&words("a b c"), &words("a x c")), 1);
        assert_eq!(word_distance(&words("a b c"), &words("a c")), 1);
        assert_eq!(word_distance(&words("a b c"), &words("a b b c d")), 2);
        assert_eq!(word_distance(&words("a b c"), &[]), 3);
        assert_eq!(word_distance(&[], &words("a b")), 2);
        assert_eq!(
            word_distance(&words("the cat sat"), &words("cat sat the")),
            2
        );
    }
}
