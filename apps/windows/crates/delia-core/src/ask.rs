// Spec: docs/specs/ask.md
//! What a question across the saved calls asks the engine (R1, R2): the question, then the calls that fit, each never
//! cut, offered in the order the question gives them (R7).

use crate::markdown::{clock, trimmed_notes};
use crate::search::{fold, words};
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
    /// R6: a question about one call left its transcript out to fit.
    pub without_transcript: bool,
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
        let limit = self.max_chars.saturating_sub(self.length + 2);
        let Some((block, count)) = block(self.labels, self.taken + 1, call, self.whole, limit)
        else {
            self.full = true;
            return Offer::Full;
        };
        self.user.push_str("\n\n");
        self.user.push_str(&block);
        self.length += 2 + count;
        self.taken += 1;
        Offer::Carried
    }

    /// The request, with `left` the calls from the first that did not fit to the last.
    pub fn finish(self, left: usize) -> Asked {
        Asked {
            user: self.user,
            taken: self.taken,
            left,
            without_transcript: false,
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
    if building.offer(call) != Offer::Full {
        return Some(building.finish(0));
    }
    // Only a summary lets us drop a transcript. Otherwise a second try would be identical.
    if call.lines.is_empty() || call.summary.is_none_or(|s| s.trim().is_empty()) {
        return Some(building.finish(1));
    }
    let mut shorter = ask(labels, question, std::slice::from_ref(call), max_chars)?;
    shorter.without_transcript = shorter.taken == 1;
    Some(shorter)
}

/// R1: a call says something when it has a summary, My notes or a transcript line.
pub fn has_something(call: &Call) -> bool {
    call.summary.is_some_and(|s| !s.trim().is_empty())
        || trimmed_notes(call.my_notes).is_some()
        || !call.lines.is_empty()
}

/// R1: one call: its header, then its people, agenda, My notes, and its summary, or its transcript when it has none;
/// R6: with `whole`, its summary and then its transcript.
fn block(
    labels: &AskLabels,
    n: usize,
    call: &Call,
    whole: bool,
    limit: usize,
) -> Option<(String, usize)> {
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
    let mut text = out.join("\n");
    let mut count = text.chars().count();
    if count > limit {
        return None;
    }
    // Stop at the first line that does not fit. Never carry a partial transcript.
    if (summary.is_none() || whole) && !call.lines.is_empty() {
        let heading = format!("\n{}:", labels.transcript);
        count += heading.chars().count();
        if count > limit {
            return None;
        }
        text.push_str(&heading);
        for line in &call.lines {
            let prefix = format!("\n{} ({}): ", line.speaker, clock(line.start_ms));
            count += prefix.chars().count() + line.text.chars().count();
            if count > limit {
                return None;
            }
            text.push_str(&prefix);
            text.push_str(line.text);
        }
    }
    Some((text, count))
}

/// R7: the words that name a day in a question (`dates` of `shared/config/ask.json`).
pub struct Dates<'a> {
    pub today: &'a [String],
    pub yesterday: &'a [String],
    /// January to December, each with its words in every language.
    pub months: &'a [Vec<String>],
    /// The words that may stand between a day's number and its month, as `de` in `3 de marzo`.
    pub joiners: &'a [String],
}

/// R7: a day a question names: that day (`YYYY-MM-DD`), or that day of a month in any year (`MM-DD`).
enum Day {
    On(String),
    Every(String),
}

/// R7: the calls a question across calls offers, ranked by it: those on a day it names first, then by the weight of its
/// words in each, then newest first. Each call is added in turn, newest first, and only where it holds each word is
/// kept, so no call's text is held after it is added.
pub struct Ranking {
    words: Vec<String>,
    days: Vec<Day>,
    /// Per call: whether it is on a day named, and for each word 2 when it is in its head, 1 in its body, else 0.
    calls: Vec<(bool, Vec<usize>)>,
}

impl Ranking {
    /// R7: a ranking for `question`, `today` being the local day (`YYYY-MM-DD`) the plan is read.
    pub fn new(question: &str, dates: &Dates, today: &str) -> Ranking {
        // A word without the marks around it, as `pricing` in `pricing?`.
        let all: Vec<String> = words(question)
            .into_iter()
            .map(|w| w.trim_matches(|c: char| !c.is_alphanumeric()).to_string())
            .filter(|w| !w.is_empty())
            .collect();
        let days = named_days(&all, dates, today);
        let mut words: Vec<String> = Vec::new();
        for word in all {
            if !words.contains(&word) {
                words.push(word);
            }
        }
        Ranking {
            words,
            days,
            calls: Vec::new(),
        }
    }

    /// R7: with no word or day to rank by, the newest-first order already answers.
    pub fn ranks(&self) -> bool {
        !self.words.is_empty() || !self.days.is_empty()
    }

