// Spec: docs/specs/summary.md
//! The user's own summary templates, `templates.json` in the data folder (R19): read and checked, changed one at a time
//! and written whole; a file a newer version wrote is left as it is.

use crate::DataDir;
use crate::json_file::{read_or_set_aside, write_json};
use crate::summary_file::Loaded;
use serde::{Deserialize, Serialize};
use std::cell::Cell;
use std::collections::HashSet;
use std::io;

const FILE: &str = "templates.json";
/// The version this app writes and reads (R19).
pub const TEMPLATES_VERSION: i64 = 1;
const PREFIX: &str = "custom-";

/// R19: `customTemplates` of `shared/config/summary.json`.
#[derive(Clone, Copy, Debug, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct Limits {
    pub max_templates: usize,
    pub max_name_chars: usize,
    pub max_instructions_chars: usize,
}

/// R19: one of the user's templates.
#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct Template {
    pub id: String,
    pub name: String,
    pub instructions: String,
}

/// R19: what the file holds; no file is no templates, with `next` 1.
#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct Templates {
    pub next: u64,
    pub templates: Vec<Template>,
}

impl Default for Templates {
    fn default() -> Templates {
        Templates {
            next: 1,
            templates: Vec::new(),
        }
    }
}

/// R19: a change the user makes.
#[derive(Clone, Debug)]
pub enum Change {
    Add {
        name: String,
        instructions: String,
    },
    Edit {
        id: String,
        name: String,
        instructions: String,
    },
    Delete {
        id: String,
    },
}

/// R19: why a change is refused.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum ChangeError {
    Name,
    NameLong,
    NameTaken,
    Instructions,
    InstructionsLong,
    Full,
    Missing,
}

impl ChangeError {
    /// The fixture's code.
    pub fn code(self) -> &'static str {
        match self {
            ChangeError::Name => "name",
            ChangeError::NameLong => "name-long",
            ChangeError::NameTaken => "name-taken",
            ChangeError::Instructions => "instructions",
            ChangeError::InstructionsLong => "instructions-long",
            ChangeError::Full => "full",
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
    templates: Vec<Template>,
}

impl Templates {
    /// R19: the file as this version reads it; `None` when it is not valid.
    pub fn parse(bytes: &[u8], limits: Limits) -> Option<Templates> {
        let on_disk: OnDisk = serde_json::from_slice(bytes).ok()?;
        let file = Templates {
            next: on_disk.next,
            templates: on_disk.templates,
        };
        (on_disk.version == TEMPLATES_VERSION && file.valid(limits)).then_some(file)
    }

    /// R19: the file's bytes, indented JSON with a final newline.
    pub fn write(&self) -> Vec<u8> {
        let mut text = serde_json::to_string_pretty(&OnDisk {
            version: TEMPLATES_VERSION,
            next: self.next,
            templates: self.templates.clone(),
        })
        .expect("a templates file always serializes");
        text.push('\n');
        text.into_bytes()
    }

    /// R19: `next` at least 1, at most `max_templates` templates, ids `custom-<k>` with 1 ≤ k < next and no leading
    /// zero, no id twice, no name twice ignoring case, and every name and instructions text within its limit with no
    /// white space at either end.
    pub fn valid(&self, limits: Limits) -> bool {
        let mut ids = HashSet::new();
        let mut names = HashSet::new();
        self.next >= 1
            && self.templates.len() <= limits.max_templates
            && self.templates.iter().all(|t| {
                number(&t.id).is_some_and(|k| k < self.next)
                    && ids.insert(t.id.as_str())
                    && names.insert(folded(&t.name))
                    && text_ok(&t.name, limits.max_name_chars)
                    && text_ok(&t.instructions, limits.max_instructions_chars)
            })
    }

    /// R19: the templates after `change`, or why it is refused; what the user typed is trimmed first.
    pub fn changed(&self, change: &Change, limits: Limits) -> Result<Templates, ChangeError> {
        let mut after = self.clone();
        match change {
            Change::Add { name, instructions } => {
                if self.templates.len() >= limits.max_templates {
                    return Err(ChangeError::Full);
                }
                let (name, instructions) = self.checked(None, name, instructions, limits)?;
                after.templates.push(Template {
                    id: format!("{PREFIX}{}", self.next),
                    name,
                    instructions,
                });
                after.next += 1;
            }
            Change::Edit {
                id,
                name,
                instructions,
            } => {
                let at = self.position(id)?;
                let (name, instructions) = self.checked(Some(id), name, instructions, limits)?;
                after.templates[at] = Template {
                    id: id.clone(),
                    name,
                    instructions,
                };
            }
            Change::Delete { id } => {
                after.templates.remove(self.position(id)?);
            }
        }
        Ok(after)
    }

    /// The template with this id.
    pub fn get(&self, id: &str) -> Option<&Template> {
        self.templates.iter().find(|t| t.id == id)
    }

    fn position(&self, id: &str) -> Result<usize, ChangeError> {
        self.templates
            .iter()
            .position(|t| t.id == id)
            .ok_or(ChangeError::Missing)
    }

