// Spec: docs/specs/recording.md
//! R45: whether a call is on: a recording runs or is starting, or, while detection is on, a listed meeting app holds
//! the microphone at its runner's last read (detection R1). One place decides it, from those reports alone, and tells
//! what waits for the call to end: the notes' runner, the automatic summaries and the downloads no click started.

use crate::notes::NotesState;
use crate::setup::Setup;
use std::sync::Mutex;
use std::sync::atomic::{AtomicBool, Ordering};
use tauri::{AppHandle, Manager};

/// Whether a call is on, as last told.
static ON: AtomicBool = AtomicBool::new(false);
/// Held while a change is looked at and told, so the state told last is the state now.
static TELL: Mutex<()> = Mutex::new(());

/// R45: whether a call is on, as last told: one read, cheap enough for a download's loop.
pub(crate) fn on() -> bool {
    ON.load(Ordering::SeqCst)
}

/// R45: one of the call's sources may have changed: the recorder reported, a start failed, or detection read the
/// microphone or ended. A call that started or ended is told once.
pub(crate) fn changed(app: &AppHandle) {
    let _tell = TELL.lock().unwrap();
    let notes = app.try_state::<NotesState>();
    let recording = notes
        .as_ref()
        .is_some_and(|state| state.notes.starting() || state.notes.status().recording.is_some());
    let on = recording || crate::detection::holds();
    if ON.swap(on, Ordering::SeqCst) == on {
        return;
    }
    if let Some(state) = notes {
        state.notes.set_call(on);
    }
    crate::summary_auto::call_changed(app, on);
    if !on {
        crate::local_download::call_ended(app);
        if let Some(setup) = app.try_state::<Setup>() {
            setup.call_ended(app);
        }
    }
}
