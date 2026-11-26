// Spec: docs/specs/collections.md
//! The user's collections (R1 to R5): Settings' and the note page's commands, each change made under one lock and
//! saved before the window hears `collections-changed`, and the sorting of a note that becomes ready.

use crate::notes::NotesState;
use crate::strings::s;
use delia_core::collections::{Rule as SortRule, sort_into};
use delia_store::DataDir;
use delia_store::collections_file::{
    Change, ChangeError, Collection, Collections, Limits, load_collections, save_collections,
};
use delia_store::notes::Peeked;
use delia_store::summary_file::Loaded;
use serde::Serialize;
use std::collections::BTreeMap;
use std::sync::{LazyLock, Mutex};
use tauri::{AppHandle, Emitter, Manager, State};

static LIMITS: LazyLock<Limits> = LazyLock::new(|| {
    serde_json::from_str(include_str!("../../../../shared/config/collections.json"))
        .expect("shared/config/collections.json is valid; a test parses it")
});

/// R1: the changes are made one at a time, the sorting of a ready note among them.
static LOCK: Mutex<()> = Mutex::new(());

/// R1: what Settings, the Notes list and the note page show.
#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
pub struct CollectionsView {
    collections: Vec<Collection>,
    notes: BTreeMap<String, Option<String>>,
    newer: bool,
}

fn read(data_dir: &DataDir) -> Result<Loaded<Collections>, String> {
    load_collections(data_dir, *LIMITS).map_err(|e| s::collections_error_save(&e.to_string()))
}

fn words(error: ChangeError) -> String {
    match error {
        ChangeError::Name => s::collections_error_name(),
        ChangeError::NameLong => s::collections_error_name_long(&LIMITS.max_name_chars.to_string()),
        ChangeError::NameTaken => s::collections_error_name_taken(),
        ChangeError::Full => s::collections_error_full(&LIMITS.max_collections.to_string()),
        ChangeError::Rule => s::collections_error_rule(),
        ChangeError::RuleLong => s::collections_error_rule_long(&LIMITS.max_rule_chars.to_string()),
        ChangeError::Rules => s::collections_error_rules(&LIMITS.max_rules.to_string()),
        ChangeError::Missing => s::collections_error_missing(),
    }
}

/// Ask R7: each sorted note's collection by its name; none when the file cannot be read or a newer Delia wrote it.
pub fn names_by_note(data_dir: &DataDir) -> BTreeMap<String, String> {
    let Ok(Loaded::File(file)) = read(data_dir) else {
        return BTreeMap::new();
    };
    file.notes
        .into_iter()
        .filter_map(|(note, id)| {
            let name = file
                .collections
                .iter()
                .find(|c| Some(&c.id) == id.as_ref())?;
            Some((note, name.name.clone()))
        })
        .collect()
}

#[tauri::command(async)]
pub fn collections_get(state: State<NotesState>) -> Result<CollectionsView, String> {
    let (file, newer) = match read(&state.data_dir)? {
        Loaded::Newer => (Collections::default(), true),
        Loaded::File(file) => (file, false),
        Loaded::None => (Collections::default(), false),
    };
    Ok(CollectionsView {
        collections: file.collections,
        notes: file.notes,
        newer,
    })
}

/// R1 to R5: makes `change` under the lock and saves it; the window hears `collections-changed`.
#[tauri::command(async)]
pub fn collections_change(
    app: AppHandle,
    state: State<NotesState>,
    change: Change,
) -> Result<(), String> {
    let _held = LOCK.lock().unwrap();
    let before = match read(&state.data_dir)? {
        Loaded::Newer => return Err(s::collections_error_newer()),
        Loaded::File(file) => file,
        Loaded::None => Collections::default(),
    };
    let after = before.changed(&change, *LIMITS).map_err(words)?;
    save_collections(&state.data_dir, &after, *LIMITS)
        .map_err(|e| s::collections_error_save(&e.to_string()))?;
    let _ = app.emit("collections-changed", ());
    Ok(())
}

/// R3: the collections' rules as the sorting takes them.
fn rules_of(collections: &Collections) -> Vec<(String, Vec<SortRule>)> {
    collections
        .collections
        .iter()
        .map(|c| {
            let rules = c
                .rules
                .iter()
                .map(|r| match r.kind.as_str() {
                    "title" => SortRule::Title(r.text.clone()),
                    _ => SortRule::Person(r.text.clone()),
                })
                .collect();
            (c.id.clone(), rules)
        })
        .collect()
}

