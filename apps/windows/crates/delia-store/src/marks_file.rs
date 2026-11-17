// Spec: docs/specs/marks.md
//! A note's marks, `notes/<id>/marks.json` (R1): the transcript lines the user highlighted, each with an optional
//! comment, beside the note file, whose schema it leaves as it is.

use crate::notes::Side;
use serde::{Deserialize, Serialize};
use std::collections::HashSet;
use std::sync::LazyLock;

/// The version this app writes and reads (R1).
pub const MARKS_VERSION: i64 = 1;

/// R1: a highlighted line, by its id and start, and the user's comment on it.
#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[serde(deny_unknown_fields, rename_all = "camelCase")]
pub struct Mark {
    pub line: String,
    pub start_ms: u64,
    pub comment: Option<String>,
}

/// R1: what the file holds, in the order the lines were highlighted.
#[derive(Clone, Debug, Default, PartialEq, Eq)]
pub struct MarksFile {
    pub marks: Vec<Mark>,
}

/// The limits of `shared/config/marks.json`.
#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct Limits {
    pub max_marks: usize,
    pub max_comment_chars: usize,
}

pub static LIMITS: LazyLock<Limits> = LazyLock::new(|| {
    serde_json::from_str(include_str!("../../../../../shared/config/marks.json"))
        .expect("shared/config/marks.json is valid; the fixture test reads files against it")
});

/// The file as it is on disk: the version first, then what it holds.
#[derive(Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
struct OnDisk {
    version: i64,
    marks: Vec<Mark>,
}

/// R1: at most `maxMarks` marks, each of a line id that is not blank and marked once, its comment none or text that
/// is not blank, has no white space at either end and is at most `maxCommentChars` characters.
pub fn valid(file: &MarksFile) -> bool {
    let mut lines = HashSet::new();
    file.marks.len() <= LIMITS.max_marks
        && file.marks.iter().all(|m| {
            !m.line.trim().is_empty()
                && lines.insert(m.line.as_str())
                && m.comment.as_deref().is_none_or(|c| {
                    !c.is_empty() && c.trim() == c && c.chars().count() <= LIMITS.max_comment_chars
                })
        })
}

impl Side for MarksFile {
    const FILE: &'static str = "marks.json";
    const VERSION: i64 = MARKS_VERSION;

    /// R1: the file as this version reads it; `None` when it is not valid.
    fn parse(bytes: &[u8]) -> Option<MarksFile> {
        let on_disk: OnDisk = serde_json::from_slice(bytes).ok()?;
        let file = MarksFile {
            marks: on_disk.marks,
        };
        (on_disk.version == MARKS_VERSION && valid(&file)).then_some(file)
    }

    /// R1: indented JSON with a final newline.
    fn write(&self) -> Vec<u8> {
        let mut text = serde_json::to_string_pretty(&OnDisk {
            version: MARKS_VERSION,
            marks: self.marks.clone(),
        })
        .expect("a marks file always serializes");
        text.push('\n');
        text.into_bytes()
    }
}

/// R2: why a change of the marks is refused.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum MarkError {
    CommentLong,
    Full,
}

impl MarksFile {
    /// R2: the marks with `line`, which starts at `start_ms`, highlighted with `comment`, trimmed and none when blank,
    /// in place of its mark when it has one, else last; or without it when `marked` is false.
    pub fn changed(
        &self,
        line: &str,
        start_ms: u64,
        marked: bool,
        comment: Option<&str>,
    ) -> Result<MarksFile, MarkError> {
        let mut after = self.clone();
        let at = after.marks.iter().position(|m| m.line == line);
        if !marked {
            if let Some(at) = at {
                after.marks.remove(at);
            }
            return Ok(after);
        }
        let comment = comment.map(str::trim).filter(|c| !c.is_empty());
        if comment.is_some_and(|c| c.chars().count() > LIMITS.max_comment_chars) {
            return Err(MarkError::CommentLong);
        }
        let mark = Mark {
            line: line.to_string(),
            start_ms,
            comment: comment.map(str::to_string),
        };
        match at {
            Some(at) => after.marks[at] = mark,
            None if after.marks.len() >= LIMITS.max_marks => return Err(MarkError::Full),
            None => after.marks.push(mark),
        }
        Ok(after)
    }
}
