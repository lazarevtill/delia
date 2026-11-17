// Spec: docs/specs/fillers.md
//! Filler words taken out of a transcript line as it is shown and exported (R1): the line's words, without the ones
//! on the list, with their sentence's end and its first capital kept.

/// R1: `text` without the words of `fillers` (lower case), each a word between white space once its punctuation at
/// either end is set apart; the words left are joined by single spaces, and a line with no filler stays as it is. A filler's `.`, `!`, `?` or `…` goes to the word
/// before it, in place of a comma, colon or semicolon there, and so does its punctuation from its first closing quote
/// or bracket on; a filler that opened the line gives its capital to the first word left, and its opening
/// punctuation, as a quote or a bracket, to the next word left; a pair around the filler alone goes with it.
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
        // The tail up to its first closing quote or bracket is the filler's own; from it on, the text around it.
        let split = tail.find(CLOSING).unwrap_or(tail.len());
        let mut close = &tail[split..];
        // A pair around fillers alone goes with them.
        while let (Some(o), Some(c)) = (opening.chars().last(), close.chars().next())
            && pair(o) == Some(c)
        {
            opening.pop();
            close = &close[c.len_utf8()..];
        }
        let end: String = tail[..split]
            .chars()
            .filter(|c| matches!(c, '.' | '!' | '?' | '…'))
            .collect();
        let Some(before) = kept.last_mut() else {
            continue;
        };
        // A word that already ends its sentence, inside its closing quotes or brackets too, keeps its own end; else
        // the end goes after them, in place of a comma, colon or semicolon before them.
        let body = before.trim_end_matches(CLOSING).len();
        if !end.is_empty() && !before[..body].ends_with(['.', '!', '?', '…']) {
            let closers = before.split_off(body);
            before.truncate(before.trim_end_matches([',', ';', ':']).len());
            before.push_str(&closers);
            before.push_str(&end);
        }
        // A comma never comes before a closing bracket; a closing quote keeps the one before it.
        if close.starts_with([')', ']', '}']) {
            before.truncate(before.trim_end_matches([',', ';', ':']).len());
        }
        before.push_str(close);
    }
    if any {
        kept.join(" ")
    } else {
        text.to_string()
    }
}

/// The closing quotes and brackets.
const CLOSING: [char; 8] = [')', ']', '}', '"', '\'', '»', '”', '’'];

/// The closing quote or bracket of an opening one.
fn pair(open: char) -> Option<char> {
    match open {
        '(' => Some(')'),
        '[' => Some(']'),
        '{' => Some('}'),
        '"' => Some('"'),
        '\'' => Some('\''),
        '«' => Some('»'),
        '“' => Some('”'),
        '‘' => Some('’'),
        _ => None,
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
