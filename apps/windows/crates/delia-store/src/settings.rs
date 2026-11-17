// Spec: docs/specs/recording.md
// Spec: docs/specs/shortcuts.md
// Spec: docs/specs/detection.md
//! The user's settings in `settings.json` (R28): whether launch at login was registered once (setup R18), the global Record/Stop combination (shortcuts R2), whether the floating pill shows (R40), and whether
//! meetings are detected and recorded by themselves (detection R6). A bad
//! file is moved aside and the defaults apply; while another program holds the file at launch, the defaults apply and
//! this launch saves nothing.

use crate::DataDir;
use crate::json_file::{read_or_set_aside, write_json};
use delia_core::shortcut::Shortcut;
use serde::{Deserialize, Serialize};
use std::collections::BTreeMap;
use std::sync::LazyLock;

const FILE: &str = "settings.json";

/// The user's settings. Default: launch at login not registered yet, the combination of
/// `shared/config/shortcuts.json`, the pill shown, and meetings detected but never recorded without a click.
#[derive(Clone, Debug, PartialEq)]
pub struct Settings {
    /// Setup R18: Delia registered launch at login once, or the user chose it in Settings, so Delia never adds it again.
    pub launch_at_login_registered: bool,
    /// Shortcuts R2: the global combination for Record and Stop.
    pub record_shortcut: Shortcut,
    /// Recording R40: the floating pill shows.
    pub show_pill: bool,
    /// Detection R6: a meeting app on the microphone is offered.
    pub detect_meetings: bool,
    /// Detection R6: a meeting app's offer records with no question, while detection is on.
    pub record_meetings: bool,
    /// Summary R12: the summary engine the user chose, by its id in `shared/config/summary.json`; none until they do.
    pub summary_engine: Option<String>,
    /// Summary R12: each engine's base URL and model, where the user changed them from the config's.
    pub summary_engines: BTreeMap<String, EngineChoice>,
    /// Summary R20: the default template, by its id; none until the user chooses one.
    pub summary_template: Option<String>,
    /// Mcp R1: the local MCP server may answer AI apps; off until the user turns it on.
    pub mcp_server: bool,
    /// Webhook R1: what the webhook gets, `json` or `slack`; none for JSON.
    pub webhook_format: Option<String>,
    /// Fillers R2: transcripts are shown and exported without filler words; on until the user turns it off.
    pub hide_fillers: bool,
    /// R43: the audio budget in gigabytes the user chose; none for `audioRetentionBytes`.
    pub audio_budget_gb: Option<u32>,
    /// R43: the days a ready note's audio is kept; none for no limit.
    pub keep_audio_days: Option<u32>,
    /// R28: `settings.json` was there but still held by another program at launch, so these are the defaults, and
    /// this launch saves nothing that would replace what the file holds.
    pub unreadable: bool,
}

impl Default for Settings {
    fn default() -> Settings {
        Settings {
            launch_at_login_registered: false,
            record_shortcut: default_record_shortcut(),
            show_pill: true,
            detect_meetings: true,
            record_meetings: false,
            summary_engine: None,
            summary_engines: BTreeMap::new(),
            summary_template: None,
            mcp_server: false,
            webhook_format: None,
            hide_fillers: true,
            audio_budget_gb: None,
            keep_audio_days: None,
            unreadable: false,
        }
    }
}

/// Summary R12: an engine's base URL and model as the user set them.
#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct EngineChoice {
    pub base_url: String,
    pub model: String,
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

/// `shared/config/retention.json`: the budgets and the days kept the user may choose (recording R43).
#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct RetentionChoices {
    pub budget_choices_gb: Vec<u32>,
    pub keep_days_choices: Vec<u32>,
}

pub static RETENTION: LazyLock<RetentionChoices> = LazyLock::new(|| {
    serde_json::from_str(include_str!("../../../../../shared/config/retention.json"))
        .expect("shared/config/retention.json is valid; a test reads it")
});

/// R43: a value the file holds, when it is one of `choices`; anything else is none.
fn offered(value: Option<serde_json::Value>, choices: &[u32]) -> Option<u32> {
    value
        .and_then(|v| v.as_u64())
        .and_then(|n| u32::try_from(n).ok())
        .filter(|n| choices.contains(n))
}

