// Spec: docs/specs/setup.md
//! Settings' Appearance (setup R24): the theme and the language Delia shows itself in, Windows' own until the user
//! chooses one. The theme is Tauri's app theme: tao gives it to the window's title bar and to WebView2's preferred
//! colour scheme, which the page's `prefers-color-scheme` follows. The language is the strings module's, which the
//! shell and each window made after the change speak; the open window hears `language-changed`.

use crate::notes::NotesState;
use crate::strings::s;
use delia_store::settings::{Settings, save_settings};
use serde::Serialize;
use tauri::{AppHandle, Emitter, State, Theme};

/// What Settings shows: each choice by its name in `settings.json`, none for Windows' own.
#[derive(Debug, PartialEq, Serialize)]
pub struct Appearance {
    theme: Option<String>,
    language: Option<String>,
}

/// The theme a saved name gives: `light` or `dark`; none, and a name this version does not know, follow Windows.
fn app_theme(name: Option<&str>) -> Option<Theme> {
    match name {
        Some("light") => Some(Theme::Light),
        Some("dark") => Some(Theme::Dark),
        _ => None,
    }
}

/// A Theme the list offers: its theme, none for Windows' own; any other name is refused.
fn accepted_theme(name: Option<&str>) -> Result<Option<Theme>, ()> {
    match (name, app_theme(name)) {
        (Some(_), None) => Err(()),
        (_, theme) => Ok(theme),
    }
}

/// A Language the list offers: one of the catalog's, or none for Windows' own; any other is refused.
fn accepted_language(name: Option<&str>) -> Result<(), ()> {
    match name {
        Some(name) if !s::LANGUAGES.contains(&name) => Err(()),
        _ => Ok(()),
    }
}

/// The saved choices as Delia takes them: a name it does not know shows as Windows' own, which it follows.
fn shown(settings: &Settings) -> Appearance {
    Appearance {
        theme: settings
            .theme
            .clone()
            .filter(|name| app_theme(Some(name)).is_some()),
        language: settings
            .language
            .clone()
            .filter(|name| s::LANGUAGES.contains(&name.as_str())),
    }
}

/// At launch, before the notes' speaker names, the tray, the pill and any window: the saved theme and language.
pub fn start(app: &AppHandle, settings: &Settings) {
    s::choose(settings.language.as_deref());
    app.set_theme(app_theme(settings.theme.as_deref()));
}

#[tauri::command]
pub fn appearance_get(state: State<NotesState>) -> Appearance {
    shown(&state.settings.lock().unwrap())
}

/// Theme, saved before it is taken (recording R28): the window and its title bar take it at once.
#[tauri::command(async)]
pub fn theme_set(
    app: AppHandle,
    state: State<NotesState>,
    theme: Option<String>,
) -> Result<(), String> {
    let chosen = accepted_theme(theme.as_deref()).map_err(|()| s::error_unexpected("theme"))?;
    let mut settings = state.settings.lock().unwrap();
    let mut changed = settings.clone();
    changed.theme = theme;
    save_settings(&state.data_dir, &changed).map_err(|e| s::settings_error_save(&e.to_string()))?;
    *settings = changed;
    // `set_theme` waits for the UI thread, where `appearance_get` may be waiting for this lock.
    drop(settings);
    app.set_theme(chosen);
    Ok(())
}

/// Language, saved before it is taken: the shell speaks it at once, the tray's menu and the names Delia gives with it,
/// and the window hears `language-changed` with the language the shell now speaks, which it is made again in.
#[tauri::command(async)]
pub fn language_set(
    app: AppHandle,
    state: State<NotesState>,
    language: Option<String>,
) -> Result<(), String> {
    accepted_language(language.as_deref()).map_err(|()| s::error_unexpected("language"))?;
    let mut settings = state.settings.lock().unwrap();
    let mut changed = settings.clone();
    changed.language = language;
    save_settings(&state.data_dir, &changed).map_err(|e| s::settings_error_save(&e.to_string()))?;
    s::choose(changed.language.as_deref());
    state.notes.set_labels(crate::notes::labels());
    *settings = changed;
    drop(settings);
    crate::tray::retell(&app);
    let _ = app.emit("language-changed", s::app_language());
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::{Appearance, accepted_language, accepted_theme, app_theme, shown};
    use delia_store::settings::Settings;
    use tauri::Theme;

    // spec: setup R24
    #[test]
    fn a_saved_theme_is_light_or_dark_and_anything_else_follows_windows() {
        assert_eq!(app_theme(Some("light")), Some(Theme::Light));
        assert_eq!(app_theme(Some("dark")), Some(Theme::Dark));
        assert_eq!(app_theme(None), None);
        assert_eq!(app_theme(Some("sepia")), None, "a newer version's");
        assert_eq!(app_theme(Some("Dark")), None);
    }

    // spec: setup R24
    #[test]
    fn a_choice_the_list_does_not_offer_is_refused() {
        assert_eq!(accepted_theme(None), Ok(None));
        assert_eq!(accepted_theme(Some("light")), Ok(Some(Theme::Light)));
        assert_eq!(accepted_theme(Some("dark")), Ok(Some(Theme::Dark)));
        for refused in ["sepia", "Dark", ""] {
            assert_eq!(accepted_theme(Some(refused)), Err(()), "{refused}");
        }
        for language in [None, Some("en"), Some("ru"), Some("es")] {
            assert_eq!(accepted_language(language), Ok(()));
        }
        for refused in ["fr", "EN", ""] {
            assert_eq!(accepted_language(Some(refused)), Err(()), "{refused}");
        }
    }

    // spec: setup R24
    #[test]
    fn settings_shows_a_choice_this_version_does_not_know_as_windows_own() {
        let shows = |theme: Option<&str>, language: Option<&str>| {
            shown(&Settings {
                theme: theme.map(str::to_string),
                language: language.map(str::to_string),
                ..Settings::default()
            })
        };
        assert_eq!(
            shows(None, None),
            Appearance {
                theme: None,
                language: None
            }
        );
        assert_eq!(
            shows(Some("dark"), Some("ru")),
            Appearance {
                theme: Some("dark".into()),
                language: Some("ru".into())
            }
        );
        assert_eq!(
            shows(Some("sepia"), Some("fr")),
            Appearance {
                theme: None,
                language: None
            }
        );
        for language in ["en", "ru", "es"] {
            assert_eq!(
                shows(Some("light"), Some(language)).language.as_deref(),
                Some(language)
            );
        }
    }
}