    /// R7: the next call, newest first: its head is its title, its people and its collection's name; its body My
    /// notes, its summary and its transcript lines as `<speaker's name>: <text>`.
    pub fn add(&mut self, call: &Call, collection: Option<&str>) {
        let mut head = vec![call.title.to_string()];
        head.extend(call.people.iter().cloned());
        head.extend(collection.map(str::to_string));
        let mut body = vec![call.my_notes.to_string()];
        body.extend(call.summary.map(str::to_string));
        body.extend(
            call.lines
                .iter()
                .map(|l| format!("{}: {}", l.speaker, l.text)),
        );
        let (head, body) = (fold(&head.join("\n")), fold(&body.join("\n")));
        let hits = self
            .words
            .iter()
            .map(|w| {
                if head.contains(w.as_str()) {
                    2
                } else {
                    usize::from(body.contains(w.as_str()))
                }
            })
            .collect();
        let named = self.days.iter().any(|day| match day {
            Day::On(d) => call.start.get(..10) == Some(d.as_str()),
            Day::Every(d) => call.start.get(5..10) == Some(d.as_str()),
        });
        self.calls.push((named, hits));
    }

    /// R7: the calls added, by their place in turn: those on a day named first, then by score, highest first, in the
    /// order they were added among equals. A word weighs the number of calls that do not hold it.
    pub fn order(&self) -> Vec<usize> {
        let n = self.calls.len();
        let weights: Vec<usize> = (0..self.words.len())
            .map(|w| n - self.calls.iter().filter(|(_, hits)| hits[w] > 0).count())
            .collect();
        let keys: Vec<(bool, usize)> = self
            .calls
            .iter()
            .map(|(named, hits)| (*named, hits.iter().zip(&weights).map(|(h, w)| h * w).sum()))
            .collect();
        let mut order: Vec<usize> = (0..n).collect();
        order.sort_by_key(|&i| std::cmp::Reverse(keys[i]));
        order
    }
}

/// R7: the days `words` name: a date `YYYY-MM-DD`; today or the day before, by their words; a month with a day's
/// number right before or after it, or with one joining word between, the number before it looked for first.
fn named_days(words: &[String], dates: &Dates, today: &str) -> Vec<Day> {
    let has = |list: &[String], word: &str| list.iter().any(|w| fold(w) == word);
    let mut days = Vec::new();
    for (i, word) in words.iter().enumerate() {
        if is_date(word) {
            days.push(Day::On(word.clone()));
        }
        if has(dates.today, word) {
            days.push(Day::On(today.to_string()));
        }
        if has(dates.yesterday, word) {
            days.extend(day_before(today).map(Day::On));
        }
        let Some(month) = dates.months.iter().position(|m| has(m, word)) else {
            continue;
        };
        let near = |step: isize| {
            let at = |k: isize| words.get(i.checked_add_signed(step * k)?);
            let next = at(1)?;
            day_number(next).or_else(|| {
                has(dates.joiners, next)
                    .then(|| at(2).and_then(|w| day_number(w)))
                    .flatten()
            })
        };
        if let Some(day) = near(-1).or_else(|| near(1)) {
            days.push(Day::Every(format!("{:02}-{day:02}", month + 1)));
        }
    }
    days
}

/// R7: a day's number: one or two digits, 1 to 31, maybe followed by letters, as `3rd` or `3-го`.
fn day_number(word: &str) -> Option<u32> {
    let digits = word.len() - word.trim_start_matches(|c: char| c.is_ascii_digit()).len();
    if !(1..=2).contains(&digits) || word[digits..].chars().any(|c| c.is_ascii_digit()) {
        return None;
    }
    word[..digits].parse().ok().filter(|d| (1..=31).contains(d))
}

/// R7: a date `YYYY-MM-DD`, its month 1 to 12 and its day 1 to 31.
fn is_date(word: &str) -> bool {
    let b = word.as_bytes();
    let number = |at: std::ops::Range<usize>| {
        b[at.clone()]
            .iter()
            .all(u8::is_ascii_digit)
            .then(|| word[at].parse::<u32>().ok())
            .flatten()
    };
    b.len() == 10
        && b[4] == b'-'
        && b[7] == b'-'
        && number(0..4).is_some()
        && number(5..7).is_some_and(|m| (1..=12).contains(&m))
        && number(8..10).is_some_and(|d| (1..=31).contains(&d))
}

/// R7: the day before `day` (`YYYY-MM-DD`), leap years counted.
fn day_before(day: &str) -> Option<String> {
    let year: i32 = day.get(0..4)?.parse().ok()?;
    let month: u32 = day.get(5..7)?.parse().ok()?;
    let date: u32 = day.get(8..10)?.parse().ok()?;
    let (year, month, date) = match (month, date) {
        (1, 1) => (year - 1, 12, 31),
        (_, 1) => {
            let leap = (year % 4 == 0 && year % 100 != 0) || year % 400 == 0;
            let last = match month - 1 {
                2 if leap => 29,
                2 => 28,
                4 | 6 | 9 | 11 => 30,
                _ => 31,
            };
            (year, month - 1, last)
        }
        _ => (year, month, date - 1),
    };
    Some(format!("{year:04}-{month:02}-{date:02}"))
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
