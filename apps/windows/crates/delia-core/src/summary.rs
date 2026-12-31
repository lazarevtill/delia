// Spec: docs/specs/summary.md
//! What a summary or a follow-up asks the engine (R1 to R3): the system text, the user's text in its fixed order, and,
//! for a transcript too long for one request, the parts it is read in and the request built from their notes; a tick
//! of an answer's task (R18); and the title an automatic summary gives a note (R27).

use crate::calendar::titled;
use crate::markdown::{clock, page_space, trimmed_notes};

/// The prompt text of `shared/config/summary.json` (`prompt`), as the request builder takes it.
pub struct Prompt<'a> {
    pub system: &'a str,
    pub part_system: &'a str,
    /// `prompt.closing`: a line after the instructions, which a small model follows better there than before them.
    pub closing: Option<&'a str>,
    /// R2: follow the language of My notes when there is no transcript or named language.
    pub written_closing: Option<&'a str>,
    /// `prompt.named`: the line that names the language to write in, `{0}` its English name, in the closing line's
    /// place and after a part's system text, when a request names one.
    pub named: Option<&'a str>,
    pub labels: Labels<'a>,
}

/// The section labels of the user's text; `{0}` and `{1}` are a part's number and the number of parts.
pub struct Labels<'a> {
    pub title: &'a str,
    pub attendees: &'a str,
    pub agenda: &'a str,
    pub my_notes: &'a str,
    pub summary: &'a str,
    pub transcript: &'a str,
    pub transcript_part: &'a str,
    pub part_notes: &'a str,
    pub part: &'a str,
}

/// One line of the transcript: the speaker's name, its start on the recording and its text.
pub struct Line<'a> {
    pub speaker: &'a str,
    pub start_ms: u64,
    pub text: &'a str,
}

/// What a request is built from: the note with its people and agenda (people R1), and for a follow-up the note's
/// summary, if it has one.
pub struct Input<'a> {
    pub title: &'a str,
    pub attendees: &'a [String],
    pub agenda: Option<&'a str>,
    pub my_notes: &'a str,
    pub lines: Vec<Line<'a>>,
    pub summary: Option<&'a str>,
    /// R2: the language to write in, by its English name, when the request names one.
    pub language: Option<&'a str>,
}

/// One request: its system text and the user's text.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Request {
    pub system: String,
    pub user: String,
}

/// R3: one request, or the parts' lines, each part asked by `part_request`, whose answers `from_parts` turns into the
/// last one.
#[derive(Debug, PartialEq, Eq)]
pub enum Plan {
    Single(Request),
    Parts(Vec<Vec<String>>),
}

/// Why no request can be made.
#[derive(Debug, PartialEq, Eq)]
pub enum PlanError {
    /// R1: the note has neither a transcript line nor My notes.
    Nothing,
    /// R3: even the request built from the parts' notes is longer than the engine takes.
    TooLong,
}

/// R1 to R3: the requests that summarize `input` with `instructions`, a template's or a follow-up's, for an engine
/// that takes at most `max_chars` characters of the user's text, its parts' transcripts at most `part_share` of that.
pub fn plan(
    prompt: &Prompt,
    input: &Input,
    instructions: &str,
    max_chars: usize,
    part_share: f64,
) -> Result<Plan, PlanError> {
    let lines: Vec<String> = input.lines.iter().map(line).collect();
    let notes = trimmed_notes(input.my_notes);
    if lines.is_empty() && notes.is_none() {
        return Err(PlanError::Nothing);
    }
    let mut sections = head(prompt, input);
    if !lines.is_empty() {
        sections.push(format!(
            "{}:\n{}",
            prompt.labels.transcript,
            lines.join("\n")
        ));
    }
    let user = sections.join("\n\n");
    if user.chars().count() <= max_chars || lines.is_empty() {
        return Ok(Plan::Single(Request {
            system: system(prompt, input, instructions),
            user,
        }));
    }
    let budget = (max_chars as f64 * part_share) as usize;
    Ok(Plan::Parts(split(&lines, budget)))
}

