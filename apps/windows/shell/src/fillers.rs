// Spec: docs/specs/fillers.md
//! Filler words (R1, R2): the list of `shared/config/fillers.json`, the Settings switch, and a note as the export
//! takes it while the switch is on.

use crate::notes::NotesState;
use crate::strings::s;
use delia_core::fillers::without_fillers;
use delia_core::note::Note;
use delia_store::settings::save_settings;
use serde::Deserialize;
use std::sync::LazyLock;
use tauri::{AppHandle, Emitter, State};

#[derive(Deserialize)]
struct Config {
    words: Vec<String>,
}

static CONFIG: LazyLock<Config> = LazyLock::new(|| {
    serde_json::from_str(include_str!("../../../../shared/config/fillers.json"))
        .expect("shared/config/fillers.json is valid; a test parses it")
});

/// R2: the note's lines without their filler words; a line left with no word goes.
pub(crate) fn tidy(note: &mut Note) {
    for line in &mut note.lines {
        line.text = without_fillers(&line.text, &CONFIG.words);
    }
    note.lines.retain(|line| !line.text.is_empty());
}

/// R2: whether transcripts are shown and exported without filler words, `hideFillers` in `settings.json`.
#[tauri::command(async)]
pub fn fillers_get(state: State<NotesState>) -> bool {
    state.settings.lock().unwrap().hide_fillers
}

/// R2: the Settings switch, saved before it is taken (recording R28); the window hears `fillers-changed`.
#[tauri::command(async)]
pub fn fillers_set(app: AppHandle, state: State<NotesState>, on: bool) -> Result<(), String> {
    let mut settings = state.settings.lock().unwrap();
    let mut changed = settings.clone();
    changed.hide_fillers = on;
    save_settings(&state.data_dir, &changed).map_err(|e| s::settings_error_save(&e.to_string()))?;
    *settings = changed;
    drop(settings);
    let _ = app.emit("fillers-changed", on);
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::{CONFIG, tidy};
    use delia_core::note::{Language, Line, Note, NoteStatus};

    // spec: fillers R2
    #[test]
    fn a_note_loses_its_fillers_and_a_line_of_nothing_else() {
        assert!(CONFIG.words.iter().all(|w| *w == w.to_lowercase()));
        // Words that are also units or words of their own are not on the list: "5 mm", "5 мм", "get 'em".
        assert!(
            !CONFIG
                .words
                .iter()
                .any(|w| ["mm", "мм", "em"].contains(&w.as_str()))
        );
        let line = |id: &str, text: &str| Line {
            id: id.into(),
            speaker: "me".into(),
            start_ms: 0,
            end_ms: 1,
            text: text.into(),
        };
        let mut note = Note {
            id: "1".into(),
            title: "Call".into(),
            start_ms: 0,
            end_ms: Some(1),
            start_local: "2026-11-17 09:00".into(),
            status: NoteStatus::Ready,
            language: Language::Auto,
            error: None,
            my_notes: String::new(),
            edited: false,
            sources: Vec::new(),
            speakers: Vec::new(),
            lines: vec![line("l1", "Um, we ship."), line("l2", "Uh...")],
        };
        tidy(&mut note);
        assert_eq!(note.lines, vec![line("l1", "We ship.")]);
    }
}
