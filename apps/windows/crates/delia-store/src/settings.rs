// Spec: docs/specs/recording.md
// Spec: docs/specs/shortcuts.md
//! The user's settings in `settings.json` (R28): the meeting language, whether launch at login was registered once
//! (setup R18), and the global Record/Stop combination (shortcuts R2). A file that cannot be read is moved aside and
//! the defaults apply.

use crate::DataDir;
use crate::json_file::{read_or_set_aside, write_json};
use delia_core::note::Language;
use delia_core::shortcut::Shortcut;
use serde::{Deserialize, Serialize};

const FILE: &str = "settings.json";

/// The user's settings. Default: Auto, launch at login not registered yet, and the combination of
/// `shared/config/shortcuts.json`.
#[derive(Clone, Debug, PartialEq)]
pub struct Settings {
    pub meeting_language: Language,
    /// Setup R18: Delia registered launch at login once, or the user chose it in Settings, so Delia never adds it again.
    pub launch_at_login_registered: bool,
    /// Shortcuts R2: the global combination for Record and Stop.
    pub record_shortcut: Shortcut,
}

impl Default for Settings {
    fn default() -> Settings {
        Settings {
            meeting_language: Language::Auto,
            launch_at_login_registered: false,
            record_shortcut: default_record_shortcut(),
        }
    }
}

/// Shortcuts R2: the global combination of a file that names none, `recordStop.windows` in
/// `shared/config/shortcuts.json`.
pub fn default_record_shortcut() -> Shortcut {
    #[derive(Deserialize)]
    #[serde(rename_all = "camelCase")]
    struct Config {
        record_stop: Platforms,
    }
    #[derive(Deserialize)]
    struct Platforms {
        windows: String,
    }
    let config: Config =
        serde_json::from_str(include_str!("../../../../../shared/config/shortcuts.json"))
            .expect("shared/config/shortcuts.json holds recordStop.windows; a test reads it");
    Shortcut::parse(&config.record_stop.windows)
        .expect("the default is a combination (shortcuts R1); a test reads it")
}

#[derive(Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
struct File {
    version: i64,
    meeting_language: String,
    /// Missing in a file written before the field: not registered yet.
    #[serde(default)]
    launch_at_login_registered: bool,
    /// Missing in a file written before the field: the default combination (shortcuts R2).
    #[serde(default)]
    record_shortcut: Option<String>,
}

/// The settings of `dir`. A missing file, or one another program holds, gives the defaults; a bad one is moved
/// aside to `settings.json.bad` first (R28).
pub fn load_settings(dir: &DataDir) -> Settings {
    read_or_set_aside(&dir.root().join(FILE), |bytes| {
        let file = serde_json::from_slice::<File>(bytes).ok()?;
        let meeting_language =
            Language::parse(&file.meeting_language).filter(|_| file.version == 1)?;
        // A value that is not a combination makes the file invalid, as a bad language does (shortcuts R2).
        let record_shortcut = match file.record_shortcut {
            Some(text) => Shortcut::parse(&text)?,
            None => default_record_shortcut(),
        };
        Some(Settings {
            meeting_language,
            launch_at_login_registered: file.launch_at_login_registered,
            record_shortcut,
        })
    })
    .unwrap_or_else(|e| {
        // The file is left as it is; the user's next change replaces it.
        eprintln!("could not read the settings: {e}");
        None
    })
    .unwrap_or_default()
}

/// Writes the settings atomically.
pub fn save_settings(dir: &DataDir, settings: &Settings) -> std::io::Result<()> {
    let file = File {
        version: 1,
        meeting_language: settings.meeting_language.as_str().to_string(),
        launch_at_login_registered: settings.launch_at_login_registered,
        record_shortcut: Some(settings.record_shortcut.text()),
    };
    write_json(&dir.root().join(FILE), &file)
}