/// R3: the request of part `i` of `n`, from 1, whose lines are `part`.
pub fn part_request(
    prompt: &Prompt,
    input: &Input,
    part: &[String],
    i: usize,
    n: usize,
) -> Request {
    Request {
        system: match named(prompt, input) {
            Some(named) => format!("{}\n\n{named}", prompt.part_system),
            None => prompt.part_system.to_string(),
        },
        user: format!(
            "{}: {}\n\n{}:\n{}",
            prompt.labels.title,
            input.title,
            numbered(prompt.labels.transcript_part, i, n),
            part.join("\n")
        ),
    }
}

/// R3: a part whose notes the engine cut, as the two parts read in its place: its lines while their text, joined by
/// line breaks, is at most half the part's, at least one, then the rest; none for a part of one line.
pub fn halves(part: &[String]) -> Option<(Vec<String>, Vec<String>)> {
    if part.len() < 2 {
        return None;
    }
    let chars: Vec<usize> = part.iter().map(|line| line.chars().count()).collect();
    let half = (chars.iter().sum::<usize>() + part.len() - 1) / 2;
    let (mut at, mut length) = (1, chars[0]);
    while at < part.len() - 1 && length + 1 + chars[at] <= half {
        length += 1 + chars[at];
        at += 1;
    }
    Some((part[..at].to_vec(), part[at..].to_vec()))
}

/// R3: the last request, built from the answers to the part requests, in order.
pub fn from_parts(
    prompt: &Prompt,
    input: &Input,
    instructions: &str,
    answers: &[String],
    max_chars: usize,
) -> Result<Request, PlanError> {
    let n = answers.len();
    let notes: Vec<String> = answers
        .iter()
        .enumerate()
        .map(|(i, answer)| {
            format!(
                "{}:\n{}",
                numbered(prompt.labels.part, i + 1, n),
                answer.trim()
            )
        })
        .collect();
    let mut sections = head(prompt, input);
    sections.push(format!(
        "{}:\n\n{}",
        prompt.labels.part_notes,
        notes.join("\n\n")
    ));
    let user = sections.join("\n\n");
    if user.chars().count() > max_chars {
        return Err(PlanError::TooLong);
    }
    Ok(Request {
        system: system(prompt, input, instructions),
        user,
    })
}

/// R2: the shared system text, then the template's or the follow-up's instructions, then the line naming the language
/// the request names, else the closing line, if any.
fn system(prompt: &Prompt, input: &Input, instructions: &str) -> String {
    let closing = if input.lines.is_empty() {
        prompt.written_closing.or(prompt.closing)
    } else {
        prompt.closing
    };
    match named(prompt, input).or_else(|| closing.map(str::to_string)) {
        Some(last) => format!("{}\n\n{instructions}\n\n{last}", prompt.system),
        None => format!("{}\n\n{instructions}", prompt.system),
    }
}

/// R2: the line that names the language the request names, if it names one.
fn named(prompt: &Prompt, input: &Input) -> Option<String> {
    Some(prompt.named?.replace("{0}", input.language?))
}

/// R2: the code of the language `lines` are in, when Delia can tell it: `ru` when at least `cyrillic_share` of their
/// letters are Cyrillic (U+0400 to U+04FF) and more of them are Russian's own (ы, э, ё) than Ukrainian's (і, ї, є,
/// ґ), so a Ukrainian or a Bulgarian call is not taken for a Russian one; none otherwise, as no other language is told.
pub fn language_of(lines: &[Line], cyrillic_share: f64) -> Option<&'static str> {
    let (mut letters, mut cyrillic, mut russian, mut ukrainian) = (0usize, 0usize, 0usize, 0usize);
    for c in lines.iter().flat_map(|line| line.text.chars()) {
        if !c.is_alphabetic() {
            continue;
        }
        letters += 1;
        if ('\u{400}'..='\u{4ff}').contains(&c) {
            cyrillic += 1;
            russian += usize::from("ыЫэЭёЁ".contains(c));
            ukrainian += usize::from("іІїЇєЄґҐ".contains(c));
        }
    }
    (letters > 0 && cyrillic as f64 / letters as f64 >= cyrillic_share && russian > ukrainian)
        .then_some("ru")
}

