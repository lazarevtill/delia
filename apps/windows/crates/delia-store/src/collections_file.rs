// Spec: docs/specs/collections.md
//! The user's collections, `collections.json` in the data folder (R1, R2): read and checked, changed one at a time and
//! written whole; a file a newer version wrote is left as it is.

use crate::DataDir;
use crate::json_file::{read_or_set_aside, write_json};
use crate::summary_file::Loaded;
use serde::{Deserialize, Serialize};
use std::cell::Cell;
use std::collections::{BTreeMap, HashSet};
use std::io;

const FILE: &str = "collections.json";
/// The version this app writes and reads (R1).
pub const COLLECTIONS_VERSION: i64 = 1;
const PREFIX: &str = "collection-";

/// R1: `shared/config/collections.json`.
#[derive(Clone, Copy, Debug, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct Limits {
    pub max_collections: usize,
    pub max_name_chars: usize,
    pub max_rules: usize,
    pub max_rule_chars: usize,
}

/// R2: a rule: the kind, `title` or `person`, and its text.
#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct Rule {
    pub kind: String,
    pub text: String,
}

/// R1: one of the user's collections.
#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct Collection {
    pub id: String,
    pub name: String,
    /// R4: the summary template a note of the collection starts at, or none.
    pub template: Option<String>,
    pub rules: Vec<Rule>,
}

/// R1: what the file holds; no file is no collections, with `next` 1. `notes` holds each note sorted or moved: its
/// collection, or none for a note the rules or the user left out of every one.
#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct Collections {
    pub next: u64,
    pub collections: Vec<Collection>,
    pub notes: BTreeMap<String, Option<String>>,
}

impl Default for Collections {
    fn default() -> Collections {
        Collections {
            next: 1,
            collections: Vec::new(),
            notes: BTreeMap::new(),
        }
    }
}

/// R1 to R3: a change the user, or a note that becomes ready, makes.
#[derive(Clone, Debug, Deserialize)]
#[serde(tag = "kind", rename_all = "camelCase")]
pub enum Change {
    Add {
        name: String,
    },
    Rename {
        id: String,
        name: String,
    },
    Delete {
        id: String,
    },
    Template {
        id: String,
        template: Option<String>,
    },
    Rules {
        id: String,
        rules: Vec<Rule>,
    },
    /// R5: the user puts a note in a collection, or in none.
    Move {
        note: String,
        collection: Option<String>,
    },
    /// R5: the list moves one selection with a single write.
    MoveMany {
        notes: Vec<String>,
        collection: Option<String>,
    },
    /// R3: a note that became ready, sorted once: a note already sorted or moved stays where it is.
    Sorted {
        note: String,
        collection: Option<String>,
    },
}

/// R1, R2: why a change is refused.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum ChangeError {
    Name,
    NameLong,
    NameTaken,
    Full,
    Rule,
    RuleLong,
    Rules,
    Missing,
}

impl ChangeError {
    /// The fixture's code.
    pub fn code(self) -> &'static str {
        match self {
            ChangeError::Name => "name",
            ChangeError::NameLong => "name-long",
            ChangeError::NameTaken => "name-taken",
            ChangeError::Full => "full",
            ChangeError::Rule => "rule",
            ChangeError::RuleLong => "rule-long",
            ChangeError::Rules => "rules",
            ChangeError::Missing => "missing",
        }
    }
}

/// The file as it is on disk: the version first, then what it holds.
#[derive(Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
struct OnDisk {
    version: i64,
    next: u64,
    collections: Vec<Collection>,
    notes: BTreeMap<String, Option<String>>,
}

impl Collections {
    /// R1: the file as this version reads it; `None` when it is not valid.
    pub fn parse(bytes: &[u8], limits: Limits) -> Option<Collections> {
        let on_disk: OnDisk = serde_json::from_slice(bytes).ok()?;
        let file = Collections {
            next: on_disk.next,
            collections: on_disk.collections,
            notes: on_disk.notes,
        };
        (on_disk.version == COLLECTIONS_VERSION && file.valid(limits)).then_some(file)
    }

    /// R1: the file's bytes, indented JSON with a final newline.
    pub fn write(&self) -> Vec<u8> {
        let mut text = serde_json::to_string_pretty(&self.on_disk())
            .expect("a collections file always serializes");
        text.push('\n');
        text.into_bytes()
    }

    fn on_disk(&self) -> OnDisk {
        OnDisk {
            version: COLLECTIONS_VERSION,
            next: self.next,
            collections: self.collections.clone(),
            notes: self.notes.clone(),
        }
    }

