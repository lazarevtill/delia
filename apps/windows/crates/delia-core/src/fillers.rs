// Spec: docs/specs/fillers.md
//! Filler words taken out of a transcript line as it is shown and exported (R1): the line's words, without the ones
//! on the list, with their sentence's end and its first capital kept.

/// R1: `text` without the words of `fillers` (lower case), each a word between white space once its punctuation at
/// either end is set apart; the words left are joined by single spaces, and a line with no filler stays as it is. A filler's `.`, `!`, `?` or `…` goes to the word
/// before it, in place of a comma, colon or semicolon there; a filler that opened the line gives its capital to the
/// first word left, and its opening punctuation, as a quote or a bracket, to the next word left.
pub fn without_fillers(text: &str, fillers: &[String]) -> String {
    let mut kept: Vec<String> = Vec::new();
    let mut capital = false;
    let mut any = false;
    // A filler's opening punctuation, as a quote or a bracket, goes to the next word left.
    let mut opening = String::new();
    for word in text.split_whitespace() {
        let core = word.trim_matches(|c: char| !c.is_alphanumeric());
        // A word in capitals of two letters or more is an abbreviation, as "ER", never a filler.
        let abbreviation = core.chars().count() > 1 && core.chars().all(|c| !c.is_lowercase());
        if core.is_empty() || abbreviation || !fillers.iter().any(|f| *f == core.to_lowercase()) {
            let word = format!("{}{word}", std::mem::take(&mut opening));
            if capital && kept.is_empty() {
                kept.push(capitalized(&word));
            } else {
                kept.push(word);
            }
            capital = false;
            continue;
        }
        any = true;
        if kept.is_empty() && core.chars().next().is_some_and(char::is_uppercase) {
            capital = true;
        }
        let at = word.find(core).unwrap_or(0);
        opening.push_str(&word[..at]);
        let tail = &word[at + core.len()..];
        let end: String = tail
            .chars()
            .filter(|c| matches!(c, '.' | '!' | '?' | '…'))
            .collect();
        // A word that already ends its sentence keeps its own end.
        let closed = |w: &String| w.ends_with(['.', '!', '?', '…']);
        if let (Some(before), false) = (kept.last_mut(), end.is_empty())
            && !closed(before)
        {
            let trimmed = before.trim_end_matches([',', ';', ':']).len();
            before.truncate(trimmed);
            before.push_str(&end);
        }
    }
    if any {
        kept.join(" ")
    } else {
        text.to_string()
    }
}

/// The word with its first letter in capitals.
fn capitalized(word: &str) -> String {
    let mut out = String::with_capacity(word.len());
    let mut done = false;
    for c in word.chars() {
        if !done && c.is_alphabetic() {
            out.extend(c.to_uppercase());
            done = true;
        } else {
            out.push(c);
        }
    }
    out
}
