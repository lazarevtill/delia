// Spec: docs/specs/recording.md
//! The ready notification (R44): a Windows notification when a run saves a note ready, while `readyNotification` is
//! on and nothing records, whose click opens the note; and its Settings switch. With the pill off, a recording that
//! stopped by itself says so in one too (note R25).

use crate::notes::NotesState;
use crate::strings::s;
use delia_core::log::log;
use delia_store::settings::save_settings;
#[cfg(windows)]
use std::sync::Mutex;
use tauri::{AppHandle, Manager, State};
#[cfg(windows)]
use windows::Data::Xml::Dom::XmlDocument;
#[cfg(windows)]
use windows::Foundation::TypedEventHandler;
#[cfg(windows)]
use windows::UI::Notifications::{
    ToastDismissalReason, ToastDismissedEventArgs, ToastFailedEventArgs, ToastNotification,
    ToastNotificationManager,
};
#[cfg(windows)]
use windows::Win32::UI::Shell::SetCurrentProcessExplicitAppUserModelID;
#[cfg(windows)]
use windows_core::{HSTRING, Ref, h};

/// A heading and a line, in Windows' adaptive template; no `audio` element, so Windows plays its default sound, which
/// its own settings for Delia can turn off.
#[cfg(windows)]
const CONTENT: &str =
    r#"<toast><visual><binding template="ToastGeneric"><text/><text/></binding></visual></toast>"#;

/// The notifications shown, held until clicked, closed or refused: their click handlers live in this process. One that
/// timed out is kept, as Windows may still offer it in its notification centre.
// shortcut: one small object per note ready that times out unclicked stays for the run; drop it once the owner check
// shows Windows keeps none.
#[cfg(windows)]
static SHOWN: Mutex<Vec<ToastNotification>> = Mutex::new(Vec::new());

/// The process's AppUserModelID, the identifier, which the installer's Start menu shortcut carries too, so Windows
/// takes the process, its windows and the shortcut for one app; set before any window shows (R44).
#[cfg(windows)]
pub(crate) fn identify(id: &str) {
    // SAFETY: a plain call with a NUL-terminated string that outlives it.
    if let Err(e) = unsafe { SetCurrentProcessExplicitAppUserModelID(&HSTRING::from(id)) } {
        log(
            "could not set the app's id for the taskbar and notifications",
            &[("code", &error_code(&e))],
        );
    }
}

/// R44: whether a note that became ready is told: with the switch on and no recording, paused or not, as the pill
/// shows notes ready only while nothing records (R40).
fn shows(on: bool, recording: bool) -> bool {
    on && !recording
}

/// R44: a run saved the note `id` ready. Off the runner's thread, as showing calls Windows' notification platform.
pub(crate) fn ready(app: &AppHandle, id: &str) {
    // None while the notes are still opening at launch, when the pill shows nothing either.
    let Some(state) = app.try_state::<NotesState>() else {
        return;
    };
    // A recording at this moment drops it, also one that ends before the worker runs, as the pill drops notes ready.
    let then = recording(&state);
    let (app, id) = (app.clone(), id.to_string());
    tauri::async_runtime::spawn_blocking(move || {
        let state = app.state::<NotesState>();
        let on = state.settings.lock().unwrap().ready_notification;
        if !shows(on, then || recording(&state)) {
            return;
        }
        let Some(note) = state.notes.get(&id) else {
            return;
        };
        // The log holds the error's code, never the note's title.
        if let Err(e) = show(&app, &id, &s::island_notes_ready(), &note.title) {
            log(
                "could not show the ready notification",
                &[("code", &error_code(&e))],
            );
        }
    });
}

/// Note R25: with the pill off, a recording that stopped by itself says so: its line over the note's title, whose
/// click opens the note. Off the main thread, as showing calls Windows' notification platform.
pub(crate) fn stopped(app: &AppHandle, id: &str, line: &str) {
    let Some(note) = app.state::<NotesState>().notes.get(id) else {
        return;
    };
    // The log holds the error's code, never the note's title.
    if let Err(e) = show(app, id, line, &note.title) {
        log(
            "could not show the stop notification",
            &[("code", &error_code(&e))],
        );
    }
}

/// Whether a recording runs, paused or not, by the recorder's newest report, which the pill follows, or a Record is
/// opening its devices, whose first report comes once they are open (R25); neither waits for the recorder.
fn recording(state: &NotesState) -> bool {
    // `starting` first: a start sends its recording's first report before it clears `starting`, so a start that ends
    // between the two reads is still seen.
    state.notes.starting() || crate::island::recording()
}

/// R44: "Notes ready" over the note's title, each set as text, so a title is never read as markup.
#[cfg(windows)]
fn content(heading: &str, title: &str) -> windows_core::Result<XmlDocument> {
    let content = XmlDocument::new()?;
    content.LoadXml(&HSTRING::from(CONTENT))?;
    content
        .SelectSingleNode(h!("//text[1]"))?
        .SetInnerText(&HSTRING::from(heading))?;
    content
        .SelectSingleNode(h!("//text[2]"))?
        .SetInnerText(&HSTRING::from(title))?;
    Ok(content)
}

