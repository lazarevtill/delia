// Spec: docs/specs/search.md
//! Finding calls by their words and narrowing them by person and day (R1, R2): what a search reads, which call
//! matches, the snippets it shows, the filters of the Notes page, and the order of the sidebar's results (R3).

use crate::note::Note;

/// R1: text as a search compares it: in lower case, the whole text at once so a letter's case can follow its place,
/// as Greek's final sigma does, with ё read as е.
pub fn fold(text: &str) -> String {
    text.to_lowercase().replace('ё', "е")
}

/// R1: the query's words, split at white space, as `fold` gives them.
pub fn words(query: &str) -> Vec<String> {
    query.split_whitespace().map(fold).collect()
}

/// R1: the lines a search reads, each with the field it is in: the title, the lines of My notes, of the summary, and
/// the transcript lines read as `<speaker's name>: <text>`.
pub fn fields(note: &Note, summary: Option<&str>) -> Vec<(&'static str, String)> {
    let mut lines = vec![("title", note.title.clone())];
    lines.extend(note.my_notes.lines().map(|l| ("myNotes", l.to_string())));
    lines.extend(
        summary
            .unwrap_or_default()
            .lines()
            .map(|l| ("summary", l.to_string())),
    );
    lines.extend(note.lines.iter().map(|line| {
        let name = note
            .speakers
            .iter()
            .find(|s| s.id == line.speaker)
            .map_or(line.speaker.as_str(), |s| s.name.as_str());
        ("transcript", format!("{name}: {}", line.text))
    }));
    lines
}

/// R1: the call's snippets when every word is in its fields, else `None`: the first `per_call` lines that hold a
/// word, in the order of `fields`, each trimmed and cut to `max_chars` characters around its first word.
pub fn found(
    fields: &[(&'static str, String)],
    words: &[String],
    max_chars: usize,
    per_call: usize,
) -> Option<Vec<(&'static str, String)>> {
    let all = fields
        .iter()
        .map(|(_, line)| fold(line))
        .collect::<Vec<_>>()
        .join("\n");
    if !words.iter().all(|word| all.contains(word.as_str())) {
        return None;
    }
    Some(
        fields
            .iter()
            .filter_map(|(field, line)| snippet(line, words, max_chars).map(|text| (*field, text)))
            .take(per_call)
            .collect(),
    )
}

/// R1: the line, trimmed, when it holds a word, cut to `max` characters around its first word that matches.
fn snippet(line: &str, words: &[String], max: usize) -> Option<String> {
    let line = line.trim();
    let folded = fold(line);
    // The first place a word starts in the folded line, found once, so a long line costs one fold.
    let at = words.iter().filter_map(|w| folded.find(w.as_str())).min()?;
    // Back to the line's characters: each folds to as many bytes alone as in context, since the one letter whose
    // fold depends on its place, Σ, lowers to σ or ς of the same length, and ё and е have the same length too.
    let chars: Vec<char> = line.chars().collect();
    let mut offset = 0;
    let first = chars
        .iter()
        .position(|c| {
            let start = offset;
            offset += fold(&c.to_string()).len();
            start <= at && at < offset
        })
        .unwrap_or(0);
    if chars.len() <= max {
        return Some(line.to_string());
    }
    let start = first.saturating_sub(max / 2).min(chars.len() - max);
    let end = start + max;
    let mut out = String::new();
    if start > 0 {
        out.push('…');
    }
    out.extend(&chars[start..end]);
    if end < chars.len() {
        out.push('…');
    }
    Some(out)
}

/// R3: the place of a call that matches among the sidebar's results: 0 when its title holds one of the words, 1 when
/// one of its people or its collection's name does, else 2; compared as `fold` gives them.
pub fn rank(title: &str, people: &[String], collection: Option<&str>, words: &[String]) -> u8 {
    let holds = |text: &str| {
        let text = fold(text);
        words.iter().any(|word| text.contains(word.as_str()))
    };
    if holds(title) {
        0
    } else if people.iter().any(|person| holds(person)) || collection.is_some_and(holds) {
        1
    } else {
        2
    }
}

/// R2: the Notes page's filters: a person and the first and last day, each optional.
#[derive(Clone, Debug, Default)]
pub struct Filter {
    pub person: Option<String>,
    /// `YYYY-MM-DD`, compared with the start's local day.
    pub from: Option<String>,
    pub to: Option<String>,
}

/// R2: whether a call that started at `start_local` (`YYYY-MM-DD HH:MM`) with `people` passes the filter: its day is
/// within `from` and `to`, both included, and one of its people is the person, compared trimmed as `fold` gives them.
pub fn passes(start_local: &str, people: &[String], filter: &Filter) -> bool {
    let day = start_local.get(..10).unwrap_or(start_local);
    let after = filter.from.as_deref().is_none_or(|from| day >= from);
    let before = filter.to.as_deref().is_none_or(|to| day <= to);
    let person = filter.person.as_deref().is_none_or(|person| {
        let person = fold(person.trim());
        people.iter().any(|p| fold(p.trim()) == person)
    });
    after && before && person
}
