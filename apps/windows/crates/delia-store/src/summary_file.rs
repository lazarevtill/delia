// Spec: docs/specs/summary.md
//! A note's summary file, `notes/<id>/summary.json` (R10, R11): its summary and the latest answer of each follow-up,
//! beside the note file, whose schema it leaves as it is.

use serde::{Deserialize, Serialize};
use std::collections::BTreeMap;

/// The version this app writes and reads (R10).
pub const SUMMARY_VERSION: i64 = 1;

/// The file's name in the note's folder.
pub(crate) const FILE: &str = "summary.json";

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

/// What a read of the file found (R11).
#[derive(Clone, Debug, PartialEq, Eq)]
pub enum Loaded {
    /// No file, or one that was not valid and is set aside now.
    None,
    File(SummaryFile),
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

/// R11: the file's version, if it is a JSON object with an integer `version`.
pub(crate) fn version(bytes: &[u8]) -> Option<i64> {
    serde_json::from_slice::<serde_json::Value>(bytes)
        .ok()?
        .get("version")?
        .as_i64()
}

/// R10, R11: the file as this version reads it; `None` when it is not valid.
pub(crate) fn parse(bytes: &[u8]) -> Option<SummaryFile> {
    let on_disk: OnDisk = serde_json::from_slice(bytes).ok()?;
    let file = SummaryFile {
        summary: on_disk.summary,
        follow_ups: on_disk.follow_ups,
    };
    (on_disk.version == SUMMARY_VERSION && valid(&file)).then_some(file)
}

/// R10: every text holds something, every id is one of lower-case letters and hyphens, and no time is negative.
fn valid(file: &SummaryFile) -> bool {
    let id = |s: &str| !s.is_empty() && s.chars().all(|c| c.is_ascii_lowercase() || c == '-');
    let summary = file.summary.as_ref().is_none_or(|s| {
        !s.text.trim().is_empty() && id(&s.template) && id(&s.preset) && s.created_ms >= 0
    });
    let answers = file.follow_ups.iter().all(|(kind, a)| {
        id(kind) && !a.text.trim().is_empty() && id(&a.preset) && a.created_ms >= 0
    });
    summary && answers
}

/// R10: the file's bytes, indented JSON with a final newline.
pub(crate) fn write(file: &SummaryFile) -> Vec<u8> {
    let mut text = serde_json::to_string_pretty(&OnDisk {
        version: SUMMARY_VERSION,
        summary: file.summary.clone(),
        follow_ups: file.follow_ups.clone(),
    })
    .expect("a summary file always serializes");
    text.push('\n');
    text.into_bytes()
}
