// Spec: docs/specs/recording.md
//! R45: whether a call is on: a recording runs or is starting, or, while detection is on, a listed meeting app holds
//! the microphone at its runner's last read (detection R1). One place decides it, from those reports alone, and tells
//! what waits for the call to end: the notes' runner, the automatic summaries and the downloads no click started.

use crate::notes::NotesState;
use crate::setup::Setup;
use std::sync::Mutex;
use std::sync::atomic::{AtomicBool, AtomicUsize, Ordering};
use tauri::{AppHandle, Manager};

/// Whether a call is on, as last told.
static ON: AtomicBool = AtomicBool::new(false);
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

/// R45: the call now, from a recording that runs, one starting and detection's read; the state to tell when it
/// started or ended since it was last told.
fn edge(recording: bool, holds: bool) -> Option<bool> {
    let on = recording || holds || STARTING.load(Ordering::SeqCst) > 0;
    (ON.swap(on, Ordering::SeqCst) != on).then_some(on)
}

/// R45: one of the call's sources may have changed: the recorder reported, a start began or returned, or detection
/// read the microphone or ended. A call that started or ended is told once.
pub(crate) fn changed(app: &AppHandle) {
    let _tell = TELL.lock().unwrap();
    let notes = app.try_state::<NotesState>();
    let recording = notes
        .as_ref()
        .is_some_and(|state| state.notes.status().recording.is_some());
    let Some(on) = edge(recording, crate::detection::holds()) else {
        return;
    };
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

#[cfg(test)]
mod tests {
    use super::{TELL, bracket, edge, on};
    use std::cell::{Cell, RefCell};

    // spec: recording R45 summary R24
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
            [true, false],
            "told as the start began and as it failed"
        );
        // A start that succeeds: the recorder's report keeps the call on until the recording ends.
        let (told, recording) = (RefCell::new(Vec::new()), Cell::new(false));
        bracket(
            || told.borrow_mut().extend(edge(recording.get(), false)),
            || recording.set(true),
        );
        assert_eq!(*told.borrow(), [true]);
        assert_eq!(edge(true, true), None, "a meeting app too: still one call");
        assert_eq!(edge(false, true), None);
        assert_eq!(edge(false, false), Some(false));
        assert_eq!(edge(false, false), None, "told once");
    }
}
