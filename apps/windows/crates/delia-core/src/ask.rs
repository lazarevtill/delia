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

/// R2: the user's text, how many calls it carries, and how many calls, from the first that did not fit on, it does not.
#[derive(Debug, PartialEq, Eq)]
pub struct Asked {
    pub user: String,
    pub taken: usize,
    pub left: usize,
}

/// What became of a call offered to a request (R2).
#[derive(Debug, PartialEq, Eq)]
pub enum Offer {
    /// It fit and is carried.
    Carried,
    /// It has nothing to say and is passed over.
    Passed,
    /// It does not fit: the request is full, and no later call is offered.
    Full,
}

/// R1, R2: a request being built, the calls offered to it newest first, so a caller reads one call at a time and stops
/// at the first that does not fit.
pub struct Building<'a> {
    labels: &'a AskLabels<'a>,
    user: String,
    length: usize,
    max_chars: usize,
    taken: usize,
    full: bool,
    /// R6: a call's transcript goes with its summary.
    whole: bool,
}

/// R1, R2: a request for `question` within `max_chars` characters; none when the question alone is longer.
pub fn begin<'a>(
    labels: &'a AskLabels<'a>,
    question: &str,
    max_chars: usize,
) -> Option<Building<'a>> {
    let user = format!("{}: {}", labels.question, question.trim());
    let length = user.chars().count();
    (length <= max_chars).then_some(Building {
        labels,
        user,
        length,
        max_chars,
        taken: 0,
        full: false,
        whole: false,
    })
}

impl Building<'_> {
    /// R2: carries `call` when it says something and its block fits after what is carried; once one does not fit, the
    /// request is full and takes no other call.
    pub fn offer(&mut self, call: &Call) -> Offer {
        if self.full {
            return Offer::Full;
        }
        if !has_something(call) {
            return Offer::Passed;
        }
        let block = block(self.labels, self.taken + 1, call, self.whole);
        let grown = self.length + 2 + block.chars().count();
        if grown > self.max_chars {
            self.full = true;
            return Offer::Full;
        }
        self.user.push_str("\n\n");
        self.user.push_str(&block);
        self.length = grown;
        self.taken += 1;
        Offer::Carried
    }

    /// The request, with `left` the calls from the first that did not fit to the last.
    pub fn finish(self, left: usize) -> Asked {
        Asked {
            user: self.user,
            taken: self.taken,
            left,
        }
    }
}

/// R1, R2: the request for `question` over `calls`, newest first, built as `begin` and `offer` build it.
pub fn ask(labels: &AskLabels, question: &str, calls: &[Call], max_chars: usize) -> Option<Asked> {
    let mut building = begin(labels, question, max_chars)?;
    let mut left = 0;
    for (i, call) in calls.iter().enumerate() {
        if building.offer(call) == Offer::Full {
            left = calls.len() - i;
            break;
        }
    }
    Some(building.finish(left))
}

/// R6: the request for `question` about `call` alone: its block with its summary and its transcript when that fits,
/// else as R1 and R2 build it.
pub fn ask_one(labels: &AskLabels, question: &str, call: &Call, max_chars: usize) -> Option<Asked> {
    let mut building = begin(labels, question, max_chars)?;
    building.whole = true;
    if building.offer(call) == Offer::Carried {
        return Some(building.finish(0));
    }
    ask(labels, question, std::slice::from_ref(call), max_chars)
}

/// R1: a call says something when it has a summary, My notes or a transcript line.
pub fn has_something(call: &Call) -> bool {
    call.summary.is_some_and(|s| !s.trim().is_empty())
        || trimmed_notes(call.my_notes).is_some()
        || !call.lines.is_empty()
}

/// R1: one call: its header, then its people, agenda, My notes, and its summary, or its transcript when it has none;
/// R6: with `whole`, its summary and then its transcript.
fn block(labels: &AskLabels, n: usize, call: &Call, whole: bool) -> String {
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
    let summary = call.summary.map(str::trim).filter(|s| !s.is_empty());
    if let Some(summary) = summary {
        out.push(format!("{}:\n{summary}", labels.summary));
    }
    if (summary.is_none() || whole) && !call.lines.is_empty() {
        let lines: Vec<String> = call
            .lines
            .iter()
            .map(|l| format!("{} ({}): {}", l.speaker, clock(l.start_ms), l.text))
            .collect();
        out.push(format!("{}:\n{}", labels.transcript, lines.join("\n")));
    }
    out.join("\n")
}

/// R5: the words of a brief's question (`brief` of `shared/config/ask.json`, with the request's labels).
pub struct BriefLabels<'a> {
    pub brief: &'a str,
    pub meeting: &'a str,
    pub people: &'a str,
    pub agenda: &'a str,
}

/// R5: a brief's question: its words, then the meeting's title as `Meeting: <title>`, its people as `People: ` and
/// their names joined by `, ` when it has any, and its agenda as `Agenda:` and its text without leading and trailing
/// whitespace when it is not blank, each on its own line.
pub fn brief_question(
    labels: &BriefLabels,
    title: &str,
    people: &[String],
    agenda: &str,
) -> String {
    let mut question = format!("{}\n{}: {title}", labels.brief, labels.meeting);
    if !people.is_empty() {
        question.push_str(&format!("\n{}: {}", labels.people, people.join(", ")));
    }
    if !agenda.trim().is_empty() {
        question.push_str(&format!("\n{}:\n{}", labels.agenda, agenda.trim()));
    }
    question
}

/// R5: whether a call had someone the meeting has: a name both hold, without leading and trailing whitespace and
/// ignoring case; a blank name matches none.
pub fn shares_people(meeting: &[String], call: &[String]) -> bool {
    let key = |name: &String| name.trim().to_lowercase();
    meeting
        .iter()
        .map(key)
        .filter(|name| !name.is_empty())
        .any(|name| call.iter().map(key).any(|other| other == name))
}
