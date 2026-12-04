//! XDG autostart, or the Background portal inside Flatpak (setup R18, R19).
use crate::{notes::NotesState, strings::s};
use delia_core::log::log;
use delia_store::settings::save_settings;
use std::io;
use std::path::{Path, PathBuf};
use tauri::{AppHandle, Emitter, Manager};

static CHANGE: std::sync::Mutex<()> = std::sync::Mutex::new(());

pub(crate) const LOGIN_ARG: &str = "--login";

pub(crate) fn value_name() -> String {
    let config: serde_json::Value =
        serde_json::from_str(include_str!("../../../../../shared/config/app.json")).unwrap();
    config["identifier"].as_str().unwrap().into()
}

pub(crate) fn is_login_launch(args: &[String]) -> bool {
    args.iter().any(|arg| arg == LOGIN_ARG)
}

fn path() -> io::Result<PathBuf> {
    Ok(crate::system::config_home()?
        .join("autostart")
        .join(format!("{}.desktop", value_name())))
}

/// Desktop-entry Exec escaping is distinct from shell quoting. Percent is doubled so paths
/// containing a field-code marker remain literal; newlines cannot become new desktop keys.
fn quote(path: &Path) -> io::Result<String> {
    let text = path.to_str().ok_or(io::ErrorKind::InvalidInput)?;
    if text.chars().any(|c| c.is_control()) {
        return Err(io::ErrorKind::InvalidInput.into());
    }
    let mut escaped = String::from("\"");
    for c in text.chars() {
        match c {
            '%' => escaped.push_str("%%"),
            '\\' => escaped.push_str("\\\\\\\\"),
            '"' | '`' | '$' => {
                escaped.push_str("\\\\");
                escaped.push(c);
            }
            _ => escaped.push(c),
        }
    }
    escaped.push('"');
    Ok(escaped)
}

fn status_at(path: &Path) -> io::Result<&'static str> {
    match std::fs::read_to_string(path) {
        Err(e) if e.kind() == io::ErrorKind::NotFound => Ok("off"),
        Err(e) => Err(e),
        Ok(text) => {
            let disabled = text.lines().any(|line| {
                matches!(
                    line.trim(),
                    "Hidden=true" | "X-GNOME-Autostart-enabled=false"
                )
            });
            Ok(if disabled { "windowsOff" } else { "on" })
        }
    }
}

fn native(on: bool) -> io::Result<&'static str> {
    let path = path()?;
    if !on {
        match std::fs::remove_file(&path) {
            Err(e) if e.kind() != io::ErrorKind::NotFound => return Err(e),
            _ => return Ok("off"),
        }
    }
    let was = status_at(&path)?;
    // A desktop's separate disable choice is kept until the user changes it in that desktop.
    if was == "windowsOff" {
        return Ok(was);
    }
    let exe = std::env::var_os("APPIMAGE")
        .map(PathBuf::from)
        .filter(|p| p.is_absolute())
        .map(Ok)
        .unwrap_or_else(std::env::current_exe)?;
    let text = format!(
        "[Desktop Entry]\nType=Application\nName={}\nExec={} {}\nTerminal=false\n",
        s::app_name(),
        quote(&exe)?,
        LOGIN_ARG
    );
    let parent = path.parent().unwrap();
    std::fs::create_dir_all(parent)?;
    let temporary = path.with_extension("desktop.tmp");
    std::fs::write(&temporary, text)?;
    std::fs::rename(temporary, &path)?;
    status_at(&path)
}

fn portal(on: bool, state: &NotesState) -> io::Result<&'static str> {
    let config: serde_json::Value =
        serde_json::from_str(include_str!("../../../../../shared/config/linux.json")).unwrap();
    let response = zbus::block_on(
        ashpd::desktop::background::Background::request()
            .reason(s::linux_login_reason().as_str())
            .auto_start(on)
            .command([config["executable"].as_str().unwrap(), LOGIN_ARG])
            .send(),
    )
    .and_then(|request| request.response())
    .map_err(|_| io::ErrorKind::PermissionDenied)?;
    let status = if response.auto_start() { "on" } else { "off" };
    // The portal has no getter. This records only its last actual response, never the request.
    std::fs::write(state.data_dir.root().join("linux-autostart"), status)?;
    Ok(status)
}

#[tauri::command(async)]
pub fn login_get(state: tauri::State<NotesState>) -> Result<String, String> {
    let result = if crate::system::flatpak() {
        match std::fs::read_to_string(state.data_dir.root().join("linux-autostart")) {
            Ok(value) => Ok(if value == "on" { "on" } else { "off" }.to_owned()),
            Err(e) if e.kind() == io::ErrorKind::NotFound => Ok("off".into()),
            Err(e) => Err(e),
        }
    } else {
        path().and_then(|p| status_at(&p)).map(str::to_owned)
    };
    result.map_err(|_| s::linux_error_desktop())
}

fn change(app: &AppHandle, state: &NotesState, on: bool) -> io::Result<&'static str> {
    let status = if crate::system::flatpak() {
        portal(on, state)?
    } else {
        native(on)?
    };
    let mut settings = state.settings.lock().unwrap();
    let mut changed = settings.clone();
    changed.launch_at_login_registered = true;
    save_settings(&state.data_dir, &changed)?;
    *settings = changed;
    let _ = app.emit("login-changed", ());
    Ok(status)
}

#[tauri::command(async)]
pub fn login_set(
    app: AppHandle,
    state: tauri::State<NotesState>,
    on: bool,
) -> Result<&'static str, String> {
    let _change = CHANGE.lock().unwrap();
    change(&app, &state, on).map_err(|_| s::linux_error_desktop())
}

pub(crate) fn setup_complete(app: &AppHandle) {
    let app = app.clone();
    tauri::async_runtime::spawn_blocking(move || {
        let _change = CHANGE.lock().unwrap();
        let state = app.state::<NotesState>();
        if !state.settings.lock().unwrap().launch_at_login_registered
            && change(&app, &state, true).is_err()
        {
            log("could not register launch at login", &[]);
        }
    });
}

#[tauri::command]
pub fn login_open_startup_apps() -> Result<(), String> {
    let path = path().map_err(|_| s::linux_error_desktop())?;
    let uri = tauri::Url::from_directory_path(path.parent().unwrap())
        .map_err(|_| s::linux_error_desktop())?;
    crate::system::open_uri(uri.as_str())
}

#[cfg(test)]
mod tests {
    use super::*;
    // spec: setup R18. Exec treats shell syntax and desktop field codes as literal path bytes.
    #[test]
    fn executable_paths_cannot_add_commands_or_desktop_keys() {
        assert_eq!(
            quote(Path::new("/tmp/a %F $x\"`b")).unwrap(),
            "\"/tmp/a %%F \\\\$x\\\\\"\\\\`b\""
        );
        assert!(quote(Path::new("/tmp/a\nHidden=false")).is_err());
    }
}
