// Spec: docs/specs/shortcuts.md
//! The global Record/Stop shortcut (shortcuts R2 to R6): `RegisterHotKey` on the tray's own window, which lives as
//! long as Delia, so it works with only the tray; its `WM_HOTKEY` reaches `pressed` through the tray's subclass. The
//! Settings commands change it, and the tray menu shows it while Windows gives it to Delia (R8).

use crate::notes::{self, NotesState};
use crate::strings::s;
use delia_core::log::log;
use delia_core::shortcut::Shortcut;
use delia_notes::ActionError;
use delia_store::settings::save_settings;
use serde::Serialize;
use std::sync::atomic::{AtomicU64, Ordering};
use std::sync::{Arc, Mutex};
use tauri::{AppHandle, Manager, State, Url};
#[cfg(windows)]
use windows_sys::Win32::Foundation::HWND;
#[cfg(windows)]
use windows_sys::Win32::UI::Input::KeyboardAndMouse::{
    MOD_ALT, MOD_CONTROL, MOD_NOREPEAT, MOD_SHIFT, RegisterHotKey, UnregisterHotKey,
};

/// The hotkey's id on the tray's window; an application's ids are 0 to 0xBFFF.
#[cfg(windows)]
pub const HOTKEY_ID: i32 = 1;

/// What holds the global combination: `RegisterHotKey` on the tray's window, or a test's fake.
pub trait Registrar {
    /// Registers `shortcut`; the OS error code when Windows refuses it, as when another program holds it.
    fn register(&mut self, shortcut: &Shortcut) -> Result<(), i32>;
    /// Releases what `register` took; nothing when it took nothing.
    fn unregister(&mut self);
    fn display(&self) -> Option<String> {
        None
    }
}

/// The global combination of `settings.json` and whether Windows gave it to Delia.
pub struct Global<R> {
    registrar: R,
    shortcut: Shortcut,
    registered: bool,
    /// The window whose Settings is recording a new combination, while the old one is released (R5).
    suspended_by: Option<u64>,
}

/// Why a new combination was refused (R6).
#[derive(Debug)]
pub enum Refusal {
    /// Windows refused it; the log has the OS error code.
    Taken,
    /// It could not be saved.
    Save(std::io::Error),
    /// It came from a window that is no longer open (R5).
    Gone,
}

/// What Settings shows: the combination, and whether it works now.
#[derive(Clone, Debug, PartialEq, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct View {
    combination: String,
    registered: bool,
}

impl<R: Registrar> Global<R> {
    /// R3: registers `shortcut` at once; when Windows refuses, Delia runs on without it.
    #[cfg(any(windows, test))]
    pub fn new(registrar: R, shortcut: Shortcut) -> Global<R> {
        let mut global = Global {
            registrar,
            shortcut,
            registered: false,
            suspended_by: None,
        };
        global.register();
        global
    }

    fn register(&mut self) {
        self.registered = match self.registrar.register(&self.shortcut) {
            Ok(()) => true,
            Err(code) => {
                log("the global shortcut is not registered", &[("os", &code)]);
                false
            }
        };
    }

    fn unregister(&mut self) {
        if self.registered {
            self.registrar.unregister();
            self.registered = false;
        }
    }

    /// R3: registers again a combination Windows refused, as the program holding it may have quit; never while
    /// Settings records a new one.
    pub fn retry(&mut self) {
        if !self.registered && self.suspended_by.is_none() {
            self.register();
        }
    }

    pub fn view(&self) -> View {
        View {
            combination: self
                .registrar
                .display()
                .unwrap_or_else(|| self.shortcut.text()),
            registered: self.registered,
        }
    }

    /// R5: releases the combination while the Settings of `window` records a new one, so its keys reach the page; only
    /// when `window` is the open one (`open`, 0 with none), as a window that is gone has no page to give it back.
    pub fn suspend(&mut self, window: u64, open: u64) {
        if window != 0 && window == open {
            self.unregister();
            self.suspended_by = Some(window);
        }
    }

