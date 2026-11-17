// Spec: docs/specs/vocabulary.md
//! The user's vocabulary, `vocabulary.json` in the data folder (R1): each word or phrase as the engine hears it and
//! as the user writes it; read and checked, and written whole; a file a newer version wrote is left as it is.

use crate::DataDir;
use crate::json_file::{read_or_set_aside, write_json};
use crate::summary_file::Loaded;
use serde::{Deserialize, Serialize};
use std::cell::Cell;
use std::collections::HashSet;
use std::io;

const FILE: &str = "vocabulary.json";
/// The version this app writes and reads (R1).
pub const VOCABULARY_VERSION: i64 = 1;

/// R1: `shared/config/vocabulary.json`.
#[derive(Clone, Copy, Debug, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct Limits {
    pub max_entries: usize,
    pub max_chars: usize,
}

/// R1: a word or phrase as heard, and as the user writes it.
#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct Entry {
    pub heard: String,
    pub written: String,
}

/// R1: why the entries the user saves are refused.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum VocabularyError {
    Blank,
    Long,
    Twice,
    Full,
}

impl VocabularyError {
    /// The fixture's code.
    pub fn code(self) -> &'static str {
        match self {
            VocabularyError::Blank => "blank",
            VocabularyError::Long => "long",
            VocabularyError::Twice => "twice",
            VocabularyError::Full => "full",
        }
    }
}

#[derive(Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
struct OnDisk {
    version: i64,
    entries: Vec<Entry>,
}

/// R1: the entries as typed, each trimmed and its heard words apart by one space; refused when one is blank, longer
/// than `max_chars`, heard twice ignoring case, or there are more than `max_entries`.
pub fn checked(entries: &[Entry], limits: Limits) -> Result<Vec<Entry>, VocabularyError> {
    if entries.len() > limits.max_entries {
        return Err(VocabularyError::Full);
    }
    let mut heard = HashSet::new();
    let mut out = Vec::with_capacity(entries.len());
    for entry in entries {
        let said = entry.heard.split_whitespace().collect::<Vec<_>>().join(" ");
        let written = entry.written.trim().to_string();
        if said.is_empty() || written.is_empty() {
            return Err(VocabularyError::Blank);
        }
        if said.chars().count() > limits.max_chars || written.chars().count() > limits.max_chars {
            return Err(VocabularyError::Long);
        }
        // Caseless as the match is, Greek's final sigma as any other.
        if !heard.insert(said.to_lowercase().replace('ς', "σ")) {
            return Err(VocabularyError::Twice);
        }
        out.push(Entry {
            heard: said,
            written,
        });
    }
    Ok(out)
}

/// R1: a file of this version whose entries are as `checked` leaves them.
fn parse(bytes: &[u8], limits: Limits) -> Option<Vec<Entry>> {
    let on_disk: OnDisk = serde_json::from_slice(bytes).ok()?;
    if on_disk.version != VOCABULARY_VERSION {
        return None;
    }
    checked(&on_disk.entries, limits)
        .ok()
        .filter(|kept| *kept == on_disk.entries)
}

fn version(bytes: &[u8]) -> Option<i64> {
    serde_json::from_slice::<serde_json::Value>(bytes)
        .ok()?
        .get("version")?
        .as_i64()
}

/// R1: the user's vocabulary in `dir`. No file gives none; a file this version cannot read is set aside to
/// `vocabulary.json.bad` first; one a newer version wrote is left as it is (`Newer`).
pub fn load_vocabulary(dir: &DataDir, limits: Limits) -> io::Result<Loaded<Vec<Entry>>> {
    let newer = Cell::new(false);
    let read = read_or_set_aside(&dir.root().join(FILE), |bytes| {
        if version(bytes).is_some_and(|v| v > VOCABULARY_VERSION) {
            newer.set(true);
            return Some(None);
        }
        parse(bytes, limits).map(Some)
    })?;
    Ok(match read {
        _ if newer.get() => Loaded::Newer,
        Some(Some(entries)) => Loaded::File(entries),
        _ => Loaded::None,
    })
}

/// R1: writes the entries whole, once checked; one over a newer version's file is refused.
pub fn save_vocabulary(dir: &DataDir, entries: &[Entry], limits: Limits) -> io::Result<()> {
    if checked(entries, limits).ok().as_deref() != Some(entries) {
        return Err(io::Error::new(
            io::ErrorKind::InvalidData,
            "vocabulary.json would not read back",
        ));
    }
    if load_vocabulary(dir, limits)? == Loaded::Newer {
        return Err(io::Error::new(
            io::ErrorKind::InvalidData,
            "a newer version of Delia wrote vocabulary.json",
        ));
    }
    write_json(
        &dir.root().join(FILE),
        &OnDisk {
            version: VOCABULARY_VERSION,
            entries: entries.to_vec(),
        },
    )
}

#[cfg(test)]
mod tests {
    use super::{Entry, Limits, load_vocabulary, save_vocabulary};
    use crate::DataDir;
    use crate::summary_file::Loaded;
    use crate::tests::TempDir;
    use std::fs;

    const LIMITS: Limits = Limits {
        max_entries: 2,
        max_chars: 12,
    };

    fn entry(heard: &str, written: &str) -> Entry {
        Entry {
            heard: heard.into(),
            written: written.into(),
        }
    }

    // spec: vocabulary R1
    #[test]
    fn no_file_is_none_a_save_reads_back_and_a_newer_file_is_left_alone() {
        let temp = TempDir::new("vocabulary");
        let dir = DataDir::at(temp.path().to_path_buf()).unwrap();
        assert_eq!(load_vocabulary(&dir, LIMITS).unwrap(), Loaded::None);
        let entries = vec![entry("concord", "Konkord")];
        save_vocabulary(&dir, &entries, LIMITS).unwrap();
        assert_eq!(
            load_vocabulary(&dir, LIMITS).unwrap(),
            Loaded::File(entries)
        );
        let file = temp.path().join("vocabulary.json");
        fs::write(
            &file,
            b"{\"version\": 1, \"entries\": [{\"heard\": \" x\", \"written\": \"y\"}]}",
        )
        .unwrap();
        assert_eq!(load_vocabulary(&dir, LIMITS).unwrap(), Loaded::None);
        assert!(temp.path().join("vocabulary.json.bad").exists());
        let newer = b"{\"version\": 2, \"entries\": [], \"hotwords\": true}";
        fs::write(&file, newer).unwrap();
        assert_eq!(load_vocabulary(&dir, LIMITS).unwrap(), Loaded::Newer);
        assert!(save_vocabulary(&dir, &[], LIMITS).is_err());
        assert_eq!(fs::read(&file).unwrap(), newer);
    }
}
