// Spec: docs/specs/recording.md
//! R41: the microphone the user chooses, Automatic or one of the microphones Windows lists now, and whether the
//! computer's sound is recorded, saved in `settings.json` before the recorder takes them.

use crate::notes::NotesState;
use crate::strings::s;
use delia_audio::Microphone;
use delia_store::settings::{ChosenMicrophone, Settings, save_settings};
use serde::Serialize;
use std::sync::Mutex;
use tauri::State;

/// The answer of `microphone_get`: the choice and what the user may choose now. The list is read when asked; nothing
/// watches it meanwhile.
#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
pub struct MicrophoneView {
    /// The choice saved; none is Automatic.
    chosen: Option<ChosenMicrophone>,
    /// The name of what Automatic records now, the default of R15.
    automatic: Option<String>,
    /// The microphones Windows lists now, by name.
    choices: Vec<ChosenMicrophone>,
}

fn view(microphone: Microphone) -> ChosenMicrophone {
    ChosenMicrophone {
        uid: microphone.uid,
        name: microphone.name,
    }
}

/// The recorder's choice: the saved one, none for Automatic.
fn taken(chosen: Option<&ChosenMicrophone>) -> Option<Microphone> {
    chosen.map(|chosen| Microphone {
        uid: chosen.uid.clone(),
        name: chosen.name.clone(),
    })
}

/// At launch, before anything opens a device: the choices saved (R41); the setup test opens the microphone chosen
/// (setup R16).
pub(crate) fn start(settings: &Settings) {
    delia_audio::choose_microphone(taken(settings.microphone.as_ref()));
    delia_audio::record_call_sound(settings.record_call_sound);
}

#[tauri::command(async)]
pub fn microphone_get(state: State<NotesState>) -> MicrophoneView {
    let chosen = state.settings.lock().unwrap().microphone.clone();
    MicrophoneView {
        chosen,
        automatic: delia_audio::automatic_microphone().map(|microphone| microphone.name),
        choices: delia_audio::microphones().into_iter().map(view).collect(),
    }
}

/// R41: saved before it is taken (R28); a choice that cannot be saved changes nothing. A recording takes it at its
/// next check, a paused one at Resume.
#[tauri::command(async)]
pub fn microphone_set(
    state: State<NotesState>,
    chosen: Option<ChosenMicrophone>,
) -> Result<(), String> {
    let mut settings = state.settings.lock().unwrap();
    let mut changed = settings.clone();
    changed.microphone = chosen;
    save_settings(&state.data_dir, &changed).map_err(|e| s::settings_error_save(&e.to_string()))?;
    delia_audio::choose_microphone(taken(changed.microphone.as_ref()));
    *settings = changed;
    Ok(())
}

/// R41: "Also record the call's sound", `recordCallSound` in `settings.json`.
#[tauri::command(async)]
pub fn call_sound_get(state: State<NotesState>) -> bool {
    state.settings.lock().unwrap().record_call_sound
}

/// R41: the switch, saved before it is taken (R28); a recording closes or opens the computer's sound at its next check.
#[tauri::command(async)]
pub fn call_sound_set(state: State<NotesState>, on: bool) -> Result<(), String> {
    let mut settings = state.settings.lock().unwrap();
    let mut changed = settings.clone();
    changed.record_call_sound = on;
    save_settings(&state.data_dir, &changed).map_err(|e| s::settings_error_save(&e.to_string()))?;
    delia_audio::record_call_sound(on);
    *settings = changed;
    Ok(())
}

/// R41: the notes whose recording showed the headphones tip this run; a recording does not outlive the run.
static TIPPED: Mutex<Vec<String>> = Mutex::new(Vec::new());

/// R41: whether the recording card of `note` shows the headphones tip now: once per note, the first time its card asks
/// while the tip is due and was never closed.
#[tauri::command(async)]
pub fn tip_headphones(state: State<NotesState>, note: String) -> bool {
    if state.settings.lock().unwrap().tip_headphones_dismissed {
        return false;
    }
    let mut tipped = TIPPED.lock().unwrap();
    if tipped.contains(&note) || !delia_audio::headphones_tip_due() {
        return false;
    }
    tipped.push(note);
    true
}

/// R41: the tip's close button hides it for good, saved first (R28).
#[tauri::command(async)]
pub fn tip_headphones_hide(state: State<NotesState>) -> Result<(), String> {
    let mut settings = state.settings.lock().unwrap();
    let mut changed = settings.clone();
    changed.tip_headphones_dismissed = true;
    save_settings(&state.data_dir, &changed).map_err(|e| s::settings_error_save(&e.to_string()))?;
    *settings = changed;
    Ok(())
}