    /// R5: registers the combination again once the Settings of `window` stops recording with nothing chosen, or
    /// `window` closed; another window's release stays.
    pub fn resume(&mut self, window: u64) {
        if self.suspended_by == Some(window) {
            self.suspended_by = None;
            self.register();
        }
    }

    /// R5, R6: `change` for a new combination from the Settings of `window`; refused when `window` is not the open one
    /// (`open`), as a window that is gone no longer records, and another window's recording keeps its release.
    pub fn change_from(
        &mut self,
        window: u64,
        open: u64,
        new: Shortcut,
        save: impl FnOnce(&Shortcut) -> std::io::Result<()>,
    ) -> Result<(), Refusal> {
        if window == 0 || window != open {
            return Err(Refusal::Gone);
        }
        self.change(new, save)
    }

    /// R6: a new combination is registered first, then saved, then taken; a refusal keeps the old one registered.
    pub fn change(
        &mut self,
        new: Shortcut,
        save: impl FnOnce(&Shortcut) -> std::io::Result<()>,
    ) -> Result<(), Refusal> {
        self.unregister();
        self.suspended_by = None; // the change ends a recording in Settings
        if let Err(code) = self.registrar.register(&new) {
            log(
                "the new global shortcut is not registered",
                &[("os", &code)],
            );
            self.register();
            return Err(Refusal::Taken);
        }
        if let Err(e) = save(&new) {
            self.registrar.unregister();
            self.register();
            return Err(Refusal::Save(e));
        }
        self.shortcut = new;
        self.registered = true;
        Ok(())
    }
}

/// R4: Stop while a recording runs, paused or not, else Record; the text to show when either fails.
fn record_or_stop(
    stop: impl FnOnce() -> Result<(), ActionError>,
    record: impl FnOnce() -> Result<String, String>,
) -> Result<(), String> {
    match stop() {
        Ok(()) => Ok(()),
        Err(ActionError::NotRecording) => record().map(drop),
        Err(e) => Err(notes::action_error(e)),
    }
}

/// R4: the note a window at `url` shows in Notes, which Record records into when it is a draft (note R14); none while
/// a narrow window shows the list alone (`list`, note R7).
fn shown_note(url: &Url) -> Option<String> {
    if url.fragment() != Some("notes") || url.query_pairs().any(|(name, _)| name == "list") {
        return None;
    }
    url.query_pairs()
        .find(|(name, _)| name == "note")
        .map(|(_, id)| id.into_owned())
}

/// `RegisterHotKey` on the tray's window. Windows takes a hotkey only from the thread that made its window, the
/// main thread, so each call runs there and waits for its answer: a caller holding a lock the main thread may wait
/// for must not call it from another thread.
#[cfg(windows)]
pub struct Windows {
    app: AppHandle,
    hwnd: isize,
}

/// Runs `run` on the main thread, at once when called there, and returns its answer; `None` once the app has
/// stopped running main-thread work.
#[cfg(windows)]
fn on_main<T: Send + 'static>(
    app: &AppHandle,
    run: impl FnOnce() -> T + Send + 'static,
) -> Option<T> {
    let (sent, answer) = std::sync::mpsc::sync_channel(1);
    app.run_on_main_thread(move || {
        let _ = sent.send(run());
    })
    .ok()?;
    answer.recv().ok()
}

#[cfg(windows)]
impl Registrar for Windows {
    fn register(&mut self, shortcut: &Shortcut) -> Result<(), i32> {
        let hwnd = self.hwnd;
        let mut modifiers = MOD_NOREPEAT; // a held combination's auto-repeat is not a second press (R3)
        for (held, flag) in [
            (shortcut.ctrl, MOD_CONTROL),
            (shortcut.alt, MOD_ALT),
            (shortcut.shift, MOD_SHIFT),
        ] {
            if held {
                modifiers |= flag;
            }
        }
        let key = shortcut.virtual_key();
        on_main(&self.app, move || {
            // SAFETY: the tray's window lives as long as the app, and this runs on the thread that made it.
            if unsafe { RegisterHotKey(hwnd as HWND, HOTKEY_ID, modifiers, key) } != 0 {
                Ok(())
            } else {
                Err(std::io::Error::last_os_error().raw_os_error().unwrap_or(0))
            }
        })
        .unwrap_or(Err(0))
    }

