// Spec: docs/specs/recording.md
// Spec: docs/specs/shortcuts.md
// Spec: docs/specs/detection.md
// Spec: docs/specs/setup.md
//! The user's settings in `settings.json` (R28): whether launch at login was registered once (setup R18), the global Record/Stop combination (shortcuts R2), whether the floating pill shows (R40), whether
//! meetings are detected and recorded by themselves (detection R6), whether a notification says a note is ready
//! (R44), the microphone chosen and whether the call's sound is recorded (R41), and the theme and the language (setup R24). A bad
//! file is moved aside and the defaults apply; while another program holds the file at launch, the defaults apply and
//! this launch saves nothing.

use crate::DataDir;
use crate::atomic::write_atomic;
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
    /// Recording R40: on Windows, show temporary call offers when the usual pill is hidden.
    pub show_pill_for_calls: bool,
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
    /// Summary R25: whether each engine writes a ready note's summary by itself, as the user chose it, by the engine's
    /// id, with the host it was chosen for; none until the user chooses.
    pub summary_auto: BTreeMap<String, AutoChoice>,
    /// Mcp R1: the local MCP server may answer AI apps only while the saved switch is on.
    pub mcp_server: bool,
    /// Webhook R1: what the webhook gets, `json` or `slack`; none for JSON.
    pub webhook_format: Option<String>,
    /// Fillers R2: transcripts are shown and exported without filler words; on until the user turns it off.
    pub hide_fillers: bool,
    /// Updates R5: Delia looks for its updates and downloads them by itself; on until the user turns it off.
    pub auto_update: bool,
    /// R43: the audio budget in gigabytes the user chose; none for `audioRetentionBytes`.
    pub audio_budget_gb: Option<u32>,
    /// R43: the days a ready note's audio is kept; none for no limit.
    pub keep_audio_days: Option<u32>,
    /// R43: Keep up to's No limit, by which the budget sweeps nothing; `audio_budget_gb` is none beside it.
    pub audio_budget_unlimited: bool,
    /// R47: the folder each recorded call's audio is also saved to; none until the user chooses one.
    pub audio_copy_folder: Option<String>,
    /// R47: the notes whose copy is owed, in the order asked for, until each is in the folder; an entry that is not
    /// text is dropped.
    pub audio_copies_owed: Vec<String>,
    /// R47: this install's mark in its unfinished copies' names, saved with the first folder.
    pub audio_copy_writer: Option<String>,
    /// R44: a Windows notification says when a note is ready; on until the user turns it off.
    pub ready_notification: bool,
    /// R41: the microphone the user chose; none is Automatic.
    pub microphone: Option<ChosenMicrophone>,
    /// R41: "Also record the call's sound"; on until the user turns it off.
    pub record_call_sound: bool,
    /// R41: the headphones tip was closed, so it never shows again.
    pub tip_headphones_dismissed: bool,
    /// Setup R24: the theme the user chose, `light` or `dark`; none until they do, which follows Windows. Any other
    /// text, as a newer version may write, is kept as it is, and the shell follows Windows for it.
    pub theme: Option<String>,
    /// Setup R24: the language the user chose, one of the catalog's; none until they do, which follows Windows. Any
    /// other text is kept as the theme's is.
    pub language: Option<String>,
    /// Summary R30: Delia may make the engine on this PC the engine once its file is in place, only when no engine is
    /// chosen then; true only at a genuine first launch, with neither the file nor one set aside, false in the
    /// defaults after a rejected file and in a file from before it, and saved false once used or once the user
    /// chooses an engine, so it never replaces a choice.
    pub summary_default_pending: bool,
    /// Summary R30: a Download and use waits for the file of the engine on this PC, which then becomes the engine: saved
    /// true by it, and false in the same save as any choice of an engine and by Remove, so a later choice always wins
    /// and a save that fails leaves both as they were; false in a file without it.
    pub summary_use_pending: bool,
    /// Summary R24, R30: the ready notes the engine on this PC is to summarize by itself and has not yet, in their
    /// order, so a quit before their runs leaves them for the next launch; empty in a file without it, and an entry
    /// that is not text is dropped.
    pub summary_auto_waiting: Vec<String>,
    /// R28: `settings.json` was there but still held by another program at launch, so these are the defaults, and
    /// this launch saves nothing that would replace what the file holds.
    pub unreadable: bool,
}

/// The Windows pill's presentation choice. It never controls detection or recording.
#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum PillMode {
    Always,
    Calls,
    Hidden,
}

impl Settings {
    pub fn pill_mode(&self) -> PillMode {
        if self.show_pill {
            PillMode::Always
        } else if self.show_pill_for_calls {
            PillMode::Calls
        } else {
            PillMode::Hidden
        }
    }

    pub fn set_pill_mode(&mut self, mode: PillMode) {
        self.show_pill = mode == PillMode::Always;
        self.show_pill_for_calls = mode == PillMode::Calls;
    }
}

