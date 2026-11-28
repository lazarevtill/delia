// Spec: docs/specs/recording.md
//! R41: the microphone the user chooses, Automatic or one of the microphones Windows lists now, saved in
//! `settings.json` before the recorder takes it.

use crate::notes::NotesState;
use crate::strings::s;
use delia_audio::Microphone;
use delia_store::settings::{ChosenMicrophone, Settings, save_settings};
use serde::Serialize;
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

/// At launch, before anything opens a microphone: the choice saved (R41), which the setup test opens too (setup R16).
pub(crate) fn start(settings: &Settings) {
    delia_audio::choose_microphone(taken(settings.microphone.as_ref()));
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
