// Spec: docs/specs/note.md
//! Where a note's recording lost sound, `notes/<id>/losses.json` (R29), beside the note file, whose schema it leaves as
//! it is.

use crate::notes::Side;
use delia_core::losses::Loss;
use delia_core::note::SourceKind;
use serde::{Deserialize, Serialize};

/// The version this app writes and reads (R29).
pub const LOSSES_VERSION: i64 = 1;

/// R29: the places, the microphone's first, each source's in the recording's order; none when nothing was lost.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct LossesFile {
    pub losses: Vec<Loss>,
}

/// The file as it is on disk: the version first, then what it holds.
#[derive(Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
struct OnDisk {
    version: i64,
    losses: Vec<Place>,
}

#[derive(Serialize, Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
struct Place {
    source: String,
    start_ms: u64,
    length_ms: u64,
}

impl Side for LossesFile {
    const FILE: &'static str = "losses.json";
    const VERSION: i64 = LOSSES_VERSION;

    /// R29: the file as this version reads it; `None` when it is not valid.
    fn parse(bytes: &[u8]) -> Option<LossesFile> {
        let on_disk: OnDisk = serde_json::from_slice(bytes).ok()?;
        if on_disk.version != LOSSES_VERSION {
            return None;
        }
        let losses = on_disk
            .losses
            .into_iter()
            .map(|place| {
                Some(Loss {
                    source: SourceKind::parse(&place.source)?,
                    start_ms: place.start_ms,
                    length_ms: place.length_ms,
                })
            })
            .collect::<Option<_>>()?;
        Some(LossesFile { losses })
    }

    /// R29: indented JSON with a final newline.
    fn write(&self) -> Vec<u8> {
        let mut text = serde_json::to_string_pretty(&OnDisk {
            version: LOSSES_VERSION,
            losses: self
                .losses
                .iter()
                .map(|loss| Place {
                    source: loss.source.as_str().into(),
                    start_ms: loss.start_ms,
                    length_ms: loss.length_ms,
                })
                .collect(),
        })
        .expect("a losses file always serializes");
        text.push('\n');
        text.into_bytes()
    }
}