/// R1: the sections before the transcript: the title, My notes and, for a follow-up, the summary.
fn head(prompt: &Prompt, input: &Input) -> Vec<String> {
    let mut sections = vec![format!("{}: {}", prompt.labels.title, input.title)];
    if !input.attendees.is_empty() {
        sections.push(format!(
            "{}: {}",
            prompt.labels.attendees,
            input.attendees.join(", ")
        ));
    }
    if let Some(agenda) = input.agenda.map(str::trim).filter(|a| !a.is_empty()) {
        sections.push(format!("{}:\n{agenda}", prompt.labels.agenda));
    }
    if let Some(notes) = trimmed_notes(input.my_notes) {
        sections.push(format!("{}:\n{notes}", prompt.labels.my_notes));
    }
    if let Some(summary) = input.summary.map(str::trim).filter(|s| !s.is_empty()) {
        sections.push(format!("{}:\n{summary}", prompt.labels.summary));
    }
    sections
}

/// R1: a transcript line as the request writes it, `Name (m:ss): text`.
fn line(line: &Line) -> String {
    format!("{} ({}): {}", line.speaker, clock(line.start_ms), line.text)
}

/// R3: the lines in order, in parts whose text, lines joined by line breaks, is at most `budget` characters; a line
/// longer than that is a part of its own, never cut.
fn split(lines: &[String], budget: usize) -> Vec<Vec<String>> {
    let mut parts: Vec<Vec<String>> = Vec::new();
    let mut length = 0;
    for line in lines {
        let chars = line.chars().count();
        match parts.last_mut() {
            Some(part) if length + 1 + chars <= budget => {
                part.push(line.clone());
                length += 1 + chars;
            }
            _ => {
                parts.push(vec![line.clone()]);
                length = chars;
            }
        }
    }
    parts
}

fn numbered(label: &str, i: usize, n: usize) -> String {
    label
        .replace("{0}", &i.to_string())
        .replace("{1}", &n.to_string())
}

/// R18: `text` with the box of its `index`-th task, counted from 0, ticked (`[x]`) or not (`[ ]`), and nothing else
/// changed; `None` when it has no such task. The tasks are the list items R16 shows with a box, in the order of the text.
pub fn tick(text: &str, index: usize, checked: bool) -> Option<String> {
    let at = task_boxes(text).into_iter().nth(index)?;
    let mark = if checked { "[x]" } else { "[ ]" };
    Some(format!("{}{mark}{}", &text[..at], &text[at + 3..]))
}

/// Where each task's box starts in `text`. Lines end at `\r\n`, `\n` or `\r`, as the page reads them (R16): a line
/// that is not a heading, a bulleted (`-`, `*`, `+`) or numbered (`1.`, `1)`) item whose text starts with `[ ]`, `[x]` or
/// `[X]` and whitespace, then more text.
fn task_boxes(text: &str) -> Vec<usize> {
    let mut boxes = Vec::new();
    let mut start = 0;
    let bytes = text.as_bytes();
    let mut i = 0;
    while i <= bytes.len() {
        if i == bytes.len() || bytes[i] == b'\n' || bytes[i] == b'\r' {
            if let Some(offset) = task_box(&text[start..i]) {
                boxes.push(start + offset);
            }
            if i + 1 < bytes.len() && bytes[i] == b'\r' && bytes[i + 1] == b'\n' {
                i += 1;
            }
            start = i + 1;
        }
        i += 1;
    }
    boxes
}

