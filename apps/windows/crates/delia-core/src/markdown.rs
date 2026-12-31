// Spec: docs/specs/note.md
//! The Markdown export of a note (R4), with its summary (docs/specs/summary.md R17).

use crate::note::{Line, Note};
use std::collections::HashMap;
use std::fmt::Write;

/// The words of the export that depend on the app's language.
pub struct MarkdownLabels<'a> {
    pub transcript: &'a str,
    pub minutes: &'a str,
    pub my_notes: &'a str,
    pub summary: &'a str,
}

/// The note as Markdown, exactly as the algorithm in the spec builds it, with the note's saved summary when it has one.
pub fn markdown(note: &Note, summary: Option<&str>, labels: &MarkdownLabels) -> String {
    markdown_marked(note, summary, &[], "", labels)
}

/// The note as `markdown` writes it, with the lines the user highlighted, each by its id and start with its comment,
/// under `highlights` after the summary, in the transcript's order; a mark of a line the note no longer has, by both,
/// is left out (docs/specs/marks.md R3).
pub fn markdown_marked(
    note: &Note,
    summary: Option<&str>,
    marks: &[(&str, u64, Option<&str>)],
    highlights: &str,
    labels: &MarkdownLabels,
) -> String {
    let mut out = format!(
        "# {}\n\n_{} · {} {}_",
        note.title,
        note.start_local,
        minutes(note.start_ms, note.end_ms),
        labels.minutes
    );
    if !note.speakers.is_empty() {
        let names: Vec<&str> = note.speakers.iter().map(|s| s.name.as_str()).collect();
        out += &format!("\n\n_{}_", names.join(", "));
    }
    out += "\n";
    if let Some(text) = trimmed_notes(&note.my_notes) {
        out += &format!("\n## {}\n\n{text}\n", labels.my_notes);
    }
    if let Some(text) = summary.and_then(trimmed_notes) {
        out += &format!("\n## {}\n\n{}\n", labels.summary, nested(text));
    }
    if !note.lines.is_empty() {
        let mut names = HashMap::with_capacity(note.speakers.len());
        for speaker in &note.speakers {
            names
                .entry(speaker.id.as_str())
                .or_insert(speaker.name.as_str());
        }
        let append_line = |out: &mut String, line: &Line| {
            let name = names
                .get(line.speaker.as_str())
                .copied()
                .unwrap_or(&line.speaker);
            let _ = write!(out, "**{name}** ({}): {}", clock(line.start_ms), line.text);
        };
        if !marks.is_empty() {
            let mut by_target = HashMap::with_capacity(marks.len());
            for &(id, start, comment) in marks {
                by_target.entry((id, start)).or_insert(comment);
            }
            let mut first = true;
            for line in &note.lines {
                let Some(comment) = by_target.get(&(line.id.as_str(), line.start_ms)) else {
                    continue;
                };
                if first {
                    let _ = writeln!(out, "\n## {highlights}\n");
                    first = false;
                }
                out += "- ";
                append_line(&mut out, line);
                if let Some(comment) = comment {
                    out += " — ";
                    out += comment;
                }
                out.push('\n');
            }
        }
        let _ = writeln!(out, "\n## {}", labels.transcript);
        for line in &note.lines {
            out.push('\n');
            append_line(&mut out, line);
            out.push('\n');
        }
    }
    out.split('\n')
        .map(str::trim_end)
        .collect::<Vec<_>>()
        .join("\n")
}

/// A note's length in whole minutes, as the export writes it: the nearest minute, at least one.
pub fn minutes(start_ms: i64, end_ms: Option<i64>) -> i128 {
    let end = end_ms.unwrap_or(start_ms);
    // i128: a hand-edited file can hold any two i64 times, and their difference must not overflow.
    ((end as i128 - start_ms as i128 + 30_000) / 60_000).max(1)
}

/// My notes from the start of the first line with text, so its indent stays, to the last text: the blank lines around
/// them are dropped. `None` when they hold no text.
pub(crate) fn trimmed_notes(notes: &str) -> Option<&str> {
    let first = notes.find(|c: char| !c.is_whitespace())?;
    let from = notes[..first].rfind('\n').map_or(0, |i| i + 1);
    Some(notes[from..].trim_end())
}

