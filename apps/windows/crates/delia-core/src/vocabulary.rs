// Spec: docs/specs/vocabulary.md
//! The user's vocabulary on a transcript line (R2): each word or phrase as heard written as the user writes it.

/// R2: `text` with each whole, caseless occurrence of a row's heard words, its words apart by any white space in the
/// text, written as the row writes them: one pass left to right, the first row in the user's order that matches at a
/// place taking it, and what a row wrote never matched again, so a line grows by at most a row's written words for
/// each of its words.
pub fn replaced(text: &str, entries: &[(String, String)]) -> String {
    let rows: Vec<(Vec<Vec<char>>, &str)> = entries
        .iter()
        .map(|(heard, written)| {
            let words = heard.split_whitespace().map(folded).collect::<Vec<_>>();
            (words, written.as_str())
        })
        .filter(|(words, _)| !words.is_empty())
        .collect();
    if rows.is_empty() {
        return text.to_string();
    }
    let chars: Vec<(usize, char)> = text.char_indices().collect();
    let mut out = String::with_capacity(text.len());
    let mut at = 0; // index into `chars`
    let mut copied = 0; // byte offset copied into `out`
    while at < chars.len() {
        let starts_word = at == 0 || !chars[at - 1].1.is_alphanumeric();
        let found = starts_word
            .then(|| {
                rows.iter().find_map(|(words, written)| {
                    let end = matched(&chars, at, words)?;
                    let ends_word = end == chars.len() || !chars[end].1.is_alphanumeric();
                    ends_word.then_some((end, *written))
                })
            })
            .flatten();
        match found {
            Some((end, written)) => {
                out.push_str(&text[copied..chars[at].0]);
                out.push_str(written);
                copied = chars.get(end).map_or(text.len(), |c| c.0);
                at = end;
            }
            None => at += 1,
        }
    }
    out.push_str(&text[copied..]);
    out
}

/// A word as the match compares it: each character in lower case, Greek's final sigma as any other.
fn folded(word: &str) -> Vec<char> {
    word.chars().flat_map(fold).collect()
}

fn fold(c: char) -> impl Iterator<Item = char> {
    c.to_lowercase().map(|l| if l == 'ς' { 'σ' } else { l })
}

/// The index in `chars` just past `words` matched from `at`, caselessly, any white space between two words.
fn matched(chars: &[(usize, char)], at: usize, words: &[Vec<char>]) -> Option<usize> {
    let mut i = at;
    for (n, word) in words.iter().enumerate() {
        if n > 0 {
            let before = i;
            while i < chars.len() && chars[i].1.is_whitespace() {
                i += 1;
            }
            if i == before {
                return None;
            }
        }
        let mut want = word.iter().peekable();
        while want.peek().is_some() {
            // One character may fold to several, as `İ` does: the word goes on past all of them.
            for c in fold(chars.get(i)?.1) {
                if want.next() != Some(&c) {
                    return None;
                }
            }
            i += 1;
        }
    }
    Some(i)
}
