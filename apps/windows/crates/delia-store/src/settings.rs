// Spec: docs/specs/recording.md
//! The user's settings in `settings.json` (R28): the meeting language. A file that cannot be read is moved aside
//! and the defaults apply.

use crate::DataDir;
use crate::atomic::write_atomic;
use delia_core::note::Language;
use serde::{Deserialize, Serialize};
use std::fs;
use std::path::PathBuf;

const FILE: &str = "settings.json";

/// The user's settings. Default: Auto.
#[derive(Clone, Debug, PartialEq)]
pub struct Settings {
    pub meeting_language: Language,
}

impl Default for Settings {
    fn default() -> Settings {
        Settings {
            meeting_language: Language::Auto,
        }
    }
}

#[derive(Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
struct File {
    version: i64,
    meeting_language: String,
}

fn as_str(language: Language) -> &'static str {
    match language {
        Language::Auto => "auto",
        Language::Russian => "ru",
    }
}

fn from_str(text: &str) -> Option<Language> {
    match text {
        "auto" => Some(Language::Auto),
        "ru" => Some(Language::Russian),
        _ => None,
    }
}

/// The settings of `dir`; a missing file gives the defaults, and an unreadable one is moved aside to
/// `settings.json.bad` first (R28).
pub fn load_settings(dir: &DataDir) -> Settings {
    let path = dir.root().join(FILE);
    match fs::read(&path) {
        Ok(bytes) => match serde_json::from_slice::<File>(&bytes) {
            Ok(file) if file.version == 1 => match from_str(&file.meeting_language) {
                Some(meeting_language) => Settings { meeting_language },
                None => move_aside(&path),
            },
            _ => move_aside(&path),
        },
        Err(e) if e.kind() == std::io::ErrorKind::NotFound => Settings::default(),
        Err(_) => move_aside(&path),
    }
}

/// Writes the settings atomically.
pub fn save_settings(dir: &DataDir, settings: &Settings) -> std::io::Result<()> {
    let file = File {
        version: 1,
        meeting_language: as_str(settings.meeting_language).to_string(),
    };
    write_atomic(
        &dir.root().join(FILE),
        &(serde_json::to_vec_pretty(&file)? as std::vec::Vec<u8>),
    )
}

/// `settings.json.bad`, the next free name; the defaults then apply (R28).
fn move_aside(path: &PathBuf) -> Settings {
    let mut bad = path.with_extension("json.bad");
    let mut n = 1;
    while bad.exists() {
        bad = path.with_file_name(format!("settings.json.{n}.bad"));
        n += 1;
    }
    let _ = fs::rename(path, bad);
    Settings::default()
}

#[cfg(test)]
mod tests {
    use super::{Settings, load_settings, save_settings};
    use crate::DataDir;
    use delia_core::note::Language;
    use std::path::PathBuf;

    fn dir(name: &str) -> DataDir {
        let root =
            std::env::temp_dir().join(format!("delia-settings-{}-{name}", std::process::id()));
        let _ = std::fs::remove_dir_all(&root);
        std::fs::create_dir_all(&root).unwrap();
        DataDir::at(root).unwrap()
    }

    // spec: recording R28
    #[test]
    fn settings_default_save_reload_and_bad_file_moved_aside() {
        let dir = dir("roundtrip");
        assert_eq!(
            load_settings(&dir),
            Settings {
                meeting_language: Language::Auto
            }
        );
        save_settings(
            &dir,
            &Settings {
                meeting_language: Language::Russian,
            },
        )
        .unwrap();
        assert_eq!(
            load_settings(&dir),
            Settings {
                meeting_language: Language::Russian
            }
        );
        let text = std::fs::read_to_string(dir.root().join("settings.json")).unwrap();
        assert_eq!(
            text,
            "{\n  \"version\": 1,\n  \"meetingLanguage\": \"ru\"\n}"
        );
        std::fs::write(dir.root().join("settings.json"), "not json").unwrap();
        assert_eq!(
            load_settings(&dir),
            Settings {
                meeting_language: Language::Auto
            }
        );
        assert!(dir.root().join("settings.json.bad").is_file());
        assert!(!dir.root().join("settings.json").exists());
        let _ = std::fs::remove_dir_all(PathBuf::from(dir.root()));
    }
}
