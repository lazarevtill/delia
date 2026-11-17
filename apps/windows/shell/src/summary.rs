// Spec: docs/specs/summary.md
//! The summary engines as the window sees them: which engines there are, from `shared/config/summary.json`, and each
//! engine's key, kept in Credential Manager (R9).

use crate::credentials;
use crate::strings::s;
use serde::Deserialize;
use std::sync::LazyLock;

/// The part of `shared/config/summary.json` the window needs: the engines.
#[derive(Deserialize)]
struct Config {
    presets: Vec<Preset>,
}

#[derive(Deserialize)]
struct Preset {
    id: String,
}

static CONFIG: LazyLock<Config> = LazyLock::new(|| {
    serde_json::from_str(include_str!("../../../../shared/config/summary.json"))
        .expect("shared/config/summary.json is valid; a test parses it")
});

/// An engine the config names; any other text the window sends is refused.
fn preset(id: &str) -> Result<&'static str, String> {
    CONFIG
        .presets
        .iter()
        .find(|p| p.id == id)
        .map(|p| p.id.as_str())
        .ok_or_else(|| s::error_unexpected(id))
}

/// R9: whether the engine has a key saved; the key itself never reaches the window.
#[tauri::command(async)]
pub fn summary_key_saved(preset: String) -> Result<bool, String> {
    let target = credentials::target(self::preset(&preset)?);
    credentials::read(&target)
        .map(|key| key.is_some())
        .map_err(|e| s::summary_error_key(&e.to_string()))
}

/// R9: saves the engine's key, trimmed; an empty one removes it.
#[tauri::command(async)]
pub fn summary_key_set(preset: String, key: String) -> Result<(), String> {
    let target = credentials::target(self::preset(&preset)?);
    credentials::save(&target, &key).map_err(|e| s::summary_error_key(&e.to_string()))
}

/// R9: removes the engine's key.
#[tauri::command(async)]
pub fn summary_key_clear(preset: String) -> Result<(), String> {
    let target = credentials::target(self::preset(&preset)?);
    credentials::delete(&target).map_err(|e| s::summary_error_key(&e.to_string()))
}

#[cfg(test)]
mod tests {
    use super::{CONFIG, preset};

    // spec: summary R9
    #[test]
    fn only_an_engine_the_config_names_has_a_key() {
        let ids: Vec<&str> = CONFIG.presets.iter().map(|p| p.id.as_str()).collect();
        assert_eq!(
            ids,
            [
                "anthropic",
                "openai",
                "litellm",
                "llamacpp",
                "ollama",
                "lmstudio",
                "custom"
            ]
        );
        assert_eq!(preset("ollama"), Ok("ollama"));
        for other in ["", "Anthropic", "../anthropic", "anthropic.cloud"] {
            assert!(preset(other).is_err(), "{other}");
        }
    }
}
