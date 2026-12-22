//! Desktop integration shared by the Linux adapters.
use crate::strings::s;
use std::io;
use std::path::PathBuf;

pub(crate) fn open_uri(uri: &str) -> Result<(), String> {
    // GIO delegates to the OpenURI portal inside Flatpak. No shell interprets the URI.
    gio::AppInfo::launch_default_for_uri(uri, None::<&gio::AppLaunchContext>)
        .map_err(|_| s::linux_error_desktop())
}

pub(crate) fn config_home() -> io::Result<PathBuf> {
    std::env::var_os("XDG_CONFIG_HOME")
        .map(PathBuf::from)
        .filter(|p| p.is_absolute())
        .or_else(|| std::env::var_os("HOME").map(|p| PathBuf::from(p).join(".config")))
        .ok_or_else(|| io::ErrorKind::NotFound.into())
}

pub(crate) fn flatpak() -> bool {
    std::path::Path::new("/.flatpak-info").is_file()
}

/// The persistent image file, or AppRun when the user keeps an extracted AppDir.
/// Never advertise the executable inside a temporary mount to another application.
pub(crate) fn appimage() -> Option<PathBuf> {
    std::env::var_os("APPIMAGE")
        .map(PathBuf::from)
        .filter(|p| p.is_absolute())
        .or_else(|| {
            std::env::var_os("APPDIR")
                .map(PathBuf::from)
                .filter(|p| p.is_absolute())
                .map(|p| p.join("AppRun"))
        })
}

pub(crate) fn background() {
    let config: serde_json::Value =
        serde_json::from_str(include_str!("../../../../../shared/config/linux.json")).unwrap();
    let nice = config["workerNice"].as_i64().unwrap() as i32;
    // SAFETY: Linux id 0 addresses only this thread. A worker never raises an inherited priority.
    unsafe {
        if libc::getpriority(libc::PRIO_PROCESS, 0) < nice {
            libc::setpriority(libc::PRIO_PROCESS, 0, nice);
        }
    }
}

pub(crate) fn check_media() -> Result<(), String> {
    let config: serde_json::Value =
        serde_json::from_str(include_str!("../../../../../shared/config/linux.json")).unwrap();
    for key in ["decoder", "probe"] {
        let status = std::process::Command::new(config["media"][key].as_str().unwrap())
            .arg("-version")
            .stdin(std::process::Stdio::null())
            .stdout(std::process::Stdio::null())
            .stderr(std::process::Stdio::null())
            .status();
        if !status.is_ok_and(|s| s.success()) {
            return Err(s::linux_error_media());
        }
    }
    Ok(())
}
