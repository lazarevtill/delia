// Spec: docs/specs/recording.md
//! R45: whether a call is on: a recording runs or is starting, or, while detection is on, an episode of a listed meeting
//! app that held the microphone for `sustainSeconds` is open (detection R2, R3). One place decides it, from those
//! reports alone, and tells what waits for the call to end, off the caller's path and in order: the notes' runner, the
//! automatic summaries and the downloads no click started.

use crate::notes::NotesState;
use crate::setup::Setup;
use delia_core::log::log;
use std::collections::VecDeque;
use std::sync::atomic::{AtomicBool, AtomicUsize, Ordering};
use std::sync::{Mutex, MutexGuard, PoisonError};
use tauri::{AppHandle, Manager};

/// Whether a call is on, and a recording in it, as last told.
static ON: AtomicBool = AtomicBool::new(false);
static RECORDING: AtomicBool = AtomicBool::new(false);
/// Held while a change is looked at and queued, so the state queued last is the state now.
static TELL: Mutex<()> = Mutex::new(());
/// The recordings starting, from the recorder's start until it returned.
static STARTING: AtomicUsize = AtomicUsize::new(0);
/// The changes still to tell, in order, and whether a thread tells them now.
static TOLD: Mutex<(VecDeque<(bool, bool)>, bool)> = Mutex::new((VecDeque::new(), false));

/// A lock that a panic elsewhere never makes refuse: what it guards stays valid at each step.
fn held<T>(lock: &Mutex<T>) -> MutexGuard<'_, T> {
    lock.lock().unwrap_or_else(PoisonError::into_inner)
}

/// R45: whether a call is on, as last told: one read, cheap enough for a download's loop.
pub(crate) fn on() -> bool {
    ON.load(Ordering::SeqCst)
}

/// R45: `start`, the recorder's start of a recording, is a call from its first moment, before its devices open; one
/// that failed, also by a panic, reports no recorder, so the call it began is looked at again once it returned.
pub(crate) fn starting<T>(app: &AppHandle, start: impl FnOnce() -> T) -> T {
    bracket(|| changed(app), start)
}

fn bracket<T>(look: impl Fn(), start: impl FnOnce() -> T) -> T {
    struct Returned<F: Fn()>(F);
    impl<F: Fn()> Drop for Returned<F> {
        fn drop(&mut self) {
            STARTING.fetch_sub(1, Ordering::SeqCst);
            (self.0)();
        }
    }
    STARTING.fetch_add(1, Ordering::SeqCst);
    look();
    let _returned = Returned(look);
    start()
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
/// stepped or ended. A call that started or ended, or a recording in it, is known at once and told once, off this
/// path, so Record never waits for what the call stops.
pub(crate) fn changed(app: &AppHandle) {
    let _tell = held(&TELL);
    let notes = app.try_state::<NotesState>();
    let recording = notes
        .as_ref()
        .is_some_and(|state| state.notes.status().recording.is_some());
    if let Some(told) = edge(recording, crate::detection::in_call()) {
        let app = app.clone();
        later(told, move |told| tell(&app, told));
    }
}

/// R45: what a call that started or ended, or a recording in it, tells, in this order.
fn tell(app: &AppHandle, (on, recording): (bool, bool)) {
    if let Some(state) = app.try_state::<NotesState>() {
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

/// `told` is told by `effects` on a thread of its own, after every change queued before it; a thread already telling
/// tells it too, so one thread at most runs, and only while changes wait.
fn later(told: (bool, bool), effects: impl Fn((bool, bool)) + Send + 'static) {
    let mut queue = held(&TOLD);
    queue.0.push_back(told);
    if queue.1 {
        return;
    }
    queue.1 = true;
    drop(queue);
    let started = std::thread::Builder::new()
        .name("delia-call".into())
        .spawn(move || drain(effects));
    if started.is_err() {
        held(&TOLD).1 = false;
        log("could not tell a call's change; the next one tells it", &[]);
    }
}

fn drain(effects: impl Fn((bool, bool))) {
    loop {
        let next = {
            let mut queue = held(&TOLD);
            match queue.0.pop_front() {
                Some(told) => told,
                None => {
                    queue.1 = false;
                    return;
                }
            }
        };
        // A panic in one effect leaves the changes after it told all the same.
        if std::panic::catch_unwind(std::panic::AssertUnwindSafe(|| effects(next))).is_err() {
            log("a call's change could not be told in full", &[]);
        }
    }
}

#[cfg(test)]
mod tests {
    use super::{TELL, bracket, edge, later, on};
    use std::cell::{Cell, RefCell};
    use std::panic::{AssertUnwindSafe, catch_unwind};
    use std::sync::{Arc, Mutex, mpsc};
    use std::time::Duration;

    // spec: recording R45
    #[test]
    fn a_start_that_panics_still_ends_the_call_it_began() {
        let _tell = TELL.lock().unwrap();
        let told = RefCell::new(Vec::new());
        let panicked = catch_unwind(AssertUnwindSafe(|| {
            bracket(
                || told.borrow_mut().extend(edge(false, false)),
                || panic!("the devices"),
            )
        }));
        assert!(panicked.is_err());
        assert_eq!(*told.borrow(), [(true, true), (false, false)]);
        assert!(!on());
    }

    // spec: recording R45
    #[test]
    fn what_a_call_tells_goes_off_the_callers_path_in_the_order_told() {
        let (sent, got) = mpsc::channel();
        let (release, held) = mpsc::channel::<()>();
        let held = Mutex::new(Some(held));
        let effects = Arc::new(move |told: (bool, bool)| {
            if let Some(held) = held.lock().unwrap().take() {
                held.recv().unwrap();
            }
            sent.send(told).unwrap();
        });
        let tell = |told| {
            let effects = Arc::clone(&effects);
            later(told, move |told| effects(told));
        };
        // The first effect waits, as killing the program on this PC does: the caller, as Record, does not.
        tell((true, true));
        tell((true, false));
        tell((false, false));
        assert!(got.try_recv().is_err());
        release.send(()).unwrap();
        let wait = Duration::from_secs(10);
        let order: Vec<_> = (0..3).map(|_| got.recv_timeout(wait).unwrap()).collect();
        assert_eq!(order, [(true, true), (true, false), (false, false)]);
        // An effect that panics leaves the change after it told all the same.
        let then = Arc::clone(&effects);
        later((true, false), move |told| {
            if told == (true, false) {
                panic!("an effect");
            }
            then(told);
        });
        tell((false, false));
        while got.recv_timeout(wait).unwrap() != (false, false) {}
    }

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
