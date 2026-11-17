// Spec: docs/specs/vocabulary.md
//! The user's vocabulary on a transcript line (R2): each word or phrase as heard written as the user writes it.

/// R2: `text` with each whole, case-insensitive occurrence of an entry's heard words, its words apart by any white
/// space in the text, written as the entry writes them: the entries in the user's order, each on what the ones before
/// it left, left to right and never in what it wrote itself.
pub fn replaced(text: &str, entries: &[(String, String)]) -> String {
    let mut out = text.to_string();
    for (heard, written) in entries {
        let words: Vec<String> = heard.split_whitespace().map(str::to_string).collect();
        if !words.is_empty() {
            out = replace_one(&out, &words, written);
        }
    }
    out
}

fn replace_one(text: &str, words: &[String], written: &str) -> String {
    let chars: Vec<(usize, char)> = text.char_indices().collect();
    let mut out = String::with_capacity(text.len());
    let mut at = 0; // index into `chars`
    let mut copied = 0; // byte offset copied into `out`
    while at < chars.len() {
        let starts_word = at == 0 || !chars[at - 1].1.is_alphanumeric();
        if starts_word && let Some(end) = matched(&chars, at, words) {
            let ends_word = end == chars.len() || !chars[end].1.is_alphanumeric();
            if ends_word {
                out.push_str(&text[copied..chars[at].0]);
                out.push_str(written);
                copied = chars.get(end).map_or(text.len(), |c| c.0);
                at = end;
                continue;
            }
        }
        at += 1;
    }
    out.push_str(&text[copied..]);
    out
}

/// The index in `chars` just past `words` matched from `at`, ignoring case, any white space between two words.
fn matched(chars: &[(usize, char)], at: usize, words: &[String]) -> Option<usize> {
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
        for want in word.chars() {
            let have = chars.get(i)?.1;
            // One character's lower case may be several, as `İ`'s is: compare them as a string.
            if !have.to_lowercase().eq(want.to_lowercase()) {
                return None;
            }
            i += 1;
        }
    }
    Some(i)
}