/// The offset of the box in one line that is a task, as `task_boxes` describes it, with whitespace as the page has it.
fn task_box(line: &str) -> Option<usize> {
    let line = line.trim_end_matches(page_space);
    let rest = line.trim_start_matches(page_space);
    let hashes = rest.chars().take_while(|&c| c == '#').count();
    if (1..=6).contains(&hashes) && rest[hashes..].starts_with(page_space) {
        return None; // a heading
    }
    let marker = if rest.starts_with(['-', '*', '+']) {
        1
    } else {
        let digits = rest.chars().take_while(char::is_ascii_digit).count();
        if digits == 0 || !rest[digits..].starts_with(['.', ')']) {
            return None;
        }
        digits + 1
    };
    let after = &rest[marker..];
    let body = after.trim_start_matches(page_space);
    if body.len() == after.len() {
        return None; // no whitespace after the marker
    }
    let ticked = body.starts_with("[ ]") || body.starts_with("[x]") || body.starts_with("[X]");
    if !ticked || !body[3..].starts_with(page_space) {
        return None;
    }
    Some(line.len() - body.len())
}

/// R27: the engine's answer to the title request as a note's title: without a reasoning model's thinking, its first line
/// with text, or the next one when that line is a lead-in ending in a colon, as "Here is a title:"; every run of white
/// space one space, control characters and direction marks dropped first; then, until nothing changes, the quotes and
/// Markdown marks around it, a list's or a quote's mark at its start, a leading `#`, a leading label of `labels` before a colon, compared in lower case, and the
/// punctuation at its end; cut to `max_chars` characters at the last word that fits, or at the limit for one longer
/// word, and tidied again. None when no letter or digit is left.
pub fn clean_title(answer: &str, labels: &[&str], max_chars: usize) -> Option<String> {
    let mut lines = unthought(answer)?.lines().filter(|l| !l.trim().is_empty());
    let first = lines.next()?;
    let lead_in = first
        .trim_end_matches(|c: char| c.is_whitespace() || AROUND.contains(&c))
        .ends_with(':');
    let line = if lead_in { lines.next()? } else { first };
    // Marks first, so one between two spaces leaves one space.
    let text = line
        .chars()
        .filter(|&c| c.is_whitespace() || !(c.is_control() || direction_mark(c)))
        .collect::<String>()
        .split_whitespace()
        .collect::<Vec<_>>()
        .join(" ");
    let text = tidy_title(&text, labels);
    let cut = if text.chars().count() > max_chars {
        let head: String = text.chars().take(max_chars + 1).collect();
        match head.rfind(' ') {
            Some(at) if at > 0 => head[..at].to_string(),
            _ => head.chars().take(max_chars).collect(),
        }
    } else {
        text
    };
    let title = tidy_title(&cut, labels);
    title.chars().any(char::is_alphanumeric).then_some(title)
}

/// R27: a mark that shows nothing or changes the direction text is shown in, which could make a title read otherwise
/// than it is, or name the export's file with characters no one sees.
fn direction_mark(c: char) -> bool {
    matches!(
        c,
        '\u{00ad}'
            | '\u{061c}'
            | '\u{180e}'
            | '\u{200b}'..='\u{200f}'
            | '\u{202a}'..='\u{202e}'
            | '\u{2060}'..='\u{2064}'
            | '\u{2066}'..='\u{2069}'
            | '\u{feff}'
    )
}

/// R27: the quotes and Markdown marks `clean_title` takes from around a title.
const AROUND: &[char] = &['"', '\'', '`', '*', '_', '«', '»', '“', '”', '„', '‘', '’'];

/// R27: the answer without a reasoning model's thinking: a `<think>` or `<thinking>` block at its start, in any case,
/// nothing left when it is never closed, or everything up to the first closing tag whose opening one went before the
/// answer.
fn unthought(answer: &str) -> Option<&str> {
    // ASCII lower case keeps every byte offset, so the offsets found in `lower` cut `answer`.
    let lower = answer.to_ascii_lowercase();
    let opened = ["<think>", "<thinking>"]
        .iter()
        .any(|tag| lower.trim_start().starts_with(tag));
    let closed = ["</think>", "</thinking>"]
        .iter()
        .filter_map(|tag| lower.find(tag).map(|at| at + tag.len()))
        .min();
    match closed {
        Some(end) => Some(&answer[end..]),
        None if opened => None,
        None => Some(answer),
    }
}

