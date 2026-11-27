// Spec: docs/specs/recording.md
//! R45: whether a call is on: a recording runs or is starting, or, while detection is on, a listed meeting app holds
//! the microphone at its runner's last read (detection R1). One place decides it, from those reports alone, and tells
//! what waits for the call to end: the notes' runner, the automatic summaries and the downloads no click started.

use crate::notes::NotesState;
use crate::setup::Setup;
use std::sync::Mutex;
use std::sync::atomic::{AtomicBool, AtomicUsize, Ordering};
use tauri::{AppHandle, Manager};

/// Whether a call is on, and a recording in it, as last told.
static ON: AtomicBool = AtomicBool::new(false);
static RECORDING: AtomicBool = AtomicBool::new(false);
/// Held while a change is looked at and told, so the state told last is the state now.
static TELL: Mutex<()> = Mutex::new(());
/// The recordings starting, from the recorder's start until it returned.
static STARTING: AtomicUsize = AtomicUsize::new(0);

/// R45: whether a call is on, as last told: one read, cheap enough for a download's loop.
pub(crate) fn on() -> bool {
    ON.load(Ordering::SeqCst)
}

/// R45: `start`, the recorder's start of a recording, is a call from its first moment, before its devices open; one
/// that failed reports no recorder, so the call it began is looked at again once it returned.
pub(crate) fn starting<T>(app: &AppHandle, start: impl FnOnce() -> T) -> T {
    bracket(|| changed(app), start)
}

fn bracket<T>(look: impl Fn(), start: impl FnOnce() -> T) -> T {
    STARTING.fetch_add(1, Ordering::SeqCst);
    look();
    let started = start();
    STARTING.fetch_sub(1, Ordering::SeqCst);
    look();
    started
}

/// R45: the call now, from a recording that runs, one starting and an episode detection sees (`detected`); whether it
/// is on, and a recording in it, to tell when either changed since it was last told.
fn edge(recording: bool, detected: bool) -> Option<(bool, bool)> {
    let recording = recording || STARTING.load(Ordering::SeqCst) > 0;
    let on = recording || detected;
    let was = (
        ON.swap(on, Ordering::SeqCst),
        RECORDING.swap(recording, Ordering::SeqCst),
    );
    (was != (on, recording)).then_some((on, recording))
}

/// R45: one of the call's sources may have changed: the recorder reported, a start began or returned, or detection
/// stepped or ended. A call that started or ended, or a recording in it, is told once.
pub(crate) fn changed(app: &AppHandle) {
    let _tell = TELL.lock().unwrap();
    let notes = app.try_state::<NotesState>();
    let recording = notes
        .as_ref()
        .is_some_and(|state| state.notes.status().recording.is_some());
    let Some((on, recording)) = edge(recording, crate::detection::in_call()) else {
        return;
    };
    if let Some(state) = notes {
        state.notes.set_call(on);
    }
    crate::summary_auto::call_changed(app, on, recording);
    if on {
        crate::local_download::call_started();
        if let Some(setup) = app.try_state::<Setup>() {
            setup.call_started();
        }
    } else {
        crate::local_download::call_ended(app);
        if let Some(setup) = app.try_state::<Setup>() {
            setup.call_ended(app);
        }
    }
}

#[cfg(test)]
mod tests {
    use super::{TELL, bracket, edge, on};
    use std::cell::{Cell, RefCell};

    // spec: recording R45 summary R24 R28
    #[test]
    fn a_start_is_a_call_from_its_first_moment_and_one_that_fails_ends_it_with_no_report() {
        let _tell = TELL.lock().unwrap();
        let told = RefCell::new(Vec::new());
        let failed = bracket(
            || told.borrow_mut().extend(edge(false, false)),
            || {
                assert!(on(), "a call while the devices open");
                Err::<(), _>("no device")
            },
        );
        assert!(failed.is_err());
        assert_eq!(
            *told.borrow(),
            [(true, true), (false, false)],
            "told as the start began and as it failed"
        );
        // A meeting app's call, then a recording in it: the recording's start is told too, as it ends the program on
        // this PC (summary R28).
        assert_eq!(edge(false, true), Some((true, false)));
        let (told, recording) = (RefCell::new(Vec::new()), Cell::new(false));
        bracket(
            || told.borrow_mut().extend(edge(recording.get(), true)),
            || recording.set(true),
        );
        assert_eq!(*told.borrow(), [(true, true)]);
        assert_eq!(edge(true, false), None, "the app let go: still one call");
        assert_eq!(
            edge(false, true),
            Some((true, false)),
            "the recording ended"
        );
        assert_eq!(edge(false, false), Some((false, false)));
        assert_eq!(edge(false, false), None, "told once");
    }
}
