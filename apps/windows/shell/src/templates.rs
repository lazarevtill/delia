// Spec: docs/specs/summary.md
//! The user's own summary templates and the default template (R19, R20): Settings' commands, each change made under
//! one lock and saved before the window hears `templates-changed`.

use crate::notes::NotesState;
use crate::strings::s;
use crate::summary_run;
use delia_store::DataDir;
use delia_store::settings::save_settings;
use delia_store::summary_file::Loaded;
use delia_store::templates_file::{
    Change, ChangeError, Limits, Template, Templates, load_templates, save_templates,
};
use serde::{Deserialize, Serialize};
use std::sync::{LazyLock, Mutex};
use tauri::{AppHandle, Emitter, State};

/// `customTemplates` of `shared/config/summary.json`.
#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct Config {
    custom_templates: Limits,
}

static CONFIG: LazyLock<Config> = LazyLock::new(|| {
    serde_json::from_str(include_str!("../../../../shared/config/summary.json"))
        .expect("shared/config/summary.json is valid; a test parses it")
});

/// R19: the user's changes are made one at a time.
static LOCK: Mutex<()> = Mutex::new(());

fn limits() -> Limits {
    CONFIG.custom_templates
}

/// R19, R20: the user's templates, the default and whether a newer Delia wrote the file, as Settings shows them.
#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
pub struct TemplatesView {
    templates: Vec<Template>,
    default: String,
    newer: bool,
}

/// R19: the user's templates; a file that cannot be read is refused with why.
fn read(data_dir: &DataDir) -> Result<Loaded<Templates>, String> {
    load_templates(data_dir, limits()).map_err(|e| s::summary_template_error_save(&e.to_string()))
}

/// R20: the default of the setting `chosen`: a built-in template or one of the user's, else the first built-in one.
fn default_of(chosen: Option<&str>, own: &Templates) -> String {
    let built_in = summary_run::built_in_templates();
    match chosen {
        Some(id) if built_in.contains(&id) || own.get(id).is_some() => id.to_string(),
        _ => built_in[0].to_string(),
    }
}

/// R24, collections R4: the template a ready note's automatic summary takes, where its picker starts with no summary
/// saved: its collection's template `collection` while it is there, else the default of the setting `chosen` (R20).
pub(crate) fn start(data_dir: &DataDir, chosen: Option<&str>, collection: Option<&str>) -> String {
    let own = match load_templates(data_dir, limits()) {
        Ok(Loaded::File(own)) => own,
        _ => Templates::default(),
    };
    start_of(chosen, collection, &own)
}

fn start_of(chosen: Option<&str>, collection: Option<&str>, own: &Templates) -> String {
    match collection {
        Some(id) if default_of(Some(id), own) == id => id.to_string(),
        _ => default_of(chosen, own),
    }
}

/// R14, R19: the instructions of the user's template `id`, if there is one.
pub(crate) fn instructions(data_dir: &DataDir, id: &str) -> Option<String> {
    match load_templates(data_dir, limits()) {
        Ok(Loaded::File(own)) => own.get(id).map(|t| t.instructions.clone()),
        _ => None,
    }
}

fn words(error: ChangeError) -> String {
    let limits = limits();
    match error {
        ChangeError::Name => s::summary_template_error_name(),
        ChangeError::NameLong => {
            s::summary_template_error_name_long(&limits.max_name_chars.to_string())
        }
        ChangeError::NameTaken => s::summary_template_error_name_taken(),
        ChangeError::Instructions => s::summary_template_error_instructions(),
        ChangeError::InstructionsLong => {
            s::summary_template_error_instructions_long(&limits.max_instructions_chars.to_string())
        }
        ChangeError::Full => s::summary_template_error_full(&limits.max_templates.to_string()),
        ChangeError::Missing => s::summary_error_template(),
    }
}

/// R19: makes `change` under the lock and saves it; the window hears `templates-changed`.
fn change(app: &AppHandle, state: &NotesState, change: Change) -> Result<Templates, String> {
    let _held = LOCK.lock().unwrap();
    let before = match read(&state.data_dir)? {
        Loaded::Newer => return Err(s::summary_error_templates_newer()),
        Loaded::File(own) => own,
        Loaded::None => Templates::default(),
    };
    let after = before.changed(&change, limits()).map_err(words)?;
    save_templates(&state.data_dir, &after, limits())
        .map_err(|e| s::summary_template_error_save(&e.to_string()))?;
    let _ = app.emit("templates-changed", ());
    Ok(after)
}