/// R27: `text` without a list's or a quote's mark at its start (`-`, `+`, `>`, or a number and `.` or `)`), when white
/// space follows it, so "2027 budget" stays.
fn unlisted(text: &str) -> &str {
    let mark = if text.starts_with(['-', '+', '>']) {
        1
    } else {
        let digits = text.chars().take_while(char::is_ascii_digit).count();
        if digits == 0 || !text[digits..].starts_with(['.', ')']) {
            return text;
        }
        digits + 1
    };
    if text[mark..].starts_with(char::is_whitespace) {
        &text[mark..]
    } else {
        text
    }
}

/// R27: `text` without what `clean_title` takes off its ends, again until nothing changes.
fn tidy_title(text: &str, labels: &[&str]) -> String {
    const END: &[char] = &['.', ',', ';', ':', '!', '?', '…'];
    let around = |c: char| c.is_whitespace() || AROUND.contains(&c);
    let mut text = text.to_string();
    loop {
        let mut next = unlisted(text.trim_matches(around)).trim_start_matches('#');
        if let Some((head, rest)) = next.split_once(':')
            && labels.contains(&head.trim_matches(around).to_lowercase().as_str())
        {
            next = rest;
        }
        let next = next
            .trim_end_matches(|c: char| c.is_whitespace() || END.contains(&c))
            .to_string();
        if next == text {
            return text;
        }
        text = next;
    }
}

/// R27: whether `title` is one Delia gave a note that started at `start_local` (`YYYY-MM-DD HH:MM`), when neither the
/// user nor a calendar named it: one of `defaults`, `notes.title.default` in each language, its `{0}` the start's
/// `MM-DD HH:MM`, or of `app_defaults`, `notes.title.app` in each language, its `{0}` one of the meeting `apps` and its
/// `{1}` that start; told from a title typed since as note R14 and calendar R4 tell a recording's title.
pub fn own_title(
    title: &str,
    start_local: &str,
    defaults: &[&str],
    app_defaults: &[&str],
    apps: &[&str],
) -> bool {
    let stamp = start_local.get(5..).unwrap_or(start_local);
    let mut given = defaults
        .iter()
        .map(|default| default.replace("{0}", stamp))
        .chain(app_defaults.iter().flat_map(|default| {
            apps.iter()
                .map(move |app| default.replace("{1}", stamp).replace("{0}", app))
        }));
    given.any(|given| titled(title, &given, title).is_some())
}

/// R28: one range of a script's letters, as `run.scripts` of `shared/config/llama-server.json` writes it, `0900-097F`;
/// none when it is not two code points in hexadecimal, the first not after the second.
pub fn script_range(text: &str) -> Option<(char, char)> {
    let (from, to) = text.split_once('-')?;
    let point = |hex: &str| u32::from_str_radix(hex, 16).ok().and_then(char::from_u32);
    let (from, to) = (point(from)?, point(to)?);
    (from <= to).then_some((from, to))
}