    fn unregister(&mut self) {
        let hwnd = self.hwnd;
        // SAFETY: as in `register`; a hotkey that is not registered makes it fail, which changes nothing.
        on_main(&self.app, move || unsafe {
            UnregisterHotKey(hwnd as HWND, HOTKEY_ID)
        });
    }
}

/// The app's global combination. Locked only off the main thread once the app runs, since its registrar waits for the
/// main thread.
/// The global combination, and the number of the open window (0 with none), which the page sends with its commands.
#[cfg(windows)]
type Native = Windows;
#[cfg(target_os = "linux")]
type Native = Linux;
pub struct Shortcuts(Mutex<Global<Native>>, AtomicU64);

/// R3: registers the combination of `settings.json` on the tray's window, at launch, whatever setup's state and
/// whether a window opens; the tray menu shows it when Windows gives it.
#[cfg(windows)]
pub fn open(app: &AppHandle) -> tauri::Result<()> {
    let tray = app
        .tray_by_id(crate::tray::TRAY_ID)
        .expect("the tray is made before the shortcut");
    let hwnd = tray.with_inner_tray_icon(|inner| inner.window_handle() as isize)?;
    let shortcut = app
        .state::<NotesState>()
        .settings
        .lock()
        .unwrap()
        .record_shortcut
        .clone();
    let global = Global::new(
        Windows {
            app: app.clone(),
            hwnd,
        },
        shortcut,
    );
    show(app, &global.view());
    app.manage(Shortcuts(Mutex::new(global), AtomicU64::new(0)));
    Ok(())
}

/// The tray menu shows the combination while it works (R8).
fn show(app: &AppHandle, view: &View) {
    crate::tray::shortcut(app, view.registered.then(|| view.combination.clone()));
}

/// R4: the combination was pressed: Stop, or Record into the draft the window shows in Notes, else into a new note.
/// Called on the main thread by the tray window's `WM_HOTKEY`; the work runs off it, as the tray's commands do.
pub fn pressed(app: &AppHandle) {
    let into = app
        .get_webview_window("main")
        .and_then(|window| window.url().ok())
        .and_then(|url| shown_note(&url));
    let state = app.state::<NotesState>();
    let notes = Arc::clone(&state.notes);
    let handle = app.clone();
    tauri::async_runtime::spawn_blocking(move || {
        let outcome = record_or_stop(
            || notes.stop(),
            || notes::record(&handle, into.as_deref(), None, None),
        );
        if let Err(text) = outcome {
            crate::error_dialog(&text);
        }
    });
}

/// R5: window `number` is made, so its Settings can record a new combination.
pub fn window_made(app: &AppHandle, number: u64) {
    if let Some(state) = app.try_state::<Shortcuts>() {
        state.1.store(number, Ordering::SeqCst);
    }
}

/// R5: the window is gone, maybe while Settings was recording a new combination: the old one works again. Off the
/// main thread, which must not wait for the lock.
pub fn window_gone(app: &AppHandle, number: u64) {
    // At once, on the main thread: a release still on its way from the closed page then finds its window gone.
    if let Some(state) = app.try_state::<Shortcuts>() {
        let _ = state
            .1
            .compare_exchange(number, 0, Ordering::SeqCst, Ordering::SeqCst);
    }
    let app = app.clone();
    tauri::async_runtime::spawn_blocking(move || {
        if let Some(state) = app.try_state::<Shortcuts>() {
            let view = {
                let mut global = state.0.lock().unwrap();
                global.resume(number);
                global.view()
            };
            show(&app, &view);
        }
    });
}