/// R4: the template the collection of the note `note` names, if it is in one that names one.
pub(crate) fn template_of(data_dir: &DataDir, note: &str) -> Option<String> {
    let Ok(Loaded::File(file)) = load_collections(data_dir, *LIMITS) else {
        return None;
    };
    let collection = file.notes.get(note)?.as_deref()?;
    file.collections
        .into_iter()
        .find(|c| c.id == collection)?
        .template
}

/// Search R3: the name of the collection each note is in, for the sidebar's order; none when the file cannot be read.
pub(crate) fn names(data_dir: &DataDir) -> BTreeMap<String, String> {
    let Ok(Loaded::File(file)) = load_collections(data_dir, *LIMITS) else {
        return BTreeMap::new();
    };
    file.notes
        .into_iter()
        .filter_map(|(note, at)| {
            let at = at?;
            let collection = file.collections.iter().find(|c| c.id == at)?;
            Some((note, collection.name.clone()))
        })
        .collect()
}

/// R3: the notes saved ready while the launch still opens the notes, sorted once they are open; none after.
static WAITING: Mutex<Option<Vec<String>>> = Mutex::new(Some(Vec::new()));

/// R3: the notes are open: the notes saved ready meanwhile are sorted now, and every later one when it is saved.
pub(crate) fn notes_opened(app: &AppHandle) {
    let waiting = WAITING.lock().unwrap().take().unwrap_or_default();
    for id in waiting {
        became_ready(app, &id);
    }
}

/// R3: a note saved ready that was never sorted or moved goes to the first collection whose rule it matches, or to
/// none, once; with no collections, or a file this version cannot change, nothing happens, and a meeting file that
/// is there but cannot be read leaves the note unsorted.
pub(crate) fn became_ready(app: &AppHandle, id: &str) {
    let state = {
        let mut waiting = WAITING.lock().unwrap();
        match (app.try_state::<NotesState>(), waiting.as_mut()) {
            (Some(state), _) => state,
            (None, Some(list)) => {
                list.push(id.to_string());
                return;
            }
            (None, None) => return,
        }
    };
    let _held = LOCK.lock().unwrap();
    let Ok(Loaded::File(before)) = load_collections(&state.data_dir, *LIMITS) else {
        return;
    };
    if before.collections.is_empty() || before.notes.contains_key(id) {
        return;
    }
    let Some(note) = state.notes.get(id) else {
        return;
    };
    let people = match state.notes.store().peek_meeting(id) {
        Ok(Peeked::Missing) => Vec::new(),
        Ok(Peeked::File(meeting)) => meeting.attendees,
        Ok(Peeked::Unreadable) | Err(_) => return,
    };
    let target = sort_into(&rules_of(&before), &note.title, &people).map(str::to_string);
    let change = Change::Sorted {
        note: id.to_string(),
        collection: target,
    };
    let Ok(after) = before.changed(&change, *LIMITS) else {
        return;
    };
    match save_collections(&state.data_dir, &after, *LIMITS) {
        Ok(()) => {
            let _ = app.emit("collections-changed", ());
        }
        Err(e) => delia_core::log::log(
            "a ready note could not be sorted into its collection",
            &[("error", &e)],
        ),
    }
}

#[cfg(test)]
mod tests {
    use super::{LIMITS, rules_of};
    use delia_store::collections_file::{Change, Collections};

    // spec: collections R3
    #[test]
    fn the_saved_rules_are_the_ones_the_sorting_takes() {
        assert!(LIMITS.max_collections > 0 && LIMITS.max_rules > 0);
        let file = Collections::default()
            .changed(
                &Change::Add {
                    name: "Sales".into(),
                },
                *LIMITS,
            )
            .unwrap();
        let rules = serde_json::from_value(serde_json::json!([
            {"kind": "title", "text": "demo"},
            {"kind": "person", "text": "@acme.com"}
        ]))
        .unwrap();
        let file = file
            .changed(
                &Change::Rules {
                    id: "collection-1".into(),
                    rules,
                },
                *LIMITS,
            )
            .unwrap();
        let taken = rules_of(&file);
        assert_eq!(taken.len(), 1);
        assert!(taken[0].1[0].matches("Product demo", &[]));
        assert!(taken[0].1[1].matches("Sync", &["ana@acme.com".to_string()]));
    }
}