    /// R1: `next` at least 1, at most `max_collections` collections, ids `collection-<k>` with 1 ≤ k < next and no
    /// leading zero, no id twice, no name twice ignoring case, names and rule texts within their limits with no white
    /// space at either end, rules of a known kind and at most `max_rules` a collection, a template that is not blank,
    /// and each note an id of digits whose collection is one of them or none.
    pub fn valid(&self, limits: Limits) -> bool {
        let mut ids = HashSet::new();
        let mut names = HashSet::new();
        self.next >= 1
            && self.collections.len() <= limits.max_collections
            && self.collections.iter().all(|c| {
                number(&c.id).is_some_and(|k| k < self.next)
                    && ids.insert(c.id.as_str())
                    && names.insert(folded(&c.name))
                    && text_ok(&c.name, limits.max_name_chars)
                    && c.template.as_deref().is_none_or(|t| !t.trim().is_empty())
                    && c.rules.len() <= limits.max_rules
                    && c.rules.iter().all(|r| rule_ok(r, limits))
            })
            && self.notes.iter().all(|(note, collection)| {
                valid_note_id(note) && collection.as_deref().is_none_or(|id| ids.contains(id))
            })
    }

    /// R1 to R3, R5: the collections after `change`, or why it is refused; what the user typed is trimmed first.
    pub fn changed(&self, change: &Change, limits: Limits) -> Result<Collections, ChangeError> {
        let mut after = self.clone();
        match change {
            Change::Add { name } => {
                if self.collections.len() >= limits.max_collections {
                    return Err(ChangeError::Full);
                }
                let name = self.checked_name(None, name, limits)?;
                after.collections.push(Collection {
                    id: format!("{PREFIX}{}", self.next),
                    name,
                    template: None,
                    rules: Vec::new(),
                });
                after.next += 1;
            }
            Change::Rename { id, name } => {
                let at = self.position(id)?;
                after.collections[at].name = self.checked_name(Some(id), name, limits)?;
            }
            Change::Delete { id } => {
                after.collections.remove(self.position(id)?);
                // Its notes stay, in no collection.
                for collection in after.notes.values_mut() {
                    if collection.as_deref() == Some(id.as_str()) {
                        *collection = None;
                    }
                }
            }
            Change::Template { id, template } => {
                let at = self.position(id)?;
                after.collections[at].template = template
                    .as_deref()
                    .map(str::trim)
                    .filter(|t| !t.is_empty())
                    .map(str::to_string);
            }
            Change::Rules { id, rules } => {
                let at = self.position(id)?;
                if rules.len() > limits.max_rules {
                    return Err(ChangeError::Rules);
                }
                let mut kept = Vec::with_capacity(rules.len());
                for rule in rules {
                    let text = rule.text.trim();
                    if !matches!(rule.kind.as_str(), "title" | "person") || text.is_empty() {
                        return Err(ChangeError::Rule);
                    }
                    if text.chars().count() > limits.max_rule_chars {
                        return Err(ChangeError::RuleLong);
                    }
                    kept.push(Rule {
                        kind: rule.kind.clone(),
                        text: text.to_string(),
                    });
                }
                after.collections[at].rules = kept;
            }
            Change::Move { note, collection } => {
                after.move_notes(std::slice::from_ref(note), collection.as_deref())?;
            }
            Change::MoveMany { notes, collection } => {
                after.move_notes(notes, collection.as_deref())?;
            }
            Change::Sorted { note, collection } => {
                if let Some(id) = collection {
                    self.position(id)?;
                }
                after
                    .notes
                    .entry(note.clone())
                    .or_insert(collection.clone());
            }
        }
        Ok(after)
    }

    fn move_notes(
        &mut self,
        notes: &[String],
        collection: Option<&str>,
    ) -> Result<(), ChangeError> {
        if notes.is_empty() || !notes.iter().all(|note| valid_note_id(note)) {
            return Err(ChangeError::Missing);
        }
        if let Some(id) = collection {
            self.position(id)?;
        }
        for note in notes {
            self.notes
                .insert(note.clone(), collection.map(str::to_owned));
        }
        Ok(())
    }

    /// R5: the collection of note `id`, if it is in one.
    pub fn of(&self, note: &str) -> Option<&Collection> {
        let id = self.notes.get(note)?.as_deref()?;
        self.collections.iter().find(|c| c.id == id)
    }

    fn position(&self, id: &str) -> Result<usize, ChangeError> {
        self.collections
            .iter()
            .position(|c| c.id == id)
            .ok_or(ChangeError::Missing)
    }

    /// A name, trimmed, as the collection `id` (none for a new one) may take it.
    fn checked_name(
        &self,
        id: Option<&str>,
        name: &str,
        limits: Limits,
    ) -> Result<String, ChangeError> {
        let name = name.trim();
        if name.is_empty() {
            return Err(ChangeError::Name);
        }
        if name.chars().count() > limits.max_name_chars {
            return Err(ChangeError::NameLong);
        }
        if self
            .collections
            .iter()
            .any(|c| Some(c.id.as_str()) != id && folded(&c.name) == folded(name))
        {
            return Err(ChangeError::NameTaken);
        }
        Ok(name.to_string())
    }
}

