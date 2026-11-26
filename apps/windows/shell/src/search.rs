// Spec: docs/specs/search.md
//! The Notes page's search and filters (R1, R2): the notes that match, newest first, each with its first snippet and
//! its place among the sidebar's results (R3), and everyone in the calls' people for the person filter.

use crate::collections;
use crate::notes::NotesState;
use delia_core::search::{self, Filter};
use delia_store::summary_file::SummaryFile;
use serde::{Deserialize, Serialize};
use std::collections::BTreeMap;
use std::sync::{Arc, LazyLock};
use tauri::State;

/// `search` of `shared/config/notes.json`.
#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct Config {
    search: Limits,
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct Limits {
    snippet_chars: usize,
    query_max_chars: usize,
}

static CONFIG: LazyLock<Config> = LazyLock::new(|| {
    serde_json::from_str(include_str!("../../../../shared/config/notes.json"))
        .expect("shared/config/notes.json is valid; a test parses it")
});

/// One note that matches, with the first line a word was found in, if any, and its rank in the sidebar (R3).
#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
pub struct Hit {
    id: String,
    rank: u8,
    snippet: Option<Snippet>,
}

#[derive(Serialize)]
pub struct Snippet {
    #[serde(rename = "in")]
    field: &'static str,
    text: String,
}

/// R1, R2: the notes that match the query and pass the filters, newest first. A note whose file cannot be read now is
/// left out, as the list leaves it (note R6).
// shortcut: reads every note's files on each search, fine for hundreds of calls; keep an index when that grows slow.
#[tauri::command]
pub async fn notes_search(
    state: State<'_, NotesState>,
    query: String,
    person: Option<String>,
    from: Option<String>,
    to: Option<String>,
) -> Result<Vec<Hit>, String> {
    if query.chars().count() > CONFIG.search.query_max_chars {
        return Ok(Vec::new());
    }
    let notes = Arc::clone(&state.notes);
    let filter = Filter { person, from, to };
    let data_dir = state.data_dir.clone();
    tauri::async_runtime::spawn_blocking(move || {
        let words = search::words(&query);
        // R3's rank, the only reader of the collections' names, is given to a hit a word found.
        let collections = if words.is_empty() {
            BTreeMap::new()
        } else {
            collections::names_by_note(&data_dir)
        };
        let store = notes.store();
        let mut hits = Vec::new();
        for header in notes.list().0 {
            let people = match store.read_meeting(&header.id) {
                Ok(Some(meeting)) => meeting.attendees,
                _ => Vec::new(),
            };
            if !search::passes(&header.start_local, &people, &filter) {
                continue;
            }
            if words.is_empty() {
                hits.push(Hit {
                    id: header.id,
                    rank: 2,
                    snippet: None,
                });
                continue;
            }
            let Some(note) = notes.get(&header.id) else {
                continue;
            };
            let summary = match store.read_summary(&header.id) {
                Ok(Some(SummaryFile {
                    summary: Some(summary),
                    ..
                })) => Some(summary.text),
                _ => None,
            };
            let fields = search::fields(&note, summary.as_deref());
            if let Some(found) = search::found(&fields, &words, CONFIG.search.snippet_chars, 1) {
                let collection = collections.get(&header.id).map(String::as_str);
                hits.push(Hit {
                    rank: search::rank(&note.title, &people, collection, &words),
                    id: header.id,
                    snippet: found
                        .into_iter()
                        .next()
                        .map(|(field, text)| Snippet { field, text }),
                });
            }
        }
        hits
    })
    .await
    .map_err(|e| e.to_string())
}

/// R2: everyone in the calls' people once, compared as the filter compares them, sorted by name.
#[tauri::command]
pub async fn notes_people(state: State<'_, NotesState>) -> Result<Vec<String>, String> {
    let notes = Arc::clone(&state.notes);
    tauri::async_runtime::spawn_blocking(move || {
        let store = notes.store();
        let mut people: Vec<(String, String)> = Vec::new();
        for header in notes.list().0 {
            if let Ok(Some(meeting)) = store.read_meeting(&header.id) {
                for name in meeting.attendees {
                    let name = name.trim().to_string();
                    let key = search::fold(&name);
                    if !name.is_empty() && !people.iter().any(|(k, _)| *k == key) {
                        people.push((key, name));
                    }
                }
            }
        }
        people.sort();
        people.into_iter().map(|(_, name)| name).collect()
    })
    .await
    .map_err(|e| e.to_string())
}

#[cfg(test)]
mod tests {
    use super::CONFIG;

    #[test]
    fn the_search_limits_are_read() {
        assert!(CONFIG.search.snippet_chars > 0 && CONFIG.search.query_max_chars > 0);
    }
}