/// Shows the notification, `heading` over the note's title, as Delia's, by its identifier; a click opens the note as
/// Open last note does (R37).
#[cfg(windows)]
fn show(app: &AppHandle, id: &str, heading: &str, title: &str) -> windows_core::Result<()> {
    let toast = ToastNotification::CreateToastNotification(&content(heading, title)?)?;
    let (opens, note) = (app.clone(), id.to_string());
    toast.Activated(&TypedEventHandler::new(
        move |toast: Ref<ToastNotification>, _| {
            forget(toast.as_ref());
            let (app, note) = (opens.clone(), note.clone());
            // Windows calls this on a thread of its own; the window is made on the main thread.
            let _ = opens.run_on_main_thread(move || crate::show_note(&app, &note));
            Ok(())
        },
    ))?;
    toast.Dismissed(&TypedEventHandler::new(
        |toast: Ref<ToastNotification>, dismissed: Ref<ToastDismissedEventArgs>| {
            let reason = dismissed
                .as_ref()
                .and_then(|dismissed| dismissed.Reason().ok());
            if reason != Some(ToastDismissalReason::TimedOut) {
                forget(toast.as_ref());
            }
            Ok(())
        },
    ))?;
    toast.Failed(&TypedEventHandler::new(
        |toast: Ref<ToastNotification>, failed: Ref<ToastFailedEventArgs>| {
            forget(toast.as_ref());
            let code = failed.as_ref().and_then(|failed| failed.ErrorCode().ok());
            log(
                "could not show a notification",
                &[("hresult", &code.map_or(0, |code| code.0 as u32))],
            );
            Ok(())
        },
    ))?;
    let notifier = ToastNotificationManager::CreateToastNotifierWithId(&HSTRING::from(
        &app.config().identifier,
    ))?;
    SHOWN.lock().unwrap().push(toast.clone());
    notifier.Show(&toast).inspect_err(|_| forget(Some(&toast)))
}

/// A notification that went: clicked, closed or refused.
#[cfg(windows)]
fn forget(toast: Option<&ToastNotification>) {
    if let Some(toast) = toast {
        SHOWN.lock().unwrap().retain(|shown| shown != toast);
    }
}

/// R44: whether a notification says a note is ready, `readyNotification` in `settings.json`.
#[tauri::command(async)]
pub fn toast_get(state: State<NotesState>) -> bool {
    state.settings.lock().unwrap().ready_notification
}

/// R44: the Settings switch, saved before it is taken (R28).
#[tauri::command(async)]
pub fn toast_set(state: State<NotesState>, on: bool) -> Result<(), String> {
    let mut settings = state.settings.lock().unwrap();
    let mut changed = settings.clone();
    changed.ready_notification = on;
    save_settings(&state.data_dir, &changed).map_err(|e| s::settings_error_save(&e.to_string()))?;
    *settings = changed;
    Ok(())
}

#[cfg(windows)]
fn error_code(error: &windows_core::Error) -> i32 {
    error.code().0
}
#[cfg(target_os = "linux")]
fn error_code(_error: &ashpd::Error) -> i32 {
    0
}

#[cfg(target_os = "linux")]
pub(crate) fn identify(_id: &str) {}

#[cfg(target_os = "linux")]
fn show(app: &AppHandle, id: &str, heading: &str, title: &str) -> Result<(), ashpd::Error> {
    use ashpd::desktop::notification::{Notification, NotificationProxy};
    use futures_util::StreamExt;
    use std::sync::{Arc, Mutex};
    static PROXY: Mutex<Option<Arc<NotificationProxy>>> = Mutex::new(None);
    let mut kept = PROXY.lock().unwrap();
    let proxy = if let Some(proxy) = &*kept {
        Arc::clone(proxy)
    } else {
        let proxy = Arc::new(zbus::block_on(NotificationProxy::new())?);
        let listener = Arc::clone(&proxy);
        let app = app.clone();
        let (sent, answer) = std::sync::mpsc::sync_channel(1);
        tauri::async_runtime::spawn(async move {
            let mut actions = match listener.receive_action_invoked().await {
                Ok(actions) => {
                    let _ = sent.send(Ok(()));
                    actions
                }
                Err(error) => {
                    let _ = sent.send(Err(error));
                    return;
                }
            };
            while let Some(action) = actions.next().await {
                if action.name() == "open" {
                    let handle = app.clone();
                    let id = action.id().to_owned();
                    let _ = app.run_on_main_thread(move || {
                        if handle.state::<NotesState>().notes.get(&id).is_some() {
                            crate::show_note(&handle, &id);
                        }
                    });
                    let _ = listener.remove_notification(action.id()).await;
                }
            }
            PROXY.lock().unwrap().take();
        });
        answer.recv().map_err(|_| ashpd::Error::NoResponse)??;
        *kept = Some(Arc::clone(&proxy));
        proxy
    };
    drop(kept);
    zbus::block_on(
        proxy.add_notification(
            id,
            Notification::new(heading)
                .body(title)
                .default_action("open"),
        ),
    )
}

#[cfg(test)]
mod tests {
    #[cfg(windows)]
    use super::content;
    use super::shows;

    // spec: recording R44 R40
    #[test]
    fn a_note_ready_is_told_with_the_switch_on_and_nothing_recording() {
        assert!(shows(true, false));
        assert!(!shows(false, false), "the switch is off");
        assert!(!shows(true, true), "a recording runs, paused or not");
        assert!(!shows(false, true));
    }

    // spec: recording R44
    // Builds the notification's content only; nothing here shows it.
    #[cfg(windows)]
    #[test]
    fn the_notification_says_notes_ready_over_the_title_as_text() {
        let xml = content("Notes ready", "Q&A <draft> \"v2\"")
            .unwrap()
            .GetXml()
            .unwrap()
            .to_string_lossy();
        assert_eq!(
            xml,
            "<toast><visual><binding template=\"ToastGeneric\"><text>Notes ready</text><text>Q&amp;A &lt;draft&gt; \"v2\"</text></binding></visual></toast>"
        );
    }
}