/// R19, R20: what Settings and the note's picker show.
#[tauri::command(async)]
pub fn summary_templates(state: State<NotesState>) -> Result<TemplatesView, String> {
    let chosen = state.settings.lock().unwrap().summary_template.clone();
    let (own, newer) = match read(&state.data_dir)? {
        Loaded::Newer => (Templates::default(), true),
        Loaded::File(own) => (own, false),
        Loaded::None => (Templates::default(), false),
    };
    Ok(TemplatesView {
        default: default_of(chosen.as_deref(), &own),
        templates: own.templates,
        newer,
    })
}

/// R19: adds a template; its id comes back.
#[tauri::command(async)]
pub fn summary_template_add(
    app: AppHandle,
    state: State<NotesState>,
    name: String,
    instructions: String,
) -> Result<String, String> {
    let after = change(&app, &state, Change::Add { name, instructions })?;
    Ok(after
        .templates
        .last()
        .expect("an add leaves at least one template")
        .id
        .clone())
}

/// R19: changes a template's name and instructions; its id stays.
#[tauri::command(async)]
pub fn summary_template_edit(
    app: AppHandle,
    state: State<NotesState>,
    id: String,
    name: String,
    instructions: String,
) -> Result<(), String> {
    change(
        &app,
        &state,
        Change::Edit {
            id,
            name,
            instructions,
        },
    )
    .map(drop)
}

/// R19: deletes a template; the summaries written with it stay as they are.
#[tauri::command(async)]
pub fn summary_template_delete(
    app: AppHandle,
    state: State<NotesState>,
    id: String,
) -> Result<(), String> {
    change(&app, &state, Change::Delete { id }).map(drop)
}

/// R20: the default template, a built-in one or one of the user's, saved before it is taken.
#[tauri::command(async)]
pub fn summary_template_default(
    app: AppHandle,
    state: State<NotesState>,
    id: String,
) -> Result<(), String> {
    let _held = LOCK.lock().unwrap();
    let own = match read(&state.data_dir)? {
        Loaded::File(own) => own,
        _ => Templates::default(),
    };
    if default_of(Some(&id), &own) != id {
        return Err(s::summary_error_template());
    }
    let mut settings = state.settings.lock().unwrap();
    let mut changed = settings.clone();
    changed.summary_template = Some(id);
    save_settings(&state.data_dir, &changed).map_err(|e| s::settings_error_save(&e.to_string()))?;
    *settings = changed;
    drop(settings);
    let _ = app.emit("templates-changed", ());
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::{CONFIG, default_of, start_of};
    use delia_store::templates_file::{Template, Templates};

    // spec: summary R20
    #[test]
    fn the_default_is_a_template_that_is_there_else_the_first_built_in_one() {
        let own = Templates {
            next: 2,
            templates: vec![Template {
                id: "custom-1".into(),
                name: "Sales".into(),
                instructions: "Notes".into(),
            }],
        };
        assert_eq!(default_of(None, &own), "general");
        assert_eq!(default_of(Some("standup"), &own), "standup");
        assert_eq!(default_of(Some("custom-1"), &own), "custom-1");
        assert_eq!(default_of(Some("custom-2"), &own), "general");
        assert!(CONFIG.custom_templates.max_templates > 0);
    }

    // spec: summary R24, collections R4
    #[test]
    fn an_automatic_summary_takes_its_collections_template_while_it_is_there_else_the_default() {
        let own = Templates {
            next: 2,
            templates: vec![Template {
                id: "custom-1".into(),
                name: "Sales".into(),
                instructions: "Notes".into(),
            }],
        };
        assert_eq!(
            start_of(Some("standup"), Some("custom-1"), &own),
            "custom-1"
        );
        assert_eq!(
            start_of(Some("standup"), Some("one-on-one"), &own),
            "one-on-one"
        );
        assert_eq!(start_of(Some("standup"), Some("custom-2"), &own), "standup");
        assert_eq!(start_of(Some("standup"), None, &own), "standup");
        assert_eq!(start_of(None, None, &own), "general");
    }
}
