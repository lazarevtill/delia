// Spec: docs/specs/recording.md
//! Recordings' audio kept (R31, R43): the budget and the days kept, as the user chooses them in Settings, saved before
//! they are taken, and the sweep they start.

use crate::notes::NotesState;
use crate::strings::s;
use delia_store::settings::{Settings, save_settings};
use serde::{Deserialize, Serialize};
use std::sync::LazyLock;
use tauri::State;

/// `shared/config/retention.json`.
#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct Config {
    budget_choices_gb: Vec<u32>,
    keep_days_choices: Vec<u32>,
}

static CONFIG: LazyLock<Config> = LazyLock::new(|| {
    serde_json::from_str(include_str!("../../../../shared/config/retention.json"))
        .expect("shared/config/retention.json is valid; a test parses it")
});

const GIB: u64 = 1 << 30;

/// R43: the budget the settings give, in bytes: the user's choice, else `audioRetentionBytes`; none at all while
/// `settings.json` could not be read, as its choice may be larger than the default and audio swept is gone.
pub(crate) fn budget(settings: &Settings) -> u64 {
    if settings.unreadable {
        return u64::MAX;
    }
    settings
        .audio_budget_gb
        .map_or_else(delia_audio::audio_retention_bytes, |gb| u64::from(gb) * GIB)
}

/// R43: what Settings shows: the user's choices, none for the defaults, and the default budget.
#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
pub struct RetentionView {
    budget_gb: Option<u32>,
    keep_days: Option<u32>,
    default_bytes: u64,
}

#[tauri::command(async)]
pub fn retention_get(state: State<NotesState>) -> RetentionView {
    let settings = state.settings.lock().unwrap();
    RetentionView {
        budget_gb: settings.audio_budget_gb,
        keep_days: settings.keep_audio_days,
        default_bytes: delia_audio::audio_retention_bytes(),
    }
}

/// R43: saves the budget and the days kept, each one of the config's choices or none, then sweeps by them at once;
/// a choice the config does not offer is refused and changes nothing.
#[tauri::command(async)]
pub fn retention_set(
    state: State<NotesState>,
    budget_gb: Option<u32>,
    keep_days: Option<u32>,
) -> Result<(), String> {
    let offered =
        |choice: Option<u32>, choices: &[u32]| choice.is_none_or(|c| choices.contains(&c));
    if !offered(budget_gb, &CONFIG.budget_choices_gb)
        || !offered(keep_days, &CONFIG.keep_days_choices)
    {
        return Err(s::error_unexpected("retention"));
    }
    let changed = {
        let mut settings = state.settings.lock().unwrap();
        let mut changed = settings.clone();
        changed.audio_budget_gb = budget_gb;
        changed.keep_audio_days = keep_days;
        save_settings(&state.data_dir, &changed)
            .map_err(|e| s::settings_error_save(&e.to_string()))?;
        *settings = changed.clone();
        changed
    };
    state
        .notes
        .set_retention(budget(&changed), changed.keep_audio_days);
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::{CONFIG, GIB, budget};
    use delia_store::settings::Settings;

    // spec: recording R43
    #[test]
    fn the_budget_is_the_users_choice_else_the_default() {
        assert!(!CONFIG.budget_choices_gb.is_empty() && !CONFIG.keep_days_choices.is_empty());
        let mut settings = Settings::default();
        assert_eq!(budget(&settings), delia_audio::audio_retention_bytes());
        settings.audio_budget_gb = Some(5);
        assert_eq!(budget(&settings), 5 * GIB);
        // Settings another program held at launch sweep nothing.
        settings.unreadable = true;
        assert_eq!(budget(&settings), u64::MAX);
    }
}