    /// A name and instructions, trimmed, as the template `id` (none for a new one) may take them.
    fn checked(
        &self,
        id: Option<&str>,
        name: &str,
        instructions: &str,
        limits: Limits,
    ) -> Result<(String, String), ChangeError> {
        let (name, instructions) = (name.trim(), instructions.trim());
        if name.is_empty() {
            return Err(ChangeError::Name);
        }
        if name.chars().count() > limits.max_name_chars {
            return Err(ChangeError::NameLong);
        }
        if self
            .templates
            .iter()
            .any(|t| Some(t.id.as_str()) != id && folded(&t.name) == folded(name))
        {
            return Err(ChangeError::NameTaken);
        }
        if instructions.is_empty() {
            return Err(ChangeError::Instructions);
        }
        if instructions.chars().count() > limits.max_instructions_chars {
            return Err(ChangeError::InstructionsLong);
        }
        Ok((name.to_string(), instructions.to_string()))
    }
}

/// `k` of an id `custom-<k>`: a whole number of at least 1 written without leading zeros.
fn number(id: &str) -> Option<u64> {
    let digits = id.strip_prefix(PREFIX)?;
    let leading_zero = digits.starts_with('0');
    let all_digits = !digits.is_empty() && digits.bytes().all(|b| b.is_ascii_digit());
    (all_digits && !leading_zero)
        .then(|| digits.parse().ok())
        .flatten()
}

/// A name as R19 compares it: trimmed, ignoring case.
fn folded(name: &str) -> String {
    name.trim().to_lowercase()
}

fn text_ok(text: &str, max_chars: usize) -> bool {
    !text.is_empty() && text.trim() == text && text.chars().count() <= max_chars
}

/// R19: the user's templates in `dir`. No file gives none; a file this version cannot read is set aside to
/// `templates.json.bad` first; one a newer version wrote is left as it is (`Newer`).
pub fn load_templates(dir: &DataDir, limits: Limits) -> io::Result<Loaded<Templates>> {
    let newer = Cell::new(false);
    let read = read_or_set_aside(&dir.root().join(FILE), |bytes| {
        if version(bytes).is_some_and(|v| v > TEMPLATES_VERSION) {
            newer.set(true);
            return Some(None);
        }
        Templates::parse(bytes, limits).map(Some)
    })?;
    Ok(match read {
        _ if newer.get() => Loaded::Newer,
        Some(Some(templates)) => Loaded::File(templates),
        _ => Loaded::None,
    })
}

/// R19: writes the templates whole; a file that would not read back, or one over a newer version's, is refused.
pub fn save_templates(dir: &DataDir, templates: &Templates, limits: Limits) -> io::Result<()> {
    if !templates.valid(limits) {
        return Err(io::Error::new(
            io::ErrorKind::InvalidData,
            "templates.json would not read back",
        ));
    }
    if load_templates(dir, limits)? == Loaded::Newer {
        return Err(io::Error::new(
            io::ErrorKind::InvalidData,
            "a newer version of Delia wrote templates.json",
        ));
    }
    write_json(
        &dir.root().join(FILE),
        &OnDisk {
            version: TEMPLATES_VERSION,
            next: templates.next,
            templates: templates.templates.clone(),
        },
    )
}

fn version(bytes: &[u8]) -> Option<i64> {
    serde_json::from_slice::<serde_json::Value>(bytes)
        .ok()?
        .get("version")?
        .as_i64()
}

#[cfg(test)]
mod tests {
    use super::{Limits, Templates, load_templates, save_templates};
    use crate::DataDir;
    use crate::summary_file::Loaded;
    use crate::tests::TempDir;
    use std::fs;

    const LIMITS: Limits = Limits {
        max_templates: 2,
        max_name_chars: 8,
        max_instructions_chars: 12,
    };

    fn dir(name: &str) -> (TempDir, DataDir) {
        let temp = TempDir::new(name);
        let dir = DataDir::at(temp.path().to_path_buf()).unwrap();
        (temp, dir)
    }

    // spec: summary R19
    #[test]
    fn no_file_is_no_templates_and_a_save_reads_back() {
        let (_temp, dir) = dir("templates-roundtrip");
        assert_eq!(load_templates(&dir, LIMITS).unwrap(), Loaded::None);
        let templates = Templates::default()
            .changed(
                &super::Change::Add {
                    name: "Sales".into(),
                    instructions: "Notes".into(),
                },
                LIMITS,
            )
            .unwrap();
        save_templates(&dir, &templates, LIMITS).unwrap();
        assert_eq!(
            load_templates(&dir, LIMITS).unwrap(),
            Loaded::File(templates)
        );
    }

    // spec: summary R19
    #[test]
    fn a_file_it_cannot_read_is_set_aside_and_a_newer_one_left_alone() {
        let (temp, dir) = dir("templates-bad");
        let file = temp.path().join("templates.json");
        fs::write(&file, b"{\"version\": 1, \"next\": 0, \"templates\": []}").unwrap();
        assert_eq!(load_templates(&dir, LIMITS).unwrap(), Loaded::None);
        assert!(!file.exists());
        assert!(temp.path().join("templates.json.bad").exists());

        let newer = b"{\"version\": 2, \"next\": 1, \"templates\": [], \"folders\": []}";
        fs::write(&file, newer).unwrap();
        assert_eq!(load_templates(&dir, LIMITS).unwrap(), Loaded::Newer);
        assert!(save_templates(&dir, &Templates::default(), LIMITS).is_err());
        assert_eq!(fs::read(&file).unwrap(), newer);
    }
}
