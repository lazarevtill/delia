// Spec: docs/specs/note.md
//! The Markdown export of a note (R4).

use crate::note::Note;

/// The two words of the export that depend on the app's language.
pub struct MarkdownLabels<'a> {
    pub transcript: &'a str,
    pub minutes: &'a str,
}

/// The note as Markdown, exactly as the algorithm in the spec builds it.
pub fn markdown(note: &Note, labels: &MarkdownLabels) -> String {
    let end = note.end_ms.unwrap_or(note.start_ms);
    // i128: a hand-edited file can hold any two i64 times, and their difference must not overflow.
    let minutes = ((end as i128 - note.start_ms as i128 + 30_000) / 60_000).max(1);
    let mut out = format!(
        "# {}\n\n_{} · {} {}_",
        note.title, note.start_local, minutes, labels.minutes
    );
    if !note.speakers.is_empty() {
        let names: Vec<&str> = note.speakers.iter().map(|s| s.name.as_str()).collect();
        out += &format!("\n\n_{}_", names.join(", "));
    }
    out += "\n";
    if !note.lines.is_empty() {
        let lines: Vec<String> = note
            .lines
            .iter()
            .map(|line| {
                let speaker = note.speakers.iter().find(|s| s.id == line.speaker);
                // A note read from a file always names a known speaker (R3); a note built in code may not.
                let name = speaker.map_or(line.speaker.as_str(), |s| s.name.as_str());
                format!("**{name}** ({}): {}", clock(line.start_ms), line.text)
            })
            .collect();
        out += &format!("\n## {}\n\n{}\n", labels.transcript, lines.join("\n\n"));
    }
    out.split('\n')
        .map(str::trim_end)
        .collect::<Vec<_>>()
        .join("\n")
}

/// `m:ss`, or `h:mm:ss` from one hour on.
fn clock(ms: u64) -> String {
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

    // spec: note R4
    #[test]
    fn no_exported_line_ends_in_whitespace() {
        let note = Note {
            id: "1".to_string(),
            title: "Plan ".to_string(),
            start_ms: 0,
            end_ms: Some(20_000),
            start_local: "2025-11-03 10:00".to_string(),
            status: NoteStatus::Ready,
            language: Language::Auto,
            error: None,
            my_notes: String::new(),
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
        };
        let labels = MarkdownLabels {
            transcript: "Transcript ",
            minutes: "min",
        };
        assert_eq!(
            markdown(&note, &labels),
            "# Plan\n\n_2025-11-03 10:00 · 1 min_\n\n_Me_\n\n## Transcript\n\n**Me** (0:02): First\nsecond.\n"
        );
    }
}
