//! Linux audio access is checked against the actual PulseAudio-compatible server.
use crate::{setup::Setup, strings::s};
use std::sync::atomic::{AtomicBool, Ordering};
use tauri::{AppHandle, Manager};

static LAST: AtomicBool = AtomicBool::new(false);

pub(crate) fn microphone_denied() -> bool {
    // Enumerating sources opens no recording stream. Flatpak's audio socket grant and the
    // desktop's source availability are reflected here; the setup probe still verifies audio.
    delia_audio::microphones().is_empty()
}

#[tauri::command(async)]
pub fn permissions_check(app: AppHandle) -> bool {
    let denied = microphone_denied();
    if LAST.swap(denied, Ordering::SeqCst)
        && !denied
        && let Some(setup) = app.try_state::<Setup>()
    {
        setup.retry_failed(&app, "mic-test");
    }
    denied
}

#[tauri::command]
pub fn permissions_open_settings() -> Result<(), String> {
    // There is no cross-desktop sound-settings URI. Explain the action instead of invoking
    // an unrelated desktop's control panel or reporting a successful launch.
    rfd::MessageDialog::new()
        .set_title(s::app_name())
        .set_description(s::linux_permissions_help())
        .show();
    Ok(())
}
