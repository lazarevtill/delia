// Spec: docs/specs/summary.md
//! A note's summary file, `notes/<id>/summary.json` (R10, R11): its summary and the latest answer of each follow-up,
//! beside the note file, whose schema it leaves as it is.

use crate::notes::Side;
use serde::{Deserialize, Serialize};
use std::collections::BTreeMap;

/// The newest version this app reads and writes (R10): a file is version 2 exactly when an id holds a digit, as the
/// user's own templates' ids do, else 1, so a Delia that reads only version 1 leaves it alone (R11).
pub const SUMMARY_VERSION: i64 = 2;

/// R10: what the file holds.
#[derive(Clone, Debug, Default, PartialEq, Eq)]
pub struct SummaryFile {
    pub summary: Option<Summary>,
    /// The latest answer of each follow-up, by its id in `shared/config/summary.json`.
    pub follow_ups: BTreeMap<String, Answer>,
}

/// R10: the summary, with the template it was written with.
#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[serde(deny_unknown_fields, rename_all = "camelCase")]
pub struct Summary {
    pub text: String,
    pub template: String,
    pub preset: String,
    pub model: String,
    pub created_ms: i64,
}

/// R10: one follow-up's answer.
#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[serde(deny_unknown_fields, rename_all = "camelCase")]
pub struct Answer {
    pub text: String,
    pub preset: String,
    pub model: String,
    pub created_ms: i64,
}

/// What a read of a note's side file found: this one (R11), or the meeting file (people R2).
#[derive(Clone, Debug, PartialEq, Eq)]
pub enum Loaded<T = SummaryFile> {
    /// No file, or one that was not valid and is set aside now.
    None,
    File(T),
    /// A file a newer version wrote: left as it is, and never written over.
    Newer,
}

/// The file as it is on disk: the version first, then what it holds.
#[derive(Serialize, Deserialize)]
#[serde(deny_unknown_fields, rename_all = "camelCase")]
struct OnDisk {
    version: i64,
    summary: Option<Summary>,
    follow_ups: BTreeMap<String, Answer>,
}

impl Side for SummaryFile {
    const FILE: &'static str = "summary.json";
    const VERSION: i64 = SUMMARY_VERSION;

    /// R10, R11: the file as this version reads it; `None` when it is not valid.
    fn parse(bytes: &[u8]) -> Option<SummaryFile> {
        let on_disk: OnDisk = serde_json::from_slice(bytes).ok()?;
        let file = SummaryFile {
            summary: on_disk.summary,
            follow_ups: on_disk.follow_ups,
        };
        (on_disk.version == file.version() && valid(&file)).then_some(file)
    }

    /// R10: the file's bytes, indented JSON with a final newline.
    fn write(&self) -> Vec<u8> {
        let mut text = serde_json::to_string_pretty(&OnDisk {
            version: self.version(),
            summary: self.summary.clone(),
            follow_ups: self.follow_ups.clone(),
        })
        .expect("a summary file always serializes");
        text.push('\n');
        text.into_bytes()
    }
}

impl SummaryFile {
    /// R10: 2 when an id holds a digit, else 1.
    fn version(&self) -> i64 {
        let digit = |s: &str| s.bytes().any(|b| b.is_ascii_digit());
        let summary = self
            .summary
            .as_ref()
            .is_some_and(|s| digit(&s.template) || digit(&s.preset));
        let answers = self
            .follow_ups
            .iter()
            .any(|(kind, a)| digit(kind) || digit(&a.preset));
        if summary || answers { 2 } else { 1 }
    }
}

/// R10: every text holds something, every id is one of lower-case letters, digits and hyphens, and no time is negative.
fn valid(file: &SummaryFile) -> bool {
    let id = |s: &str| {
        !s.is_empty()
            && s.chars()
                .all(|c| c.is_ascii_lowercase() || c.is_ascii_digit() || c == '-')
    };
    let summary = file.summary.as_ref().is_none_or(|s| {
        !s.text.trim().is_empty() && id(&s.template) && id(&s.preset) && s.created_ms >= 0
    });
    let answers = file.follow_ups.iter().all(|(kind, a)| {
        id(kind) && !a.text.trim().is_empty() && id(&a.preset) && a.created_ms >= 0
    });
    summary && answers
}