/// Fields this version does not know, as `meetingLanguage` of an earlier one, are ignored: the rest of the file is read.
#[derive(Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
struct File {
    version: i64,
    /// Missing in a file written before the field: not registered yet.
    #[serde(default)]
    launch_at_login_registered: bool,
    /// Missing in a file written before the field, or one this version cannot read: the default combination
    /// (shortcuts R2). Any JSON value is read, so a value of another shape leaves the rest of the file valid.
    #[serde(default)]
    record_shortcut: Option<serde_json::Value>,
    /// Missing in a file written before the field: shown.
    #[serde(default = "shown")]
    show_pill: bool,
    /// Missing in a file written before the field: on.
    #[serde(default = "shown")]
    detect_meetings: bool,
    /// Missing in a file written before the field: off.
    #[serde(default)]
    record_meetings: bool,
    /// Missing in a file written before the field: no engine chosen.
    #[serde(default)]
    summary_engine: Option<String>,
    /// Missing in a file written before the field: no engine changed.
    #[serde(default)]
    summary_engines: BTreeMap<String, EngineChoice>,
    /// Missing in a file written before the field: no default chosen. Any JSON value is read, so a value of another
    /// shape leaves the rest of the file valid and means none.
    #[serde(default)]
    summary_template: Option<serde_json::Value>,
    /// Missing in a file written before the field: off.
    #[serde(default)]
    mcp_server: bool,
    /// Missing in a file written before the field, or not text: JSON.
    #[serde(default)]
    webhook_format: Option<serde_json::Value>,
    /// Missing in a file written before the field: on.
    #[serde(default = "shown")]
    hide_fillers: bool,
    /// Missing in a file written before the field, or not a whole number this version reads: the default budget.
    #[serde(default)]
    audio_budget_gb: Option<serde_json::Value>,
    /// Missing in a file written before the field, or not a whole number this version reads: no limit.
    #[serde(default)]
    keep_audio_days: Option<serde_json::Value>,
}

fn shown() -> bool {
    true
}

/// The settings of `dir`. A missing file gives the defaults; a bad one is moved aside to `settings.json.bad` first;
/// one another program holds gives the defaults marked `unreadable`, which `save_settings` refuses (R28).
pub fn load_settings(dir: &DataDir) -> Settings {
    read_or_set_aside(&dir.root().join(FILE), |bytes| {
        let file = serde_json::from_slice::<File>(bytes)
            .ok()
            .filter(|file| file.version == 1)?;
        // Shortcuts R2: a combination this version cannot read, as a newer one may write, is the default, and the file
        // stays, so its other settings, launch at login's record among them (setup R18), are kept.
        let record_shortcut = match file.record_shortcut {
            None => default_record_shortcut(),
            Some(value) => value.as_str().and_then(Shortcut::parse).unwrap_or_else(|| {
                delia_core::log::log(
                    "settings.json: a recordShortcut this version cannot read; the default applies",
                    &[],
                );
                default_record_shortcut()
            }),
        };
        Some(Settings {
            launch_at_login_registered: file.launch_at_login_registered,
            record_shortcut,
            show_pill: file.show_pill,
            detect_meetings: file.detect_meetings,
            record_meetings: file.record_meetings,
            summary_engine: file.summary_engine,
            summary_engines: file.summary_engines,
            summary_template: file
                .summary_template
                .and_then(|v| v.as_str().map(str::to_string)),
            mcp_server: file.mcp_server,
            webhook_format: file
                .webhook_format
                .and_then(|v| v.as_str().map(str::to_string)),
            hide_fillers: file.hide_fillers,
            audio_budget_gb: offered(file.audio_budget_gb, &RETENTION.budget_choices_gb),
            keep_audio_days: offered(file.keep_audio_days, &RETENTION.keep_days_choices),
            unreadable: false,
        })
    })
    .unwrap_or_else(|e| {
        delia_core::log::log(
            "could not read the settings, so this launch does not save them",
            &[("error", &e)],
        );
        Some(Settings {
            unreadable: true,
            ..Settings::default()
        })
    })
    .unwrap_or_default()
}

/// Writes the settings atomically; settings read from a file another program held are refused (R28).
pub fn save_settings(dir: &DataDir, settings: &Settings) -> std::io::Result<()> {
    if settings.unreadable {
        return Err(std::io::Error::other(
            "settings.json could not be read at launch",
        ));
    }
    let file = File {
        version: 1,
        launch_at_login_registered: settings.launch_at_login_registered,
        record_shortcut: Some(settings.record_shortcut.text().into()),
        show_pill: settings.show_pill,
        detect_meetings: settings.detect_meetings,
        record_meetings: settings.record_meetings,
        summary_engine: settings.summary_engine.clone(),
        summary_engines: settings.summary_engines.clone(),
        summary_template: settings.summary_template.clone().map(Into::into),
        mcp_server: settings.mcp_server,
        webhook_format: settings.webhook_format.clone().map(Into::into),
        hide_fillers: settings.hide_fillers,
        audio_budget_gb: settings.audio_budget_gb.map(Into::into),
        keep_audio_days: settings.keep_audio_days.map(Into::into),
    };
    write_json(&dir.root().join(FILE), &file)
}