/// R3: the combination and whether it works, registered again first when Windows refused it.
#[tauri::command(async)]
pub fn shortcut_get(app: AppHandle, state: State<Shortcuts>) -> View {
    let view = {
        let mut global = state.0.lock().unwrap();
        global.retry();
        global.view()
    };
    show(&app, &view);
    view
}

/// R5: the Settings of window `window` starts (`on`) or stops recording a new combination; the old one is released
/// meanwhile.
#[tauri::command(async)]
pub fn shortcut_capture(app: AppHandle, state: State<Shortcuts>, on: bool, window: u64) -> View {
    let view = {
        let mut global = state.0.lock().unwrap();
        if on {
            global.suspend(window, state.1.load(Ordering::SeqCst));
        } else {
            global.resume(window);
        }
        global.view()
    };
    show(&app, &view);
    view
}

/// R6: takes a new combination once Windows gave it and it is saved; refused with the reason otherwise.
#[tauri::command(async)]
pub fn shortcut_set(
    app: AppHandle,
    state: State<Shortcuts>,
    notes: State<NotesState>,
    combination: String,
    window: u64,
) -> Result<View, String> {
    let shortcut =
        Shortcut::parse(&combination).ok_or_else(|| s::error_unexpected(&combination))?;
    let (outcome, view) = {
        let mut global = state.0.lock().unwrap();
        let open = state.1.load(Ordering::SeqCst);
        let outcome = global.change_from(window, open, shortcut, |new| {
            // Saved before it is taken, as every setting is (recording R28).
            let mut settings = notes.settings.lock().unwrap();
            let mut changed = settings.clone();
            changed.record_shortcut = new.clone();
            save_settings(&notes.data_dir, &changed)?;
            *settings = changed;
            Ok(())
        });
        (outcome, global.view())
    };
    show(&app, &view);
    match outcome {
        Ok(()) => Ok(view),
        Err(Refusal::Taken) => Err(s::settings_shortcut_taken(&combination)),
        Err(Refusal::Save(e)) => Err(s::settings_error_save(&e.to_string())),
        // Its page is gone, so no one reads the answer.
        Err(Refusal::Gone) => Err(s::error_unexpected("the window is gone")),
    }
}

#[cfg(target_os = "linux")]
pub struct Linux {
    app: AppHandle,
    session: Option<ashpd::desktop::Session<ashpd::desktop::global_shortcuts::GlobalShortcuts>>,
    worker: Option<tauri::async_runtime::JoinHandle<()>>,
    description: Option<String>,
}

#[cfg(target_os = "linux")]
impl Registrar for Linux {
    fn register(&mut self, shortcut: &Shortcut) -> Result<(), i32> {
        use ashpd::desktop::global_shortcuts::{GlobalShortcuts, NewShortcut};
        use futures_util::StreamExt;
        let trigger = shortcut.text().to_uppercase();
        let (portal, session, mut events, description) = zbus::block_on(async {
            let portal = GlobalShortcuts::new().await?;
            let session = portal.create_session(Default::default()).await?;
            let events = portal.receive_activated().await?;
            let bound = portal
                .bind_shortcuts(
                    &session,
                    &[NewShortcut::new("record", s::record_start())
                        .preferred_trigger(trigger.as_str())],
                    None,
                    Default::default(),
                )
                .await?
                .response()?;
            let description = bound
                .shortcuts()
                .iter()
                .find(|s| s.id() == "record")
                .map(|s| s.trigger_description().to_owned())
                .ok_or(ashpd::Error::NoResponse)?;
            Ok::<_, ashpd::Error>((portal, session, events, description))
        })
        .map_err(|_| -1)?;
        self.description = Some(description);
        let app = self.app.clone();
        self.worker = Some(tauri::async_runtime::spawn(async move {
            let _portal = portal;
            while let Some(event) = events.next().await {
                if event.shortcut_id() == "record" {
                    let handle = app.clone();
                    let _ = app.run_on_main_thread(move || pressed(&handle));
                }
            }
        }));
        self.session = Some(session);
        Ok(())
    }
    fn unregister(&mut self) {
        if let Some(worker) = self.worker.take() {
            worker.abort();
        }
        if let Some(session) = self.session.take() {
            let _ = zbus::block_on(session.close());
        }
        self.description = None;
    }
    fn display(&self) -> Option<String> {
        self.description.clone()
    }
}

