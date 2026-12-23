// Spec: docs/specs/speech.md
//! How a transcript is compared with its reference: normalized words and the word error count (R7), and how words of a
//! script without spaces are joined (R5).

/// Whether `c` is a character of Chinese or Japanese writing, which puts no spaces between words. Hangul does.
pub fn is_cjk(c: char) -> bool {
    matches!(c, '\u{3040}'..='\u{30ff}' | '\u{3400}'..='\u{4dbf}' | '\u{4e00}'..='\u{9fff}' | '\u{f900}'..='\u{faff}' | '\u{20000}'..='\u{323af}')
}

/// Punctuation as wide as a Chinese character, which has its own room.
fn is_wide_mark(c: char) -> bool {
    matches!(c, '\u{3000}'..='\u{303f}' | '\u{ff00}'..='\u{ffef}')
}

/// R5: `word` put after `text`: with a space, but for Chinese characters, or one and a digit, and after their own
/// punctuation, which are written with none.
pub fn push_word(text: &mut String, word: &str) {
    if let (Some(a), Some(b)) = (text.chars().last(), word.chars().next()) {
        let close = |c: char| is_cjk(c) || c.is_ascii_digit();
        if !(is_wide_mark(a) || (close(a) && close(b) && (is_cjk(a) || is_cjk(b)))) {
            text.push(' ');
        }
    }
    text.push_str(word);
}

/// Lowercase, `ё` as `е`, every character that is not a letter or a digit as a space, split on whitespace, with each
/// Chinese or Japanese character a word of its own.
pub fn normalized_words(s: &str) -> Vec<String> {
    let mut spaced = String::with_capacity(s.len());
    for c in s.to_lowercase().chars() {
        match c {
            'ё' => spaced.push('е'),
            c if is_cjk(c) => spaced.extend([' ', c, ' ']),
            c if c.is_alphanumeric() => spaced.push(c),
            _ => spaced.push(' '),
        }
    }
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
    use super::{normalized_words, push_word, word_distance};

    #[derive(serde::Deserialize)]
    struct Fixture {
        joined: Vec<Case>,
        normalized: Vec<Case>,
    }

    #[derive(serde::Deserialize)]
    struct Case {
        name: String,
        words: Vec<String>,
        text: String,
    }

    fn fixture() -> Fixture {
        serde_json::from_str(include_str!(
            "../../../../../shared/fixtures/words/text.json"
        ))
        .unwrap()
    }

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
        for case in fixture().normalized {
            assert_eq!(normalized_words(&case.text), case.words, "{}", case.name);
        }
    }

    // spec: speech R5
    #[test]
    fn words_are_joined_as_their_script_writes_them() {
        for case in fixture().joined {
            let mut text = String::new();
            for word in &case.words {
                push_word(&mut text, word);
            }
            assert_eq!(text, case.text, "{}", case.name);
        }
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