/// Mcp R2: whether the local MCP server is on, read as `load_settings` reads the file but without changing anything or
/// logging: a file that is not there, cannot be read, is not version 1 or lacks `mcpServer` is off.
pub fn mcp_server_on(data_root: &std::path::Path) -> bool {
    std::fs::read(data_root.join(FILE))
        .ok()
        .and_then(|bytes| serde_json::from_slice::<File>(&bytes).ok())
        .is_some_and(|file| file.version == 1 && file.mcp_server)
}

#[cfg(test)]
mod tests {
    use super::{Settings, default_record_shortcut, load_settings, mcp_server_on, save_settings};
    use crate::DataDir;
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
        assert_eq!(load_settings(&dir), Settings::default());
        let chosen = Settings {
            launch_at_login_registered: true,
            ..Settings::default()
        };
        save_settings(&dir, &chosen).unwrap();
        assert_eq!(load_settings(&dir), chosen);
        let text = std::fs::read_to_string(dir.root().join("settings.json")).unwrap();
        assert_eq!(
            text,
            "{\n  \"version\": 1,\n  \"launchAtLoginRegistered\": true,\n  \"recordShortcut\": \"Ctrl+Alt+Shift+R\",\n  \"showPill\": true,\n  \"detectMeetings\": true,\n  \"recordMeetings\": false,\n  \"summaryEngine\": null,\n  \"summaryEngines\": {},\n  \"summaryTemplate\": null,\n  \"mcpServer\": false,\n  \"webhookFormat\": null,\n  \"hideFillers\": true,\n  \"audioBudgetGb\": null,\n  \"keepAudioDays\": null\n}\n"
        );
        std::fs::write(dir.root().join("settings.json"), "not json").unwrap();
        assert_eq!(load_settings(&dir), Settings::default());
        assert!(dir.root().join("settings.json.bad").is_file());
        assert!(!dir.root().join("settings.json").exists());
        let _ = std::fs::remove_dir_all(PathBuf::from(dir.root()));
    }

    // spec: mcp R2
    #[test]
    fn the_mcp_switch_is_read_without_changing_anything_and_is_off_unless_on() {
        let dir = dir("mcp-switch");
        let file = dir.root().join("settings.json");
        assert!(!mcp_server_on(dir.root()), "no file");
        save_settings(&dir, &Settings::default()).unwrap();
        assert!(!mcp_server_on(dir.root()), "off by default");
        let on = Settings {
            mcp_server: true,
            ..Settings::default()
        };
        save_settings(&dir, &on).unwrap();
        assert!(mcp_server_on(dir.root()));
        assert!(load_settings(&dir).mcp_server);
        for bad in [
            "not json",
            "{\"version\": 2, \"mcpServer\": true}",
            "{\"version\": 1}",
        ] {
            std::fs::write(&file, bad).unwrap();
            assert!(!mcp_server_on(dir.root()), "{bad}");
            assert_eq!(
                std::fs::read_to_string(&file).unwrap(),
                bad,
                "left as it is"
            );
        }
        assert!(!dir.root().join("settings.json.bad").exists());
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
        assert_eq!(older, Settings::default());
        save_settings(
            &dir,
            &Settings {
                launch_at_login_registered: true,
                ..older
            },
        )
        .unwrap();
        assert!(load_settings(&dir).launch_at_login_registered);
        let _ = std::fs::remove_dir_all(PathBuf::from(dir.root()));
    }

    // spec: recording R28
    #[test]
    fn a_file_with_the_meeting_language_of_an_earlier_version_keeps_every_other_setting() {
        let dir = dir("meeting-language");
        let path = dir.root().join("settings.json");
        // The file an earlier version wrote, with the language Settings no longer offers.
        std::fs::write(
            &path,
            "{\"version\": 1, \"meetingLanguage\": \"ru\", \"launchAtLoginRegistered\": true, \"recordShortcut\": \"Ctrl+Shift+F5\", \"showPill\": false, \"detectMeetings\": false, \"recordMeetings\": true}",
        )
        .unwrap();
        let older = load_settings(&dir);
        assert_eq!(
            older,
            Settings {
                launch_at_login_registered: true,
                record_shortcut: Shortcut::parse("Ctrl+Shift+F5").unwrap(),
                show_pill: false,
                detect_meetings: false,
                record_meetings: true,
                summary_engine: None,
                summary_engines: Default::default(),
                summary_template: None,
                mcp_server: false,
                webhook_format: None,
                hide_fillers: true,
                audio_budget_gb: None,
                keep_audio_days: None,
                unreadable: false,
            }
        );
        assert!(!dir.root().join("settings.json.bad").exists());
        // The next save drops the language and keeps the rest.
        save_settings(&dir, &older).unwrap();
        let text = std::fs::read_to_string(&path).unwrap();
        assert!(!text.contains("meetingLanguage"), "{text}");
        assert_eq!(load_settings(&dir), older);
        // Any language an earlier version could write, or none at all, reads the same.
        for language in ["\"auto\"", "\"ru\"", "\"xx\""] {
            std::fs::write(
                &path,
                format!("{{\"version\": 1, \"meetingLanguage\": {language}, \"launchAtLoginRegistered\": true}}"),
            )
            .unwrap();
            assert!(load_settings(&dir).launch_at_login_registered, "{language}");
        }
        std::fs::write(&path, "{\"version\": 1}").unwrap();
        assert_eq!(load_settings(&dir), Settings::default());
        // A version this one does not know is still a bad file.
        std::fs::write(&path, "{\"version\": 2, \"launchAtLoginRegistered\": true}").unwrap();
        assert_eq!(load_settings(&dir), Settings::default());
        assert!(dir.root().join("settings.json.bad").is_file());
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
    // spec: setup R18
    #[test]
    fn a_combination_this_version_cannot_read_is_the_default_and_the_file_is_kept() {
        // "Win+R" as a newer Delia might write it, and values no version writes.
        for value in ["\"Win+R\"", "\"Ctrl+R\"", "\"\"", "7", "null"] {
            let dir = dir("unread-shortcut");
            let path = dir.root().join("settings.json");
            let file = format!(
                "{{\"version\": 1, \"meetingLanguage\": \"ru\", \"launchAtLoginRegistered\": true, \"recordShortcut\": {value}}}"
            );
            std::fs::write(&path, &file).unwrap();
            let settings = load_settings(&dir);
            assert_eq!(
                settings,
                Settings {
                    launch_at_login_registered: true,
                    record_shortcut: default_record_shortcut(),
                    show_pill: true,
                    detect_meetings: true,
                    record_meetings: false,
                    summary_engine: None,
                    summary_engines: Default::default(),
                    summary_template: None,
                    mcp_server: false,
                    webhook_format: None,
                    hide_fillers: true,
                    audio_budget_gb: None,
                    keep_audio_days: None,
                    unreadable: false,
                },
                "{value}"
            );
            assert_eq!(
                std::fs::read_to_string(&path).unwrap(),
                file,
                "{value}: kept"
            );
            assert!(!dir.root().join("settings.json.bad").exists(), "{value}");
            // The next save writes the default.
            save_settings(&dir, &settings).unwrap();
            let saved: serde_json::Value =
                serde_json::from_str(&std::fs::read_to_string(&path).unwrap()).unwrap();
            assert_eq!(saved["recordShortcut"], default_record_shortcut().text());
            assert_eq!(saved["launchAtLoginRegistered"], true);
            let _ = std::fs::remove_dir_all(PathBuf::from(dir.root()));
        }
    }

    // spec: recording R40
    #[test]
    fn the_pill_switch_is_saved_and_a_file_without_it_shows_the_pill() {
        let dir = dir("pill");
        // The file of every launch before the switch, as the run checks write it.
        std::fs::write(
            dir.root().join("settings.json"),
            "{\"version\": 1, \"meetingLanguage\": \"ru\", \"launchAtLoginRegistered\": true}",
        )
        .unwrap();
        let older = load_settings(&dir);
        assert!(older.show_pill);
        assert!(older.launch_at_login_registered);
        save_settings(
            &dir,
            &Settings {
                show_pill: false,
                ..older.clone()
            },
        )
        .unwrap();
        let text = std::fs::read_to_string(dir.root().join("settings.json")).unwrap();
        assert!(text.contains("\"showPill\": false"), "{text}");
        assert_eq!(
            load_settings(&dir),
            Settings {
                show_pill: false,
                ..older
            }
        );
        let _ = std::fs::remove_dir_all(PathBuf::from(dir.root()));
    }

    // spec: detection R6
    #[test]
    fn the_detection_switches_are_saved_and_a_file_without_them_detects_but_never_records_alone() {
        let dir = dir("detection");
        // The file of every launch before the switches.
        std::fs::write(
            dir.root().join("settings.json"),
            "{\"version\": 1, \"meetingLanguage\": \"ru\", \"launchAtLoginRegistered\": true, \"showPill\": false}",
        )
        .unwrap();
        let older = load_settings(&dir);
        assert!(older.detect_meetings);
        assert!(!older.record_meetings);
        assert!(!older.show_pill);
        save_settings(
            &dir,
            &Settings {
                detect_meetings: false,
                record_meetings: true,
                ..older.clone()
            },
        )
        .unwrap();
        let text = std::fs::read_to_string(dir.root().join("settings.json")).unwrap();
        assert!(text.contains("\"detectMeetings\": false"), "{text}");
        assert!(text.contains("\"recordMeetings\": true"), "{text}");
        assert_eq!(
            load_settings(&dir),
            Settings {
                detect_meetings: false,
                record_meetings: true,
                ..older
            }
        );
        let _ = std::fs::remove_dir_all(PathBuf::from(dir.root()));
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
                show_pill: false,
                ..Settings::default()
            },
        )
        .unwrap();
        let path = dir.root().join("settings.json");
        let saved = std::fs::read(&path).unwrap();
        let other = std::fs::File::open(&path).unwrap();
        other.lock().unwrap();
        let held = load_settings(&dir);
        assert_eq!(
            held,
            Settings {
                unreadable: true,
                ..Settings::default()
            },
            "the defaults for now"
        );
        other.unlock().unwrap();
        // The defaults never replace what the file holds: this launch saves nothing.
        let changed = Settings {
            launch_at_login_registered: true,
            ..held
        };
        assert!(save_settings(&dir, &changed).is_err());
        assert_eq!(std::fs::read(&path).unwrap(), saved);
        drop(other);
        assert!(!dir.root().join("settings.json.bad").exists());
        assert!(!load_settings(&dir).show_pill, "the file is still there");
        let _ = std::fs::remove_dir_all(PathBuf::from(dir.root()));
    }

    // spec: recording R43
    #[test]
    fn a_retention_choice_the_config_does_not_offer_is_read_as_none() {
        let dir = dir("retention-choices");
        let file = dir.root().join("settings.json");
        let read = |budget: &str, days: &str| {
            std::fs::write(
                &file,
                format!(
                    "{{\"version\": 1, \"audioBudgetGb\": {budget}, \"keepAudioDays\": {days}}}"
                ),
            )
            .unwrap();
            let settings = load_settings(&dir);
            (settings.audio_budget_gb, settings.keep_audio_days)
        };
        assert_eq!(read("5", "30"), (Some(5), Some(30)));
        // A budget of nothing would sweep every ready note's audio at launch.
        assert_eq!(read("0", "0"), (None, None));
        assert_eq!(read("3", "31"), (None, None));
        assert_eq!(read("\"5\"", "-7"), (None, None));
        let _ = std::fs::remove_dir_all(PathBuf::from(dir.root()));
    }

    // spec: summary R12
    #[test]
    fn the_engine_choice_is_saved_and_a_file_without_it_has_none() {
        let dir = dir("summary-engine");
        std::fs::write(
            dir.root().join("settings.json"),
            "{\"version\": 1, \"launchAtLoginRegistered\": true}",
        )
        .unwrap();
        let older = load_settings(&dir);
        assert_eq!(older.summary_engine, None);
        assert!(older.summary_engines.is_empty());
        let mut chosen = older.clone();
        chosen.summary_engine = Some("ollama".into());
        chosen.summary_engines.insert(
            "ollama".into(),
            super::EngineChoice {
                base_url: "http://localhost:11434/v1".into(),
                model: "llama3".into(),
            },
        );
        save_settings(&dir, &chosen).unwrap();
        let text = std::fs::read_to_string(dir.root().join("settings.json")).unwrap();
        assert!(text.contains("\"summaryEngine\": \"ollama\""), "{text}");
        assert!(
            text.contains("\"baseUrl\": \"http://localhost:11434/v1\""),
            "{text}"
        );
        assert!(
            !text.to_lowercase().contains("key"),
            "no key in the settings: {text}"
        );
        assert_eq!(load_settings(&dir), chosen);
        let _ = std::fs::remove_dir_all(PathBuf::from(dir.root()));
    }
}