#[cfg(target_os = "linux")]
impl Drop for Linux {
    fn drop(&mut self) {
        self.unregister();
    }
}

#[cfg(target_os = "linux")]
pub fn open(app: &AppHandle) -> tauri::Result<()> {
    let shortcut = app
        .state::<NotesState>()
        .settings
        .lock()
        .unwrap()
        .record_shortcut
        .clone();
    // Install state before requesting a portal permission; the main window keeps responding
    // while the desktop shows its own shortcut chooser. Unsupported portals leave it unbound.
    app.manage(Shortcuts(
        Mutex::new(Global {
            registrar: Linux {
                app: app.clone(),
                session: None,
                worker: None,
                description: None,
            },
            shortcut,
            registered: false,
            suspended_by: None,
        }),
        AtomicU64::new(0),
    ));
    let app = app.clone();
    tauri::async_runtime::spawn_blocking(move || {
        let state = app.state::<Shortcuts>();
        let mut global = state.0.lock().unwrap();
        global.retry();
        show(&app, &global.view());
    });
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::{Global, Refusal, Registrar, View, record_or_stop, shown_note};
    use delia_core::shortcut::Shortcut;
    use delia_notes::ActionError;
    use std::cell::Cell;
    use tauri::Url;

    /// A registrar where other programs hold some combinations, and that records what Delia holds.
    #[derive(Default)]
    struct Fake {
        others: Vec<String>,
        mine: Option<String>,
        registers: usize,
    }

    impl Registrar for Fake {
        fn register(&mut self, shortcut: &Shortcut) -> Result<(), i32> {
            self.registers += 1;
            let text = shortcut.text();
            if self.others.contains(&text) || self.mine.is_some() {
                return Err(1409); // ERROR_HOTKEY_ALREADY_REGISTERED
            }
            self.mine = Some(text);
            Ok(())
        }

        fn unregister(&mut self) {
            self.mine = None;
        }
    }

    fn shortcut(text: &str) -> Shortcut {
        Shortcut::parse(text).unwrap()
    }

    fn view(combination: &str, registered: bool) -> View {
        View {
            combination: combination.into(),
            registered,
        }
    }

    const DEFAULT: &str = "Ctrl+Alt+Shift+R";

    // spec: shortcuts R3
    #[test]
    fn a_combination_another_program_holds_leaves_delia_running_without_it_until_it_is_free() {
        let fake = Fake {
            others: vec![DEFAULT.into()],
            ..Fake::default()
        };
        let mut global = Global::new(fake, shortcut(DEFAULT));
        assert_eq!(global.view(), view(DEFAULT, false));
        assert_eq!(global.registrar.mine, None);
        global.retry();
        assert_eq!(global.view(), view(DEFAULT, false), "still held");
        global.registrar.others.clear();
        global.retry();
        assert_eq!(global.view(), view(DEFAULT, true), "Settings shown again");
        assert_eq!(global.registrar.mine.as_deref(), Some(DEFAULT));
        let registers = global.registrar.registers;
        global.retry();
        assert_eq!(
            global.registrar.registers, registers,
            "a working one is left alone"
        );
    }

    // spec: shortcuts R3
    #[test]
    fn a_free_combination_is_registered_at_launch() {
        let global = Global::new(Fake::default(), shortcut(DEFAULT));
        assert_eq!(global.view(), view(DEFAULT, true));
        assert_eq!(global.registrar.mine.as_deref(), Some(DEFAULT));
    }

    // spec: shortcuts R5. Each window has its number: a release from a window that is gone, even when another window
    // was made since, changes nothing, as nothing could give the combination back.
    #[test]
    fn a_release_from_a_window_that_is_gone_changes_nothing() {
        let mut global = Global::new(Fake::default(), shortcut("Ctrl+Alt+Shift+R"));
        global.suspend(1, 0); // window 1 closed, none open
        assert_eq!(global.view(), view("Ctrl+Alt+Shift+R", true));
        global.suspend(1, 2); // window 2 made since
        assert_eq!(global.view(), view("Ctrl+Alt+Shift+R", true));
        assert_eq!(global.registrar.mine.as_deref(), Some("Ctrl+Alt+Shift+R"));
        global.suspend(2, 2);
        assert_eq!(
            global.view(),
            view("Ctrl+Alt+Shift+R", false),
            "the open window's release"
        );
    }

    // spec: shortcuts R5 R6. A new combination from a window that is gone changes nothing: the next window's recording
    // keeps the old combination released.
    #[test]
    fn a_change_from_a_window_that_is_gone_changes_nothing() {
        let mut global = Global::new(Fake::default(), shortcut("Ctrl+Alt+Shift+R"));
        global.suspend(2, 2); // window 2 records
        let outcome = global.change_from(1, 2, shortcut("Ctrl+Alt+K"), |_| panic!("not saved"));
        assert!(matches!(outcome, Err(Refusal::Gone)), "{outcome:?}");
        assert_eq!(
            global.view(),
            view("Ctrl+Alt+Shift+R", false),
            "still released for window 2"
        );
        global
            .change_from(2, 2, shortcut("Ctrl+Alt+K"), |_| Ok(()))
            .unwrap();
        assert_eq!(global.view(), view("Ctrl+Alt+K", true));
    }

    // spec: shortcuts R5. A window's return, or its close, gives back only its own release: a closed window's late
    // cleanup never gives the combination back under the next window's recording.
    #[test]
    fn only_the_window_that_released_the_combination_gives_it_back() {
        let mut global = Global::new(Fake::default(), shortcut("Ctrl+Alt+Shift+R"));
        global.suspend(2, 2);
        global.resume(1); // window 1's late cleanup
        assert_eq!(
            global.view(),
            view("Ctrl+Alt+Shift+R", false),
            "still released for window 2"
        );
        global.retry();
        assert_eq!(
            global.view(),
            view("Ctrl+Alt+Shift+R", false),
            "never registered under a recording"
        );
        global.resume(2);
        assert_eq!(global.view(), view("Ctrl+Alt+Shift+R", true));
    }

    // spec: shortcuts R5
    #[test]
    fn recording_a_new_combination_releases_the_old_one_until_it_ends() {
        let mut global = Global::new(Fake::default(), shortcut(DEFAULT));
        global.suspend(1, 1);
        assert_eq!(global.registrar.mine, None, "its keys reach the page");
        assert_eq!(global.view(), view(DEFAULT, false));
        global.retry();
        assert_eq!(
            global.registrar.mine, None,
            "Settings shown while it records"
        );
        global.resume(1);
        assert_eq!(global.registrar.mine.as_deref(), Some(DEFAULT));
        assert_eq!(global.view(), view(DEFAULT, true));
        let registers = global.registrar.registers;
        global.resume(1);
        assert_eq!(
            global.registrar.registers, registers,
            "a second end changes nothing"
        );
    }

    // spec: shortcuts R6
    #[test]
    fn a_free_combination_is_registered_then_saved_then_taken() {
        let mut global = Global::new(Fake::default(), shortcut(DEFAULT));
        global.suspend(1, 1);
        let saved = Cell::new(None);
        global
            .change(shortcut("Ctrl+Shift+F5"), |new| {
                saved.set(Some(new.text()));
                Ok(())
            })
            .unwrap();
        assert_eq!(saved.take().as_deref(), Some("Ctrl+Shift+F5"));
        assert_eq!(global.registrar.mine.as_deref(), Some("Ctrl+Shift+F5"));
        assert_eq!(global.view(), view("Ctrl+Shift+F5", true));
        global.resume(1);
        assert_eq!(
            global.registrar.mine.as_deref(),
            Some("Ctrl+Shift+F5"),
            "the change ended the recording"
        );
    }

    // spec: shortcuts R6
    #[test]
    fn a_combination_another_program_holds_is_refused_unsaved_and_the_old_one_works_again() {
        let fake = Fake {
            others: vec!["Ctrl+Alt+K".into()],
            ..Fake::default()
        };
        let mut global = Global::new(fake, shortcut(DEFAULT));
        global.suspend(1, 1);
        let outcome = global.change(shortcut("Ctrl+Alt+K"), |_| {
            panic!("a refused combination is not saved")
        });
        assert!(matches!(outcome, Err(Refusal::Taken)), "{outcome:?}");
        assert_eq!(global.registrar.mine.as_deref(), Some(DEFAULT));
        assert_eq!(global.view(), view(DEFAULT, true));
    }

    // spec: shortcuts R6
    #[test]
    fn a_combination_that_cannot_be_saved_is_released_and_the_old_one_works_again() {
        let mut global = Global::new(Fake::default(), shortcut(DEFAULT));
        let outcome = global.change(shortcut("Ctrl+Alt+K"), |_| {
            Err(std::io::Error::other("disk full"))
        });
        assert!(matches!(outcome, Err(Refusal::Save(_))), "{outcome:?}");
        assert_eq!(global.registrar.mine.as_deref(), Some(DEFAULT));
        assert_eq!(global.view(), view(DEFAULT, true));
    }

    // spec: shortcuts R3 R6. The combination of launch was held by another program: a free new one replaces it.
    #[test]
    fn a_new_combination_replaces_one_windows_refused() {
        let fake = Fake {
            others: vec![DEFAULT.into()],
            ..Fake::default()
        };
        let mut global = Global::new(fake, shortcut(DEFAULT));
        global.change(shortcut("Ctrl+Alt+K"), |_| Ok(())).unwrap();
        assert_eq!(global.view(), view("Ctrl+Alt+K", true));
        let outcome = global.change(shortcut(DEFAULT), |_| panic!("not saved"));
        assert!(matches!(outcome, Err(Refusal::Taken)));
        assert_eq!(global.view(), view("Ctrl+Alt+K", true));
    }

    // spec: shortcuts R4
    #[test]
    fn the_combination_stops_a_recording_and_otherwise_records() {
        let recorded = Cell::new(false);
        let record = || {
            recorded.set(true);
            Ok("1762070400000".to_string())
        };
        assert_eq!(record_or_stop(|| Ok(()), record), Ok(()));
        assert!(!recorded.get(), "a recording, paused or not, is stopped");
        assert_eq!(
            record_or_stop(|| Err(ActionError::NotRecording), record),
            Ok(())
        );
        assert!(recorded.get(), "no recording: Record");
        assert_eq!(
            record_or_stop(|| Err(ActionError::NotRecording), || Err("no audio".into())),
            Err("no audio".into()),
            "a Record that fails says why"
        );
    }

    // spec: shortcuts R4
    // spec: note R14
    #[test]
    fn record_goes_into_the_note_the_window_shows_in_notes() {
        let url = |text: &str| Url::parse(text).unwrap();
        assert_eq!(
            shown_note(&url(
                "http://tauri.localhost/index.html?note=1762419600000#notes"
            ))
            .as_deref(),
            Some("1762419600000")
        );
        // Home and Settings keep the last note in the query, and show no note.
        assert_eq!(
            shown_note(&url("http://tauri.localhost/index.html?note=1762419600000")),
            None
        );
        // spec: note R7. A narrow window showing the list alone shows no note.
        assert_eq!(
            shown_note(&url(
                "http://tauri.localhost/index.html?note=1762419600000&list=1#notes"
            )),
            None
        );
        assert_eq!(
            shown_note(&url(
                "http://tauri.localhost/index.html?note=1762419600000#settings"
            )),
            None
        );
        assert_eq!(
            shown_note(&url("http://tauri.localhost/index.html#notes")),
            None
        );
        assert_eq!(shown_note(&url("http://tauri.localhost/")), None);
    }
}
