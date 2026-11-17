// Spec: docs/specs/summary.md
//! What a summary or a follow-up asks the engine (R1 to R3): the system text, the user's text in its fixed order, and,
//! for a transcript too long for one request, the parts it is read in and the request built from their notes.

use crate::markdown::{clock, trimmed_notes};

/// The prompt text of `shared/config/summary.json` (`prompt`), as the request builder takes it.
pub struct Prompt<'a> {
    pub system: &'a str,
    pub part_system: &'a str,
    pub labels: Labels<'a>,
}

/// The section labels of the user's text; `{0}` and `{1}` are a part's number and the number of parts.
pub struct Labels<'a> {
    pub title: &'a str,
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

/// What a request is built from: the note, and for a follow-up the note's summary, if it has one.
pub struct Input<'a> {
    pub title: &'a str,
    pub my_notes: &'a str,
    pub lines: Vec<Line<'a>>,
    pub summary: Option<&'a str>,
}

/// One request: its system text and the user's text.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Request {
    pub system: String,
    pub user: String,
}

/// R3: one request, or the part requests whose answers `from_parts` turns into the last one.
#[derive(Debug, PartialEq, Eq)]
pub enum Plan {
    Single(Request),
    Parts(Vec<Request>),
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
            system: system(prompt, instructions),
            user,
        }));
    }
    let budget = (max_chars as f64 * part_share) as usize;
    let parts = split(&lines, budget);
    let n = parts.len();
    Ok(Plan::Parts(
        parts
            .iter()
            .enumerate()
            .map(|(i, part)| Request {
                system: prompt.part_system.to_string(),
                user: format!(
                    "{}: {}\n\n{}:\n{}",
                    prompt.labels.title,
                    input.title,
                    numbered(prompt.labels.transcript_part, i + 1, n),
                    part.join("\n")
                ),
            })
            .collect(),
    ))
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
        system: system(prompt, instructions),
        user,
    })
}

/// R2: the shared system text, then the template's or the follow-up's instructions.
fn system(prompt: &Prompt, instructions: &str) -> String {
    format!("{}\n\n{}", prompt.system, instructions)
}

/// R1: the sections before the transcript: the title, My notes and, for a follow-up, the summary.
fn head(prompt: &Prompt, input: &Input) -> Vec<String> {
    let mut sections = vec![format!("{}: {}", prompt.labels.title, input.title)];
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
