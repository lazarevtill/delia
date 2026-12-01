// Spec: docs/specs/note.md
//! Why a note's recording stopped by itself, `notes/<id>/stop.json` (R25), beside the note file, whose schema it leaves
//! as it is.

use crate::notes::Side;
use serde::{Deserialize, Serialize};

/// The version this app writes and reads (R25).
pub const STOP_VERSION: i64 = 1;

/// R25: why the recording stopped by itself.
#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "kebab-case")]
pub enum StopReason {
    /// Its call ended (detection R5).
    CallEnded,
    /// No one spoke for `quietStopMinutes` (recording R34).
    Quiet,
}

/// R25: what the file holds.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct StopFile {
    pub reason: StopReason,
}

/// The file as it is on disk: the version first, then what it holds.
#[derive(Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
struct OnDisk {
    version: i64,
    reason: StopReason,
}

impl Side for StopFile {
    const FILE: &'static str = "stop.json";
    const VERSION: i64 = STOP_VERSION;

    /// R25: the file as this version reads it; `None` when it is not valid.
    fn parse(bytes: &[u8]) -> Option<StopFile> {
        let on_disk: OnDisk = serde_json::from_slice(bytes).ok()?;
        (on_disk.version == STOP_VERSION).then_some(StopFile {
            reason: on_disk.reason,
        })
    }

    /// R25: indented JSON with a final newline.
    fn write(&self) -> Vec<u8> {
        let mut text = serde_json::to_string_pretty(&OnDisk {
            version: STOP_VERSION,
            reason: self.reason,
        })
        .expect("a stop file always serializes");
        text.push('\n');
        text.into_bytes()
    }
}