fn valid_note_id(note: &str) -> bool {
    !note.is_empty() && note.bytes().all(|b| b.is_ascii_digit())
}

/// `k` of an id `collection-<k>`: a whole number of at least 1 written without leading zeros.
fn number(id: &str) -> Option<u64> {
    let digits = id.strip_prefix(PREFIX)?;
    let leading_zero = digits.starts_with('0');
    let all_digits = !digits.is_empty() && digits.bytes().all(|b| b.is_ascii_digit());
    (all_digits && !leading_zero)
        .then(|| digits.parse().ok())
        .flatten()
}

/// A name as R1 compares it: trimmed, ignoring case.
fn folded(name: &str) -> String {
    name.trim().to_lowercase()
}

fn text_ok(text: &str, max_chars: usize) -> bool {
    !text.is_empty() && text.trim() == text && text.chars().count() <= max_chars
}

fn rule_ok(rule: &Rule, limits: Limits) -> bool {
    matches!(rule.kind.as_str(), "title" | "person") && text_ok(&rule.text, limits.max_rule_chars)
}

/// R1: the user's collections in `dir`. No file gives none; a file this version cannot read is set aside to
/// `collections.json.bad` first; one a newer version wrote is left as it is (`Newer`).
pub fn load_collections(dir: &DataDir, limits: Limits) -> io::Result<Loaded<Collections>> {
    let newer = Cell::new(false);
    let read = read_or_set_aside(&dir.root().join(FILE), |bytes| {
        if version(bytes).is_some_and(|v| v > COLLECTIONS_VERSION) {
            newer.set(true);
            return Some(None);
        }
        Collections::parse(bytes, limits).map(Some)
    })?;
    Ok(match read {
        _ if newer.get() => Loaded::Newer,
        Some(Some(collections)) => Loaded::File(collections),
        _ => Loaded::None,
    })
}

/// R1: writes the collections whole; a file that would not read back, or one over a newer version's, is refused.
pub fn save_collections(
    dir: &DataDir,
    collections: &Collections,
    limits: Limits,
) -> io::Result<()> {
    if !collections.valid(limits) {
        return Err(io::Error::new(
            io::ErrorKind::InvalidData,
            "collections.json would not read back",
        ));
    }
    if load_collections(dir, limits)? == Loaded::Newer {
        return Err(io::Error::new(
            io::ErrorKind::InvalidData,
            "a newer version of Delia wrote collections.json",
        ));
    }
    write_json(&dir.root().join(FILE), &collections.on_disk())
}

fn version(bytes: &[u8]) -> Option<i64> {
    serde_json::from_slice::<serde_json::Value>(bytes)
        .ok()?
        .get("version")?
        .as_i64()
}

#[cfg(test)]
mod tests {
    use super::{Collections, Limits, load_collections, save_collections};
    use crate::DataDir;
    use crate::summary_file::Loaded;
    use crate::tests::TempDir;
    use std::fs;

    const LIMITS: Limits = Limits {
        max_collections: 2,
        max_name_chars: 8,
        max_rules: 2,
        max_rule_chars: 12,
    };

    fn dir(name: &str) -> (TempDir, DataDir) {
        let temp = TempDir::new(name);
        let dir = DataDir::at(temp.path().to_path_buf()).unwrap();
        (temp, dir)
    }

    // spec: collections R1
    #[test]
    fn no_file_is_no_collections_and_a_save_reads_back() {
        let (_temp, dir) = dir("collections-roundtrip");
        assert_eq!(load_collections(&dir, LIMITS).unwrap(), Loaded::None);
        let collections = Collections::default()
            .changed(
                &super::Change::Add {
                    name: "Sales".into(),
                },
                LIMITS,
            )
            .unwrap();
        save_collections(&dir, &collections, LIMITS).unwrap();
        assert_eq!(
            load_collections(&dir, LIMITS).unwrap(),
            Loaded::File(collections)
        );
    }

    // spec: collections R1
    #[test]
    fn a_file_it_cannot_read_is_set_aside_and_a_newer_one_left_alone() {
        let (temp, dir) = dir("collections-bad");
        let file = temp.path().join("collections.json");
        fs::write(
            &file,
            b"{\"version\": 1, \"next\": 0, \"collections\": [], \"notes\": {}}",
        )
        .unwrap();
        assert_eq!(load_collections(&dir, LIMITS).unwrap(), Loaded::None);
        assert!(!file.exists());
        assert!(temp.path().join("collections.json.bad").exists());

        let newer =
            b"{\"version\": 2, \"next\": 1, \"collections\": [], \"notes\": {}, \"smart\": []}";
        fs::write(&file, newer).unwrap();
        assert_eq!(load_collections(&dir, LIMITS).unwrap(), Loaded::Newer);
        assert!(save_collections(&dir, &Collections::default(), LIMITS).is_err());
        assert_eq!(fs::read(&file).unwrap(), newer);
    }
}
