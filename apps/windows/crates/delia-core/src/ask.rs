// Spec: docs/specs/ask.md
//! What a question across the saved calls asks the engine (R1, R2): the question, then the newest calls that fit, each
//! never cut.

use crate::markdown::{clock, trimmed_notes};
use crate::summary::Line;

/// The words of the request (`shared/config/ask.json`); `{0}` in `call` is the call's number.
pub struct AskLabels<'a> {
    pub question: &'a str,
    pub call: &'a str,
    pub minutes: &'a str,
    pub people: &'a str,
    pub agenda: &'a str,
    pub my_notes: &'a str,
    pub summary: &'a str,
    pub transcript: &'a str,
}

/// One saved call as the request reads it, newest first.
pub struct Call<'a> {
    pub title: &'a str,
    pub start: &'a str,
    pub minutes: i128,
    pub people: &'a [String],
    pub agenda: Option<&'a str>,
    pub my_notes: &'a str,
    pub summary: Option<&'a str>,
    pub lines: Vec<Line<'a>>,
}

/// R2: the user's text, how many calls it carries and how many that had something to say were left out.
#[derive(Debug, PartialEq, Eq)]
pub struct Asked {
    pub user: String,
    pub taken: usize,
    pub left: usize,
}

/// R1, R2: the question, then the newest calls whose block fits within `max_chars` characters with what comes before
/// it, stopping at the first that does not; none when the question alone is longer.
pub fn ask(labels: &AskLabels, question: &str, calls: &[Call], max_chars: usize) -> Option<Asked> {
    let mut user = format!("{}: {}", labels.question, question.trim());
    if user.chars().count() > max_chars {
        return None;
    }
    let usable: Vec<&Call> = calls.iter().filter(|c| has_something(c)).collect();
    let mut length = user.chars().count();
    let mut taken = 0;
    for call in &usable {
        let block = block(labels, taken + 1, call);
        let grown = length + 2 + block.chars().count();
        if grown > max_chars {
            break;
        }
        user.push_str("\n\n");
        user.push_str(&block);
        length = grown;
        taken += 1;
    }
    Some(Asked {
        user,
        taken,
        left: usable.len() - taken,
    })
}

/// R1: a call says something when it has a summary, My notes or a transcript line.
pub fn has_something(call: &Call) -> bool {
    call.summary.is_some_and(|s| !s.trim().is_empty())
        || trimmed_notes(call.my_notes).is_some()
        || !call.lines.is_empty()
}

/// R1: one call: its header, then its people, agenda, My notes, and its summary, or its transcript when it has none.
fn block(labels: &AskLabels, n: usize, call: &Call) -> String {
    let mut out = vec![format!(
        "{}: {} ({}, {} {})",
        labels.call.replace("{0}", &n.to_string()),
        call.title,
        call.start,
        call.minutes,
        labels.minutes
    )];
    if !call.people.is_empty() {
        out.push(format!("{}: {}", labels.people, call.people.join(", ")));
    }
    if let Some(agenda) = call.agenda.map(str::trim).filter(|a| !a.is_empty()) {
        out.push(format!("{}:\n{agenda}", labels.agenda));
    }
    if let Some(notes) = trimmed_notes(call.my_notes) {
        out.push(format!("{}:\n{notes}", labels.my_notes));
    }
    match call.summary.map(str::trim).filter(|s| !s.is_empty()) {
        Some(summary) => out.push(format!("{}:\n{summary}", labels.summary)),
        None if !call.lines.is_empty() => {
            let lines: Vec<String> = call
                .lines
                .iter()
                .map(|l| format!("{} ({}): {}", l.speaker, clock(l.start_ms), l.text))
                .collect();
            out.push(format!("{}:\n{}", labels.transcript, lines.join("\n")));
        }
        None => {}
    }
    out.join("\n")
}
