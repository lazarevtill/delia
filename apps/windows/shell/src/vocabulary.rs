// Spec: docs/specs/vocabulary.md
//! The user's vocabulary (R1, R3): Settings' commands, saved before it is taken, and handed to the notes, whose runs
//! write each note's lines by it.

use crate::notes::NotesState;
use crate::strings::s;
use delia_store::summary_file::Loaded;
use delia_store::vocabulary_file::{
    Entry, Limits, VocabularyError, checked, load_vocabulary, save_vocabulary,
};
use serde::Serialize;
use std::sync::{LazyLock, Mutex};
use tauri::State;

static LIMITS: LazyLock<Limits> = LazyLock::new(|| {
    serde_json::from_str(include_str!("../../../../shared/config/vocabulary.json"))
        .expect("shared/config/vocabulary.json is valid; a test parses it")
});

/// R1: one save at a time.
static LOCK: Mutex<()> = Mutex::new(());

/// R1: what Settings shows: the entries, and whether a newer Delia wrote them.
#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
pub struct VocabularyView {
    entries: Vec<Entry>,
    newer: bool,
}

fn pairs(entries: &[Entry]) -> Vec<(String, String)> {
    entries
        .iter()
        .map(|e| (e.heard.clone(), e.written.clone()))
        .collect()
}

#[tauri::command(async)]
pub fn vocabulary_get(state: State<NotesState>) -> Result<VocabularyView, String> {
    Ok(
        match load_vocabulary(&state.data_dir, *LIMITS)
            .map_err(|e| s::vocabulary_error_save(&e.to_string()))?
        {
            Loaded::File(entries) => VocabularyView {
                entries,
                newer: false,
            },
            Loaded::None => VocabularyView {
                entries: Vec::new(),
                newer: false,
            },
            Loaded::Newer => VocabularyView {
                entries: Vec::new(),
                newer: true,
            },
        },
    )
}

/// R1, R3: saves the entries as `checked` leaves them, then every run saving a note ready takes them.
#[tauri::command(async)]
pub fn vocabulary_set(state: State<NotesState>, entries: Vec<Entry>) -> Result<(), String> {
    let _held = LOCK.lock().unwrap();
    let kept = checked(&entries, *LIMITS).map_err(|e| match e {
        VocabularyError::Blank => s::vocabulary_error_blank(),
        VocabularyError::Long => s::vocabulary_error_long(&LIMITS.max_chars.to_string()),
        VocabularyError::Twice => s::vocabulary_error_twice(),
        VocabularyError::Full => s::vocabulary_error_full(&LIMITS.max_entries.to_string()),
    })?;
    save_vocabulary(&state.data_dir, &kept, *LIMITS)
        .map_err(|e| s::vocabulary_error_save(&e.to_string()))?;
    state.notes.set_vocabulary(pairs(&kept));
    Ok(())
}

/// R3: the vocabulary the notes open with at launch, before their first run; none when there is none, or one this
/// version cannot read.
pub(crate) fn saved(data_dir: &delia_store::DataDir) -> Vec<(String, String)> {
    match load_vocabulary(data_dir, *LIMITS) {
        Ok(Loaded::File(entries)) => pairs(&entries),
        _ => Vec::new(),
    }
}

#[cfg(test)]
mod tests {
    use super::LIMITS;

    #[test]
    fn the_vocabulary_config_is_read() {
        assert!(LIMITS.max_entries > 0 && LIMITS.max_chars > 0);
    }
}