#[cfg(test)]
mod tests {
    use super::{Settings, default_record_shortcut, load_settings, save_settings};
    use crate::DataDir;
    use delia_core::note::Language;
    use delia_core::shortcut::Shortcut;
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
                meeting_language: Language::Auto,
                ..Settings::default()
            }
        );
        save_settings(
            &dir,
            &Settings {
                meeting_language: Language::Russian,
                ..Settings::default()
            },
        )
        .unwrap();
        assert_eq!(
            load_settings(&dir),
            Settings {
                meeting_language: Language::Russian,
                ..Settings::default()
            }
        );
        let text = std::fs::read_to_string(dir.root().join("settings.json")).unwrap();
        assert_eq!(
            text,
            "{\n  \"version\": 1,\n  \"meetingLanguage\": \"ru\",\n  \"launchAtLoginRegistered\": false,\n  \"recordShortcut\": \"Ctrl+Alt+Shift+R\"\n}\n"
        );
        std::fs::write(dir.root().join("settings.json"), "not json").unwrap();
        assert_eq!(
            load_settings(&dir),
            Settings {
                meeting_language: Language::Auto,
                ..Settings::default()
            }
        );
        assert!(dir.root().join("settings.json.bad").is_file());
        assert!(!dir.root().join("settings.json").exists());
        let _ = std::fs::remove_dir_all(PathBuf::from(dir.root()));
    }

    // spec: setup R18
    #[test]
    fn the_launch_at_login_record_is_saved_and_a_file_without_it_reads_as_not_registered() {
        let dir = dir("login-record");
        std::fs::write(
            dir.root().join("settings.json"),
            "{\"version\": 1, \"meetingLanguage\": \"ru\"}",
        )
        .unwrap();
        let older = load_settings(&dir);
        assert_eq!(older.meeting_language, Language::Russian);
        assert!(!older.launch_at_login_registered);
        save_settings(
            &dir,
            &Settings {
                launch_at_login_registered: true,
                ..older
            },
        )
        .unwrap();
        assert!(load_settings(&dir).launch_at_login_registered);
        assert_eq!(load_settings(&dir).meeting_language, Language::Russian);
        let _ = std::fs::remove_dir_all(PathBuf::from(dir.root()));
    }

    // spec: shortcuts R2
    #[test]
    fn the_default_combination_comes_from_shared_config() {
        let config: serde_json::Value =
            serde_json::from_str(include_str!("../../../../../shared/config/shortcuts.json"))
                .unwrap();
        let text = config["recordStop"]["windows"].as_str().unwrap();
        assert_eq!(default_record_shortcut(), Shortcut::parse(text).unwrap());
        assert_eq!(Settings::default().record_shortcut.text(), text);
    }

    // spec: shortcuts R2
    #[test]
    fn the_combination_is_saved_and_a_file_without_it_reads_as_the_default() {
        let dir = dir("shortcut");
        // The file of every launch before the shortcut, as the run checks write it.
        std::fs::write(
            dir.root().join("settings.json"),
            "{\"version\": 1, \"meetingLanguage\": \"ru\", \"launchAtLoginRegistered\": true}",
        )
        .unwrap();
        let older = load_settings(&dir);
        assert_eq!(older.record_shortcut, default_record_shortcut());
        assert_eq!(older.meeting_language, Language::Russian);
        assert!(older.launch_at_login_registered);
        let chosen = Shortcut::parse("Ctrl+Shift+F5").unwrap();
        save_settings(
            &dir,
            &Settings {
                record_shortcut: chosen.clone(),
                ..older.clone()
            },
        )
        .unwrap();
        let text = std::fs::read_to_string(dir.root().join("settings.json")).unwrap();
        assert!(
            text.contains("\"recordShortcut\": \"Ctrl+Shift+F5\""),
            "{text}"
        );
        assert_eq!(
            load_settings(&dir),
            Settings {
                record_shortcut: chosen,
                ..older
            }
        );
        let _ = std::fs::remove_dir_all(PathBuf::from(dir.root()));
    }

    // spec: shortcuts R2
    // spec: recording R28
    #[test]
    fn a_value_that_is_not_a_combination_makes_the_file_invalid() {
        for value in ["\"Ctrl+R\"", "\"Win+Ctrl+Alt+R\"", "\"\"", "7"] {
            let dir = dir("bad-shortcut");
            let file = format!(
                "{{\"version\": 1, \"meetingLanguage\": \"ru\", \"launchAtLoginRegistered\": true, \"recordShortcut\": {value}}}"
            );
            std::fs::write(dir.root().join("settings.json"), &file).unwrap();
            assert_eq!(load_settings(&dir), Settings::default(), "{value}");
            assert_eq!(
                std::fs::read_to_string(dir.root().join("settings.json.bad")).unwrap(),
                file
            );
            let _ = std::fs::remove_dir_all(PathBuf::from(dir.root()));
        }
    }

    // spec: recording R28
    #[test]
    fn a_bad_settings_file_replaces_an_earlier_bad_one() {
        let dir = dir("bad-twice");
        let bad = dir.root().join("settings.json.bad");
        std::fs::write(&bad, "an earlier bad file").unwrap();
        std::fs::write(dir.root().join("settings.json"), "not json").unwrap();
        assert_eq!(load_settings(&dir), Settings::default());
        assert_eq!(std::fs::read_to_string(&bad).unwrap(), "not json");
        assert!(!dir.root().join("settings.json.1.bad").exists());
        let _ = std::fs::remove_dir_all(PathBuf::from(dir.root()));
    }

    // spec: recording R28
    #[test]
    fn a_settings_file_another_program_holds_is_left_alone() {
        let dir = dir("locked");
        save_settings(
            &dir,
            &Settings {
                meeting_language: Language::Russian,
                ..Settings::default()
            },
        )
        .unwrap();
        let path = dir.root().join("settings.json");
        let other = std::fs::File::open(&path).unwrap();
        other.lock().unwrap();
        assert_eq!(
            load_settings(&dir),
            Settings::default(),
            "the defaults for now"
        );
        other.unlock().unwrap();
        drop(other);
        assert!(!dir.root().join("settings.json.bad").exists());
        assert_eq!(
            load_settings(&dir).meeting_language,
            Language::Russian,
            "the file is still there"
        );
        let _ = std::fs::remove_dir_all(PathBuf::from(dir.root()));
    }
}