impl Default for Settings {
    fn default() -> Settings {
        Settings {
            launch_at_login_registered: false,
            record_shortcut: default_record_shortcut(),
            show_pill: true,
            show_pill_for_calls: false,
            detect_meetings: true,
            record_meetings: false,
            summary_engine: None,
            summary_engines: BTreeMap::new(),
            summary_template: None,
            summary_auto: BTreeMap::new(),
            mcp_server: false,
            webhook_format: None,
            hide_fillers: true,
            auto_update: true,
            audio_budget_gb: None,
            keep_audio_days: None,
            audio_budget_unlimited: false,
            audio_copy_folder: None,
            audio_copies_owed: Vec::new(),
            audio_copy_writer: None,
            ready_notification: true,
            microphone: None,
            record_call_sound: true,
            tip_headphones_dismissed: false,
            theme: None,
            language: None,
            summary_default_pending: false,
            summary_use_pending: false,
            summary_auto_waiting: Vec::new(),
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

/// Recording R41: a microphone the user chose, by its endpoint id and the name Windows gave it then, which names it
/// while it is not connected.
#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
pub struct ChosenMicrophone {
    pub uid: String,
    pub name: String,
}

/// Summary R25: the user's choice of automatic summaries for an engine, made for the host of its address then.
#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct AutoChoice {
    pub host: String,
    pub on: bool,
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
    /// Missing (including an explicitly hidden legacy pill) or malformed: no transient offers.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    show_pill_for_calls: Option<serde_json::Value>,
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
    /// Missing in a file written before the field: no choice. Any JSON value is read, so a value of another shape
    /// leaves the rest of the file valid and means none.
    #[serde(default)]
    summary_auto: Option<serde_json::Value>,
    /// Missing in a file written before the field: none, which `load_settings` saves as off (mcp R1). `null` or
    /// another shape makes the file not valid.
    #[serde(default, deserialize_with = "present")]
    mcp_server: Option<bool>,
    /// Missing in a file written before the field, or not text: JSON.
    #[serde(default)]
    webhook_format: Option<serde_json::Value>,
    /// Missing in a file written before the field: on.
    #[serde(default = "shown")]
    hide_fillers: bool,
    /// Missing in a file written before the field: on.
    #[serde(default = "shown")]
    auto_update: bool,
    /// Missing in a file written before the field, or not a whole number this version reads: the default budget.
    #[serde(default)]
    audio_budget_gb: Option<serde_json::Value>,
    /// Missing in a file written before the field, or not a whole number this version reads: no limit.
    #[serde(default)]
    keep_audio_days: Option<serde_json::Value>,
    /// Written only while No limit is chosen; missing, or not `true`, is the budget as before.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    audio_budget_unlimited: Option<serde_json::Value>,
    /// Written only while a folder is chosen; missing, or not text, is none.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    audio_copy_folder: Option<serde_json::Value>,
    /// Written only while a copy is owed; missing, or not a list, is none owed.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    audio_copies_owed: Option<serde_json::Value>,
    /// Written once a folder was chosen; missing, or not text, is none yet.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    audio_copy_writer: Option<serde_json::Value>,
    /// Missing in a file written before the field: on.
    #[serde(default = "shown")]
    ready_notification: bool,
    /// Missing in a file written before the field, null, or of another shape: Automatic (R41).
    #[serde(default)]
    microphone: Option<serde_json::Value>,
    /// Missing in a file written before the field: on (R41).
    #[serde(default = "shown")]
    record_call_sound: bool,
    /// Missing in a file written before the field: not closed (R41).
    #[serde(default)]
    tip_headphones_dismissed: bool,
    /// Missing in a file written before the field, or not text: Windows' own (setup R24).
    #[serde(default)]
    theme: Option<serde_json::Value>,
    /// Missing in a file written before the field, or not text: Windows' own (setup R24).
    #[serde(default)]
    language: Option<serde_json::Value>,
    /// Missing in a file written before the field: false, as that file may hold a choice of no engine.
    #[serde(default)]
    summary_default_pending: bool,
    /// Missing in a file written before the field: no Download and use waits.
    #[serde(default)]
    summary_use_pending: bool,
    /// Missing in a file written before the field, or not a list: no note waits.
    #[serde(default)]
    summary_auto_waiting: Option<serde_json::Value>,
}

fn shown() -> bool {
    true
}

/// A value that is text; anything else is none.
fn text(value: Option<serde_json::Value>) -> Option<String> {
    value.and_then(|v| v.as_str().map(str::to_string))
}

/// The text entries of a list, in its order; anything that is not a list is none.
fn texts(value: Option<serde_json::Value>) -> Vec<String> {
    value
        .and_then(|v| v.as_array().cloned())
        .map(|items| {
            items
                .into_iter()
                .filter_map(|i| i.as_str().map(str::to_string))
                .collect()
        })
        .unwrap_or_default()
}

/// Mcp R1: a switch that is there is `true` or `false`; only a missing one is none, and `null` is not valid.
fn present<'de, D: serde::Deserializer<'de>>(value: D) -> Result<Option<bool>, D::Error> {
    bool::deserialize(value).map(Some)
}

/// Mcp R1: a file from before the switch, `bytes`, with `"mcpServer": false` added at the start of its object and every
/// other byte kept, so no value is rewritten; none when it is not an object, as a list, or the server would not read the
/// switch off.
fn with_switch(bytes: &[u8]) -> Option<Vec<u8>> {
    let start = bytes.iter().position(|b| !b.is_ascii_whitespace())?;
    if bytes[start] != b'{' {
        return None;
    }
    let mut text = bytes[..=start].to_vec();
    text.extend_from_slice(b"\n  \"mcpServer\": false,");
    text.extend_from_slice(&bytes[start + 1..]);
    serde_json::from_slice::<File>(&text)
        .is_ok_and(|file| file.version == 1 && file.mcp_server == Some(false))
        .then_some(text)
}

/// Mcp R1: nothing at `path`, not even a link; any other answer counts as something there.
fn absent(path: &std::path::Path) -> bool {
    matches!(std::fs::symlink_metadata(path), Err(e) if e.kind() == std::io::ErrorKind::NotFound)
}

/// The settings of `dir`. A missing file gives the defaults; a bad one is moved aside to `settings.json.bad` first;
/// one another program holds gives the defaults marked `unreadable`, which `save_settings` refuses (R28). At a first
/// launch, with neither file there, or with a file from before the AI apps switch, the switch is off and saved at once,
/// into that file with each other value kept, so `delia-mcp.exe`, which takes only a saved `true`, reads it off too.
/// When that save fails, the switch remains off and the next launch tries the save again. A file the switch cannot
/// be added to that way stays as it is, with the switch off (mcp R1).
pub fn load_settings(dir: &DataDir) -> Settings {
    let path = dir.root().join(FILE);
    let mut read = false;
    let loaded = read_or_set_aside(&path, |bytes| {
        read = true;
        let file = serde_json::from_slice::<File>(bytes)
            .ok()
            .filter(|file| file.version == 1)?;
        // Mcp R1: a file from before the switch, with the switch added, or none when it cannot be.
        let before_switch = match file.mcp_server {
            Some(_) => None,
            None => Some(with_switch(bytes)),
        };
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
        let settings = Settings {
            launch_at_login_registered: file.launch_at_login_registered,
            record_shortcut,
            show_pill: file.show_pill,
            show_pill_for_calls: file
                .show_pill_for_calls
                .and_then(|v| v.as_bool())
                .unwrap_or(false),
            detect_meetings: file.detect_meetings,
            record_meetings: file.record_meetings,
            summary_engine: file.summary_engine,
            summary_engines: file.summary_engines,
            summary_template: file
                .summary_template
                .and_then(|v| v.as_str().map(str::to_string)),
            summary_auto: file
                .summary_auto
                .and_then(|v| serde_json::from_value(v).ok())
                .unwrap_or_default(),
            mcp_server: file.mcp_server == Some(true),
            webhook_format: file
                .webhook_format
                .and_then(|v| v.as_str().map(str::to_string)),
            hide_fillers: file.hide_fillers,
            auto_update: file.auto_update,
            audio_budget_gb: offered(file.audio_budget_gb, &RETENTION.budget_choices_gb),
            keep_audio_days: offered(file.keep_audio_days, &RETENTION.keep_days_choices),
            audio_budget_unlimited: file
                .audio_budget_unlimited
                .is_some_and(|v| v.as_bool() == Some(true)),
            audio_copy_folder: text(file.audio_copy_folder),
            audio_copies_owed: texts(file.audio_copies_owed),
            audio_copy_writer: text(file.audio_copy_writer),
            ready_notification: file.ready_notification,
            microphone: file.microphone.and_then(|v| serde_json::from_value(v).ok()),
            record_call_sound: file.record_call_sound,
            tip_headphones_dismissed: file.tip_headphones_dismissed,
            theme: file.theme.and_then(|v| v.as_str().map(str::to_string)),
            language: file.language.and_then(|v| v.as_str().map(str::to_string)),
            summary_default_pending: file.summary_default_pending,
            summary_use_pending: file.summary_use_pending,
            summary_auto_waiting: texts(file.summary_auto_waiting),
            unreadable: false,
        };
        Some((settings, before_switch))
    });
    let (settings, before_switch) = match loaded {
        Ok(Some((settings, None))) => return settings,
        Ok(Some((settings, Some(None)))) => {
            delia_core::log::log(
                "settings.json: the AI apps switch cannot be added to this file, so it is off",
                &[],
            );
            return settings;
        }
        Ok(Some((settings, Some(Some(text))))) => (settings, Some(text)),
        // Mcp R1: a first launch finds neither the file nor one an earlier launch moved aside.
        Ok(None) if !read && absent(&path) && absent(&dir.root().join(format!("{FILE}.bad"))) => (
            Settings {
                summary_default_pending: true,
                ..Settings::default()
            },
            None,
        ),
        Ok(None) => return Settings::default(),
        Err(e) => {
            delia_core::log::log(
                "could not read the settings, so this launch does not save them",
                &[("error", &e)],
            );
            return Settings {
                unreadable: true,
                ..Settings::default()
            };
        }
    };
    let saved = match before_switch {
        Some(text) => write_atomic(&path, &text),
        None => save_settings(dir, &settings),
    };
    if let Err(e) = saved {
        delia_core::log::log(
            "could not save the AI apps switch at launch, so it is off for this launch",
            &[("error", &e)],
        );
    }
    settings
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
        show_pill_for_calls: settings.show_pill_for_calls.then(|| true.into()),
        detect_meetings: settings.detect_meetings,
        record_meetings: settings.record_meetings,
        summary_engine: settings.summary_engine.clone(),
        summary_engines: settings.summary_engines.clone(),
        summary_template: settings.summary_template.clone().map(Into::into),
        summary_auto: serde_json::to_value(&settings.summary_auto).ok(),
        mcp_server: Some(settings.mcp_server),
        webhook_format: settings.webhook_format.clone().map(Into::into),
        hide_fillers: settings.hide_fillers,
        auto_update: settings.auto_update,
        audio_budget_gb: settings.audio_budget_gb.map(Into::into),
        keep_audio_days: settings.keep_audio_days.map(Into::into),
        audio_budget_unlimited: settings.audio_budget_unlimited.then_some(true.into()),
        audio_copy_folder: settings.audio_copy_folder.clone().map(Into::into),
        audio_copies_owed: (!settings.audio_copies_owed.is_empty())
            .then(|| settings.audio_copies_owed.clone().into()),
        audio_copy_writer: settings.audio_copy_writer.clone().map(Into::into),
        ready_notification: settings.ready_notification,
        // Automatic is written as `"microphone": null`, as the Mac writes it.
        microphone: serde_json::to_value(&settings.microphone).ok(),
        record_call_sound: settings.record_call_sound,
        tip_headphones_dismissed: settings.tip_headphones_dismissed,
        theme: settings.theme.clone().map(Into::into),
        language: settings.language.clone().map(Into::into),
        summary_default_pending: settings.summary_default_pending,
        summary_use_pending: settings.summary_use_pending,
        summary_auto_waiting: Some(settings.summary_auto_waiting.clone().into()),
    };
    write_json(&dir.root().join(FILE), &file)
}

/// Setup R24: the language saved in the settings of `data_root`, read as the local MCP server reads its switch, without
/// changing anything or logging (mcp R2); none when the file is not there, cannot be read, is not version 1 or names no
/// language as text.
pub fn saved_language(data_root: &std::path::Path) -> Option<String> {
    let bytes = std::fs::read(data_root.join(FILE)).ok()?;
    let file: serde_json::Value = serde_json::from_slice(&bytes).ok()?;
    if file.get("version")? != 1 {
        return None;
    }
    file.get("language")?.as_str().map(str::to_string)
}

/// Mcp R2: whether the local MCP server is on, read as `load_settings` reads the file but without changing anything or
/// logging: a file that is not there, cannot be read, is not version 1 or lacks `mcpServer` is off, so only a `true`
/// Delia saved turns it on (R1).
pub fn mcp_server_on(data_root: &std::path::Path) -> bool {
    saved_mcp_access(data_root) == Some(true)
}

/// Mcp R1, R2: a missing file or a version 1 file without the switch means Off. A read
/// failure is different for the setup page: it cannot confirm that access was revoked.
pub fn saved_mcp_access(data_root: &std::path::Path) -> Option<bool> {
    let path = data_root.join(FILE);
    let bytes = match std::fs::read(&path) {
        Ok(bytes) => bytes,
        Err(error) if error.kind() == std::io::ErrorKind::NotFound && absent(&path) => {
            return Some(false);
        }
        Err(_) => return None,
    };
    let file: File = serde_json::from_slice(&bytes).ok()?;
    (file.version == 1).then_some(file.mcp_server.unwrap_or(false))
}

/// Mcp R1: commit a change before reporting success, preserving the launch's other settings.
pub fn save_mcp_access(dir: &DataDir, settings: &mut Settings, on: bool) -> std::io::Result<()> {
    // A stale setup page must not turn access on over an unreadable file.
    // Off must try the save even if a fresh read fails.
    if on {
        let saved = saved_mcp_access(dir.root()).ok_or(std::io::ErrorKind::InvalidData)?;
        if saved && settings.mcp_server && !settings.unreadable {
            return Ok(());
        }
    }
    let mut changed = settings.clone();
    changed.mcp_server = on;
    save_settings(dir, &changed)?;
    *settings = changed;
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::{
        AutoChoice, ChosenMicrophone, PillMode, Settings, default_record_shortcut, load_settings,
        mcp_server_on, save_mcp_access, save_settings, saved_language, saved_mcp_access,
    };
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

    // spec: recording R40
    #[test]
    fn pill_modes_preserve_legacy_off_and_round_trip_without_recording_changes() {
        let dir = dir("pill-modes");
        let path = dir.root().join("settings.json");
        std::fs::write(&path, r#"{"version":1,"showPill":false,"mcpServer":false,"detectMeetings":false,"recordMeetings":true}"#).unwrap();
        let mut saved = load_settings(&dir);
        assert_eq!(saved.pill_mode(), PillMode::Hidden);
        for mode in [
            PillMode::Calls,
            PillMode::Always,
            PillMode::Hidden,
            PillMode::Calls,
        ] {
            saved.set_pill_mode(mode);
            save_settings(&dir, &saved).unwrap();
            let again = load_settings(&dir);
            assert_eq!(again.pill_mode(), mode);
            assert!(!again.detect_meetings);
            assert!(again.record_meetings);
        }
        let text = std::fs::read_to_string(&path).unwrap();
        assert!(text.contains("\"showPillForCalls\": true"));
        std::fs::write(
            &path,
            r#"{"version":1,"showPill":false,"showPillForCalls":"wrong","mcpServer":false}"#,
        )
        .unwrap();
        assert_eq!(load_settings(&dir).pill_mode(), PillMode::Hidden);
        let _ = std::fs::remove_dir_all(PathBuf::from(dir.root()));
    }

    // spec: recording R28
    #[test]
    fn settings_default_save_reload_and_bad_file_moved_aside() {
        let dir = dir("roundtrip");
        // A first launch has the AI apps switch off (mcp R1), and the one default engine still to come (summary R30).
        assert_eq!(
            load_settings(&dir),
            Settings {
                mcp_server: false,
                summary_default_pending: true,
                ..Settings::default()
            }
        );
        let chosen = Settings {
            launch_at_login_registered: true,
            ..Settings::default()
        };
        save_settings(&dir, &chosen).unwrap();
        assert_eq!(load_settings(&dir), chosen);
        let text = std::fs::read_to_string(dir.root().join("settings.json")).unwrap();
        assert_eq!(
            text,
            "{\n  \"version\": 1,\n  \"launchAtLoginRegistered\": true,\n  \"recordShortcut\": \"Ctrl+Alt+Shift+R\",\n  \"showPill\": true,\n  \"detectMeetings\": true,\n  \"recordMeetings\": false,\n  \"summaryEngine\": null,\n  \"summaryEngines\": {},\n  \"summaryTemplate\": null,\n  \"summaryAuto\": {},\n  \"mcpServer\": false,\n  \"webhookFormat\": null,\n  \"hideFillers\": true,\n  \"autoUpdate\": true,\n  \"audioBudgetGb\": null,\n  \"keepAudioDays\": null,\n  \"readyNotification\": true,\n  \"microphone\": null,\n  \"recordCallSound\": true,\n  \"tipHeadphonesDismissed\": false,\n  \"theme\": null,\n  \"language\": null,\n  \"summaryDefaultPending\": false,\n  \"summaryUsePending\": false,\n  \"summaryAutoWaiting\": []\n}\n"
        );
        std::fs::write(dir.root().join("settings.json"), "not json").unwrap();
        assert_eq!(load_settings(&dir), Settings::default());
        assert!(dir.root().join("settings.json.bad").is_file());
        assert!(!dir.root().join("settings.json").exists());
        let _ = std::fs::remove_dir_all(PathBuf::from(dir.root()));
    }

    // spec: mcp R1 R2. Setup distinguishes a confirmed Off from a read failure. The helper refuses both.
    #[test]
    fn setup_never_reports_off_for_an_unreadable_switch() {
        let dir = dir("mcp-read-status");
        let file = dir.root().join("settings.json");
        assert_eq!(saved_mcp_access(dir.root()), Some(false));
        std::fs::write(&file, r#"{"version":1}"#).unwrap();
        assert_eq!(saved_mcp_access(dir.root()), Some(false));
        for bad in [
            "{",
            r#"{"version":2,"mcpServer":true}"#,
            r#"{"version":1,"mcpServer":"true"}"#,
        ] {
            std::fs::write(&file, bad).unwrap();
            assert_eq!(saved_mcp_access(dir.root()), None);
            assert!(!mcp_server_on(dir.root()));
        }
        std::fs::remove_file(&file).unwrap();
        std::fs::create_dir(&file).unwrap();
        assert_eq!(saved_mcp_access(dir.root()), None);
        assert!(!mcp_server_on(dir.root()));
        std::fs::remove_dir(&file).unwrap();
        for on in [true, false] {
            save_settings(
                &dir,
                &Settings {
                    mcp_server: on,
                    ..Settings::default()
                },
            )
            .unwrap();
            assert_eq!(saved_mcp_access(dir.root()), Some(on));
            assert_eq!(mcp_server_on(dir.root()), on);
        }
        std::fs::remove_dir_all(dir.root()).unwrap();
    }

    // spec: mcp R1 R2. An explicit Off can replace a damaged settings file after a successful load.
    #[test]
    fn revocation_attempts_the_save_even_when_the_old_switch_cannot_be_read() {
        let dir = dir("mcp-revoke");
        let file = dir.root().join("settings.json");
        save_settings(
            &dir,
            &Settings {
                mcp_server: true,
                hide_fillers: false,
                ..Settings::default()
            },
        )
        .unwrap();
        let mut loaded = load_settings(&dir);
        assert!(loaded.mcp_server && !loaded.hide_fillers);
        std::fs::write(&file, "{").unwrap();
        assert_eq!(saved_mcp_access(dir.root()), None);
        // An old Connect or Copy button cannot replace unreadable settings with On.
        assert!(save_mcp_access(&dir, &mut loaded, true).is_err());
        assert_eq!(std::fs::read_to_string(&file).unwrap(), "{");
        save_mcp_access(&dir, &mut loaded, false).unwrap();
        assert!(!loaded.mcp_server);
        assert_eq!(saved_mcp_access(dir.root()), Some(false));
        assert!(!load_settings(&dir).hide_fillers);
        // A launch that could not read settings cannot replace a file it never loaded.
        loaded.unreadable = true;
        assert!(save_mcp_access(&dir, &mut loaded, true).is_err());
        assert_eq!(saved_mcp_access(dir.root()), Some(false));
        std::fs::remove_dir_all(dir.root()).unwrap();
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

    // spec: mcp R1
    #[test]
    fn the_mcp_switch_is_off_at_a_first_launch_and_in_a_file_from_before_it_and_saved_at_once() {
        let dir = dir("mcp-first");
        let file = dir.root().join("settings.json");
        // A first launch: off, persisted, so delia-mcp.exe also reads it off.
        assert!(!load_settings(&dir).mcp_server);
        assert!(!mcp_server_on(dir.root()));
        // A file from before the switch gets only the switch added: every other value stays, also one this version
        // does not read.
        let older = "{\"version\": 1, \"launchAtLoginRegistered\": true, \"recordShortcut\": \"Win+R\", \"meetingLanguage\": \"ru\"}";
        std::fs::write(&file, older).unwrap();
        let loaded = load_settings(&dir);
        assert!(!loaded.mcp_server);
        assert!(loaded.launch_at_login_registered);
        assert!(!mcp_server_on(dir.root()));
        let mut kept: serde_json::Value = serde_json::from_str(older).unwrap();
        kept["mcpServer"] = false.into();
        let saved: serde_json::Value =
            serde_json::from_str(&std::fs::read_to_string(&file).unwrap()).unwrap();
        assert_eq!(saved, kept);
        assert_eq!(
            std::fs::read_to_string(&file).unwrap(),
            format!("{{\n  \"mcpServer\": false,{}", &older[1..])
        );
        // Numbers this version would round, or cannot hold, stay as they are written.
        let numbers = "{\"version\": 1, \"future\": 18446744073709551617, \"far\": 1e400}";
        std::fs::write(&file, numbers).unwrap();
        assert!(!load_settings(&dir).mcp_server);
        assert!(!mcp_server_on(dir.root()));
        assert_eq!(
            std::fs::read_to_string(&file).unwrap(),
            format!("{{\n  \"mcpServer\": false,{}", &numbers[1..])
        );
        // A switch previously saved on stays on and is not rewritten.
        let on = "{\"version\": 1, \"mcpServer\": true}";
        std::fs::write(&file, on).unwrap();
        assert!(load_settings(&dir).mcp_server);
        assert!(mcp_server_on(dir.root()));
        assert_eq!(std::fs::read_to_string(&file).unwrap(), on);
        // A switch saved off stays off, and the launch writes nothing.
        let off = "{\"version\": 1, \"mcpServer\": false}";
        std::fs::write(&file, off).unwrap();
        assert!(!load_settings(&dir).mcp_server);
        assert_eq!(std::fs::read_to_string(&file).unwrap(), off);
        let _ = std::fs::remove_dir_all(PathBuf::from(dir.root()));
    }

    // spec: mcp R1
    // spec: recording R28
    #[test]
    fn a_file_from_before_the_mcp_switch_it_cannot_be_added_to_stays_and_the_switch_is_off() {
        // A list reads as settings too, but is not an object the switch can be added to.
        let older = "[1, true]";
        let dir = dir("mcp-cannot-add");
        let file = dir.root().join("settings.json");
        std::fs::write(&file, older).unwrap();
        let loaded = load_settings(&dir);
        assert!(!loaded.mcp_server);
        assert!(loaded.launch_at_login_registered);
        assert_eq!(std::fs::read_to_string(&file).unwrap(), older);
        assert!(!dir.root().join("settings.json.bad").exists());
        assert!(!mcp_server_on(dir.root()));
        let _ = std::fs::remove_dir_all(PathBuf::from(dir.root()));
    }

    // spec: mcp R1
    // spec: recording R28
    #[test]
    fn after_a_bad_settings_file_the_mcp_switch_is_off_also_at_the_next_launch() {
        for bad in [
            "not json",
            "{\"version\": 2, \"mcpServer\": true}",
            "{\"version\": 1, \"mcpServer\": null}",
            "{\"version\": 1, \"mcpServer\": \"on\"}",
        ] {
            let dir = dir("mcp-bad");
            std::fs::write(dir.root().join("settings.json"), bad).unwrap();
            assert!(!mcp_server_on(dir.root()), "{bad}");
            assert!(!load_settings(&dir).mcp_server, "{bad}");
            assert!(dir.root().join("settings.json.bad").is_file(), "{bad}");
            // The next launch finds only the file moved aside: no first launch, so still off, and nothing written.
            assert!(!load_settings(&dir).mcp_server, "{bad}");
            assert!(!dir.root().join("settings.json").exists(), "{bad}");
            assert!(!mcp_server_on(dir.root()), "{bad}");
            let _ = std::fs::remove_dir_all(PathBuf::from(dir.root()));
        }
    }

    // spec: mcp R1
    #[test]
    #[cfg(windows)]
    fn a_first_save_of_the_mcp_switch_that_fails_leaves_it_off_and_the_next_launch_tries_again() {
        use std::os::windows::fs::OpenOptionsExt;
        use windows_sys::Win32::Storage::FileSystem::FILE_SHARE_READ;
        let dir = dir("mcp-save-fails");
        let file = dir.root().join("settings.json");
        let before = "{\"version\": 1, \"showPill\": false}";
        // A launch while another program reads the file and lets no one replace it, for longer than a save waits.
        let held_launch = || {
            std::fs::write(&file, before).unwrap();
            let held = std::fs::OpenOptions::new()
                .read(true)
                .share_mode(FILE_SHARE_READ)
                .open(&file)
                .unwrap();
            let launch = load_settings(&dir);
            assert!(!mcp_server_on(dir.root()));
            drop(held);
            assert_eq!(
                std::fs::read_to_string(&file).unwrap(),
                before,
                "left as it was"
            );
            launch
        };
        let launch = held_launch();
        assert!(!launch.mcp_server, "off, as delia-mcp.exe reads it");
        assert!(!launch.show_pill);
        assert!(
            !launch.unreadable,
            "the file was read, so other changes still save"
        );
        // With no save in between, the next launch saves it off.
        assert!(!load_settings(&dir).mcp_server);
        assert!(!mcp_server_on(dir.root()));
        let saved: serde_json::Value =
            serde_json::from_str(&std::fs::read_to_string(&file).unwrap()).unwrap();
        assert_eq!(saved["mcpServer"], false);
        // A save in between, as of another setting, writes it off, and off it stays.
        let launch = held_launch();
        save_settings(
            &dir,
            &Settings {
                show_pill: true,
                ..launch
            },
        )
        .unwrap();
        assert!(!load_settings(&dir).mcp_server);
        assert!(!mcp_server_on(dir.root()));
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
        assert_eq!(
            older,
            Settings {
                mcp_server: false,
                summary_default_pending: false,
                ..Settings::default()
            }
        );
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
                show_pill_for_calls: false,
                detect_meetings: false,
                record_meetings: true,
                summary_engine: None,
                summary_engines: Default::default(),
                summary_template: None,
                summary_auto: Default::default(),
                mcp_server: false,
                webhook_format: None,
                hide_fillers: true,
                auto_update: true,
                audio_budget_gb: None,
                keep_audio_days: None,
                audio_budget_unlimited: false,
                audio_copy_folder: None,
                audio_copies_owed: Vec::new(),
                audio_copy_writer: None,
                ready_notification: true,
                microphone: None,
                record_call_sound: true,
                tip_headphones_dismissed: false,
                theme: None,
                language: None,
                summary_default_pending: false,
                summary_use_pending: false,
                summary_auto_waiting: Vec::new(),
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
        assert_eq!(
            load_settings(&dir),
            Settings {
                mcp_server: false,
                summary_default_pending: false,
                ..Settings::default()
            }
        );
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
                    show_pill_for_calls: false,
                    detect_meetings: true,
                    record_meetings: false,
                    summary_engine: None,
                    summary_engines: Default::default(),
                    summary_template: None,
                    summary_auto: Default::default(),
                    mcp_server: false,
                    webhook_format: None,
                    hide_fillers: true,
                    auto_update: true,
                    audio_budget_gb: None,
                    keep_audio_days: None,
                    audio_budget_unlimited: false,
                    audio_copy_folder: None,
                    audio_copies_owed: Vec::new(),
                    audio_copy_writer: None,
                    ready_notification: true,
                    microphone: None,
                    record_call_sound: true,
                    tip_headphones_dismissed: false,
                    theme: None,
                    language: None,
                    summary_default_pending: false,
                    summary_use_pending: false,
                    summary_auto_waiting: Vec::new(),
                    unreadable: false,
                },
                "{value}"
            );
            // Kept, with only the AI apps switch added at launch (mcp R1).
            let mut kept: serde_json::Value = serde_json::from_str(&file).unwrap();
            kept["mcpServer"] = false.into();
            let saved: serde_json::Value =
                serde_json::from_str(&std::fs::read_to_string(&path).unwrap()).unwrap();
            assert_eq!(saved, kept, "{value}: kept");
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

    // spec: recording R44
    // spec: summary R30
    #[test]
    fn the_one_default_engine_is_pending_only_at_a_genuine_first_launch_until_it_is_used() {
        let dir = dir("default-pending");
        // A first launch, with neither the file nor one set aside: Delia may make the engine on this PC the engine, once.
        let first = load_settings(&dir);
        assert!(first.summary_default_pending);
        save_settings(&dir, &first).unwrap();
        let text = std::fs::read_to_string(dir.root().join("settings.json")).unwrap();
        assert!(text.contains("\"summaryDefaultPending\": true"), "{text}");
        assert!(load_settings(&dir).summary_default_pending);
        save_settings(
            &dir,
            &Settings {
                summary_default_pending: false,
                ..first
            },
        )
        .unwrap();
        assert!(!load_settings(&dir).summary_default_pending);
        // A file from before the marker, which may hold a choice of none, never gets one.
        std::fs::write(
            dir.root().join("settings.json"),
            "{\"version\": 1, \"summaryEngine\": null}",
        )
        .unwrap();
        assert!(!load_settings(&dir).summary_default_pending);
        // Nor do the defaults after a file this version rejects, nor those while only that file, set aside, is left.
        std::fs::write(dir.root().join("settings.json"), "{").unwrap();
        assert!(
            !load_settings(&dir).summary_default_pending,
            "a rejected file"
        );
        assert!(dir.root().join("settings.json.bad").exists());
        let _ = std::fs::remove_file(dir.root().join("settings.json"));
        assert!(
            !load_settings(&dir).summary_default_pending,
            "only the set-aside file"
        );
        assert!(!Settings::default().summary_default_pending);
        assert!(!Settings::default().summary_use_pending);
        let _ = std::fs::remove_dir_all(PathBuf::from(dir.root()));
    }

    #[test]
    fn the_ready_notification_switch_is_saved_and_a_file_without_it_notifies() {
        let dir = dir("ready-notification");
        // The file of every launch before the switch.
        std::fs::write(
            dir.root().join("settings.json"),
            "{\"version\": 1, \"launchAtLoginRegistered\": true, \"showPill\": false}",
        )
        .unwrap();
        let older = load_settings(&dir);
        assert!(older.ready_notification);
        assert!(older.launch_at_login_registered);
        save_settings(
            &dir,
            &Settings {
                ready_notification: false,
                ..older.clone()
            },
        )
        .unwrap();
        let text = std::fs::read_to_string(dir.root().join("settings.json")).unwrap();
        assert!(text.contains("\"readyNotification\": false"), "{text}");
        assert_eq!(
            load_settings(&dir),
            Settings {
                ready_notification: false,
                ..older
            }
        );
        let _ = std::fs::remove_dir_all(PathBuf::from(dir.root()));
    }

    // spec: recording R41
    #[test]
    fn the_chosen_microphone_and_the_call_sound_switch_are_saved() {
        let dir = dir("microphone");
        let path = dir.root().join("settings.json");
        // A file from before the choice: Automatic.
        std::fs::write(
            &path,
            "{\"version\": 1, \"mcpServer\": false, \"showPill\": false}",
        )
        .unwrap();
        let older = load_settings(&dir);
        assert_eq!(older.microphone, None);
        assert!(older.record_call_sound, "the computer's sound is recorded");
        assert!(!older.tip_headphones_dismissed);
        save_settings(&dir, &older).unwrap();
        let text = std::fs::read_to_string(&path).unwrap();
        assert!(text.contains("\"microphone\": null"), "{text}");
        let chosen = Settings {
            microphone: Some(ChosenMicrophone {
                uid: "wasapi:{0.0.1.00000000}.{usb}".into(),
                name: "USB Microphone".into(),
            }),
            record_call_sound: false,
            tip_headphones_dismissed: true,
            ..older.clone()
        };
        save_settings(&dir, &chosen).unwrap();
        let text = std::fs::read_to_string(&path).unwrap();
        assert!(text.contains("\"recordCallSound\": false"), "{text}");
        assert!(text.contains("\"tipHeadphonesDismissed\": true"), "{text}");
        assert!(
            text.contains("\"uid\": \"wasapi:{0.0.1.00000000}.{usb}\""),
            "{text}"
        );
        assert!(text.contains("\"name\": \"USB Microphone\""), "{text}");
        assert_eq!(load_settings(&dir), chosen);
        // A value of another shape is Automatic, and the rest of the file is read.
        for value in ["7", "\"usb\"", "{\"uid\": \"usb\"}", "[]"] {
            std::fs::write(
                &path,
                format!("{{\"version\": 1, \"showPill\": false, \"mcpServer\": false, \"microphone\": {value}}}"),
            )
            .unwrap();
            let loaded = load_settings(&dir);
            assert_eq!(loaded.microphone, None, "{value}");
            assert!(!loaded.show_pill, "{value}");
            assert!(!dir.root().join("settings.json.bad").exists(), "{value}");
        }
        let _ = std::fs::remove_dir_all(PathBuf::from(dir.root()));
    }

    // spec: setup R24 mcp R10
    #[test]
    fn the_theme_and_the_language_are_saved_and_a_file_without_them_follows_windows() {
        let dir = dir("appearance");
        let path = dir.root().join("settings.json");
        assert_eq!(saved_language(dir.root()), None, "no file");
        // The file of every launch before the choice.
        std::fs::write(
            &path,
            "{\"version\": 1, \"launchAtLoginRegistered\": true, \"showPill\": false}",
        )
        .unwrap();
        let older = load_settings(&dir);
        assert_eq!(
            (older.theme.as_deref(), older.language.as_deref()),
            (None, None)
        );
        assert_eq!(saved_language(dir.root()), None);
        let chosen = Settings {
            theme: Some("dark".into()),
            language: Some("es".into()),
            ..older.clone()
        };
        save_settings(&dir, &chosen).unwrap();
        let text = std::fs::read_to_string(&path).unwrap();
        assert!(text.contains("\"theme\": \"dark\""), "{text}");
        assert!(text.contains("\"language\": \"es\""), "{text}");
        assert_eq!(load_settings(&dir), chosen);
        // Read as the local MCP server reads it, changing nothing.
        assert_eq!(saved_language(dir.root()).as_deref(), Some("es"));
        assert_eq!(std::fs::read_to_string(&path).unwrap(), text);
        // A value this version does not know is kept as it is; the shell follows Windows for it.
        std::fs::write(
            &path,
            "{\"version\": 1, \"mcpServer\": false, \"theme\": \"sepia\", \"language\": \"fr\"}",
        )
        .unwrap();
        let newer = load_settings(&dir);
        assert_eq!(newer.theme.as_deref(), Some("sepia"));
        assert_eq!(newer.language.as_deref(), Some("fr"));
        // A value of another shape is none, and the rest of the file is read.
        for value in ["7", "null", "{\"name\": \"dark\"}"] {
            std::fs::write(
                &path,
                format!(
                    "{{\"version\": 1, \"showPill\": false, \"mcpServer\": false, \"theme\": {value}, \"language\": {value}}}"
                ),
            )
            .unwrap();
            let loaded = load_settings(&dir);
            assert_eq!((loaded.theme, loaded.language), (None, None), "{value}");
            assert!(!loaded.show_pill, "{value}");
            assert!(!dir.root().join("settings.json.bad").exists(), "{value}");
            assert_eq!(saved_language(dir.root()), None, "{value}");
        }
        // A file of another version is set aside at launch, so it names no language.
        std::fs::write(&path, "{\"version\": 2, \"language\": \"ru\"}").unwrap();
        assert_eq!(saved_language(dir.root()), None);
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
    #[cfg(windows)]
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

    // spec: recording R28
    #[cfg(target_os = "linux")]
    #[test]
    fn linux_advisory_locks_do_not_hide_readable_settings() {
        let dir = dir("advisory-lock");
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
        let read = load_settings(&dir);
        assert!(!read.unreadable);
        assert!(!read.show_pill);
        assert_eq!(std::fs::read(&path).unwrap(), saved);
        assert!(!dir.root().join("settings.json.bad").exists());
        drop(other);
        let _ = std::fs::remove_dir_all(dir.root());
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

    // spec: recording R43 R47
    #[test]
    fn no_limit_and_the_audio_copies_are_saved_only_while_set_and_read_by_their_shape() {
        let dir = dir("audio-copies");
        let file = dir.root().join("settings.json");
        let chosen = Settings {
            audio_budget_unlimited: true,
            audio_copy_folder: Some("D:\\Calls".into()),
            audio_copies_owed: vec!["b".into(), "a".into()],
            audio_copy_writer: Some("w1".into()),
            ..Settings::default()
        };
        save_settings(&dir, &chosen).unwrap();
        assert_eq!(load_settings(&dir), chosen);
        // Unset, none of them is written.
        save_settings(&dir, &Settings::default()).unwrap();
        let text = std::fs::read_to_string(&file).unwrap();
        for key in [
            "audioBudgetUnlimited",
            "audioCopyFolder",
            "audioCopiesOwed",
            "audioCopyWriter",
        ] {
            assert!(!text.contains(key), "{key} in {text}");
        }
        // Of another shape, each is as if missing, and the rest of the file is read.
        std::fs::write(
            &file,
            "{\"version\": 1, \"showPill\": false, \"audioBudgetUnlimited\": \"yes\", \"audioCopyFolder\": 3, \"audioCopiesOwed\": [\"a\", 4, \"c\"], \"audioCopyWriter\": []}",
        )
        .unwrap();
        let read = load_settings(&dir);
        assert!(!read.show_pill);
        assert!(!read.audio_budget_unlimited);
        assert_eq!(read.audio_copy_folder, None);
        assert_eq!(
            read.audio_copies_owed,
            vec!["a".to_string(), "c".to_string()]
        );
        assert_eq!(read.audio_copy_writer, None);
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
    // spec: summary R25
    #[test]
    fn the_automatic_summaries_choice_is_saved_with_its_host_and_an_earlier_file_has_none() {
        let dir = dir("summary-auto");
        let path = dir.root().join("settings.json");
        // A file from before the switch, with a cloud engine chosen: no choice, so that engine's is off (R25).
        std::fs::write(&path, "{\"version\": 1, \"summaryEngine\": \"anthropic\"}").unwrap();
        let older = load_settings(&dir);
        assert!(older.summary_auto.is_empty());
        let mut chosen = older.clone();
        chosen.summary_auto.insert(
            "anthropic".into(),
            AutoChoice {
                host: "api.anthropic.com".into(),
                on: true,
            },
        );
        save_settings(&dir, &chosen).unwrap();
        let text = std::fs::read_to_string(&path).unwrap();
        assert!(
            text.contains("\"summaryAuto\": {\n    \"anthropic\": {\n      \"host\": \"api.anthropic.com\",\n      \"on\": true\n    }\n  }"),
            "{text}"
        );
        assert_eq!(load_settings(&dir), chosen);
        // A value of another shape is no choice, and the rest of the file is read.
        for value in ["7", "\"on\"", "{\"anthropic\": true}", "null"] {
            std::fs::write(
                &path,
                format!("{{\"version\": 1, \"showPill\": false, \"summaryAuto\": {value}}}"),
            )
            .unwrap();
            let loaded = load_settings(&dir);
            assert!(loaded.summary_auto.is_empty(), "{value}");
            assert!(!loaded.show_pill, "{value}");
            assert!(!dir.root().join("settings.json.bad").exists(), "{value}");
        }
        let _ = std::fs::remove_dir_all(PathBuf::from(dir.root()));
    }

    // spec: summary R30
    #[test]
    fn a_download_and_use_is_saved_with_the_settings_and_a_file_without_it_has_none() {
        let dir = dir("use-pending");
        std::fs::write(dir.root().join("settings.json"), "{\"version\": 1}").unwrap();
        let older = load_settings(&dir);
        assert!(!older.summary_use_pending, "a file from before it");
        let waiting = Settings {
            summary_use_pending: true,
            ..older
        };
        save_settings(&dir, &waiting).unwrap();
        let text = std::fs::read_to_string(dir.root().join("settings.json")).unwrap();
        assert!(text.contains("\"summaryUsePending\": true"), "{text}");
        assert_eq!(load_settings(&dir), waiting);
        let _ = std::fs::remove_dir_all(PathBuf::from(dir.root()));
    }
}