/// R28: the grammar, in llama.cpp's GBNF, under which the program on this PC writes its answer: any text without a
/// character of a script of `scripts` that `request` has no letter of, but those `request` has, as a digit or a sign
/// of its block, as a small model otherwise slips a word of a script the call never used into its answer; none when the
/// request has a letter of each.
pub fn script_grammar(request: &str, scripts: &[Vec<(char, char)>]) -> Option<String> {
    // The table is ordered by script name. Read the transcript once, retaining only
    // distinct scalars at or above the start of the lowest range.
    let first = scripts.iter().flatten().map(|&(from, _)| from).min()?;
    let present: std::collections::BTreeSet<char> =
        request.chars().filter(|&c| c >= first).collect();
    let used = |ranges: &Vec<(char, char)>| {
        ranges
            .iter()
            .any(|&(from, to)| from <= to && present.range(from..=to).any(|c| c.is_alphabetic()))
    };
    let point = |c: char| match u32::from(c) {
        n @ 0..=0xFFFF => format!(r"\u{n:04X}"),
        n => format!(r"\U{n:08X}"),
    };
    let left_out: Vec<(char, char)> = scripts
        .iter()
        .filter(|ranges| !used(ranges))
        .flatten()
        .copied()
        .collect();
    if left_out.is_empty() {
        return None;
    }
    let class: String = left_out
        .iter()
        .map(|&(from, to)| format!("{}-{}", point(from), point(to)))
        .collect();
    // What the request itself writes from those blocks, a digit or a sign, it may write back.
    let kept: String = present
        .into_iter()
        .filter(|c| left_out.iter().any(|&(from, to)| (from..=to).contains(c)))
        .map(point)
        .collect();
    Some(if kept.is_empty() {
        format!("root ::= [^{class}]*")
    } else {
        format!("root ::= ([^{class}] | [{kept}])*")
    })
}

#[cfg(test)]
mod tests {
    use super::{script_grammar, script_range};

    // spec: summary R28. The order of script names need not match scalar order.
    #[test]
    fn a_late_letter_and_repeated_signs_survive_the_whole_local_request() {
        let scripts = vec![
            vec![],
            vec![('\u{20000}', '\u{2fa1f}')],
            vec![('A', 'Z')],
            vec![('0', '9')],
        ];
        let lines = "\u{20000} 30 ".repeat(10_000) + "A";
        assert_eq!(
            script_grammar(&lines, &scripts).as_deref(),
            Some(r"root ::= ([^\u0030-\u0039] | [\u0030\u0033])*")
        );
        assert_eq!(script_grammar("", &[vec![]]), None);
    }

    // spec: summary R28
    #[test]
    fn the_program_on_this_pc_writes_no_letter_of_a_script_its_request_never_used() {
        assert_eq!(script_range("0900-097F"), Some(('\u{900}', '\u{97f}')));
        assert_eq!(
            script_range("20000-2FA1F"),
            Some(('\u{20000}', '\u{2fa1f}'))
        );
        for bad in ["097F-0900", "0900", "0900-", "x-097F", "D800-DBFF", ""] {
            assert_eq!(script_range(bad), None, "{bad}");
        }
        let scripts = vec![
            vec![('\u{900}', '\u{97f}')],
            vec![
                ('\u{3040}', '\u{30ff}'),
                ('\u{4e00}', '\u{9fff}'),
                ('\u{20000}', '\u{2fa1f}'),
            ],
        ];
        // A Russian call: both scripts are left out of the answer, whichever range of one the request touches.
        assert_eq!(
            script_grammar("Write in Russian.\n\nОбсудили релиз.", &scripts).as_deref(),
            Some(r"root ::= [^\u0900-\u097F\u3040-\u30FF\u4E00-\u9FFF\U00020000-\U0002FA1F]*")
        );
        // A call with a word in Hindi may answer with it; one with a kanji keeps the whole script.
        assert_eq!(
            script_grammar("Обсудили चर्चा.", &scripts).as_deref(),
            Some(r"root ::= [^\u3040-\u30FF\u4E00-\u9FFF\U00020000-\U0002FA1F]*")
        );
        assert_eq!(script_grammar("चर्चा 会議", &scripts), None);
        assert_eq!(script_grammar("anything", &[]), None);
        // A danda or a middle dot is no letter of its script, which stays left out but for them.
        assert_eq!(
            script_grammar("Обсудили релиз । ・ ।", &scripts).as_deref(),
            Some(concat!(
                r"root ::= ([^\u0900-\u097F\u3040-\u30FF\u4E00-\u9FFF\U00020000-\U0002FA1F]",
                r" | [\u0964\u30FB])*"
            ))
        );
    }
}