/// The summary with its headings moved down so the shallowest is the third level, under the export's own section,
/// and none past the sixth (summary R17). A heading is a line that is, after its indent, one to six `#` and whitespace,
/// as the note page reads it (summary R16).
fn nested(text: &str) -> String {
    let level = |line: &str| {
        let rest = line.trim_start_matches(page_space);
        let n = rest.chars().take_while(|&c| c == '#').count();
        ((1..=6).contains(&n) && rest[n..].starts_with(page_space)).then_some(n)
    };
    let more = match text.split('\n').filter_map(level).min() {
        Some(shallowest) if shallowest < 3 => 3 - shallowest,
        _ => return text.to_owned(),
    };
    text.split('\n')
        .map(|line| match level(line) {
            Some(n) => {
                let indent = line.len() - line.trim_start_matches(page_space).len();
                let added = "#".repeat((n + more).min(6) - n);
                format!("{}{added}{}", &line[..indent], &line[indent..])
            }
            None => line.to_owned(),
        })
        .collect::<Vec<_>>()
        .join("\n")
}

/// Whitespace as the note page reads an answer (summary R16), JavaScript's `\s`: Unicode `White_Space` with U+FEFF
/// and without U+0085, so the shell and the page find the same headings and tasks.
pub(crate) fn page_space(c: char) -> bool {
    (c.is_whitespace() && c != '\u{85}') || c == '\u{feff}'
}

/// `m:ss`, or `h:mm:ss` from one hour on: a line's start in the export, and the elapsed time in the tray menu.
pub fn clock(ms: u64) -> String {
    let s = ms / 1000;
    if s >= 3600 {
        format!("{}:{:02}:{:02}", s / 3600, s / 60 % 60, s % 60)
    } else {
        format!("{}:{:02}", s / 60, s % 60)
    }
}

#[cfg(test)]
mod tests {
    use super::{MarkdownLabels, markdown};
    use crate::note::{Language, Line, Note, NoteStatus, Speaker};

    const LABELS: MarkdownLabels = MarkdownLabels {
        transcript: "Transcript ",
        minutes: "min",
        my_notes: "My notes ",
        summary: "Summary",
    };

    fn plan() -> Note {
        Note {
            id: "1".to_string(),
            title: "Plan ".to_string(),
            start_ms: 0,
            end_ms: Some(20_000),
            start_local: "2025-11-03 10:00".to_string(),
            status: NoteStatus::Ready,
            language: Language::Auto,
            error: None,
            my_notes: String::new(),
            edited: false,
            sources: vec![],
            speakers: vec![Speaker {
                id: "me".to_string(),
                name: "Me".to_string(),
                color: 0,
                is_me: true,
                voice_print: None,
            }],
            lines: vec![Line {
                id: "l1".to_string(),
                speaker: "me".to_string(),
                start_ms: 2_000,
                end_ms: 3_000,
                text: "First \nsecond.\t ".to_string(),
            }],
        }
    }

    const TRANSCRIPT: &str = "## Transcript\n\n**Me** (0:02): First\nsecond.\n";

    // spec: note R4
    #[test]
    fn no_exported_line_ends_in_whitespace() {
        assert_eq!(
            markdown(&plan(), None, &LABELS),
            format!("# Plan\n\n_2025-11-03 10:00 · 1 min_\n\n_Me_\n\n{TRANSCRIPT}")
        );
    }

    // spec: note R4
    #[test]
    fn my_notes_come_before_the_transcript_without_blank_lines_around_them() {
        let head = "# Plan\n\n_2025-11-03 10:00 · 1 min_\n\n_Me_\n\n";
        let mut note = plan();
        for blank in ["", " ", "\n\n", " \t\n\u{a0}\n "] {
            note.my_notes = blank.to_string();
            assert_eq!(
                markdown(&note, None, &LABELS),
                format!("{head}{TRANSCRIPT}"),
                "{blank:?}"
            );
        }
        note.my_notes = "\n \n  - indented 😀 \n\n\nПривет\t\n\n".to_string();
        assert_eq!(
            markdown(&note, None, &LABELS),
            format!("{head}## My notes\n\n  - indented 😀\n\n\nПривет\n\n{TRANSCRIPT}")
        );

        // My notes with no transcript yet, as while recording.
        note.lines.clear();
        note.speakers.clear();
        note.my_notes = "Agenda".to_string();
        assert_eq!(
            markdown(&note, None, &LABELS),
            "# Plan\n\n_2025-11-03 10:00 · 1 min_\n\n## My notes\n\nAgenda\n"
        );
    }
}
