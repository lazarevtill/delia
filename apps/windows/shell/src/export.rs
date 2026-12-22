// Spec: docs/specs/note.md
// Ported from Coucou windows/src-tauri/src/notes/export.rs (77cca6f). MIT License, Copyright (c) 2026 Louis Raillé.
//! The Windows Save As dialog on its own COM apartment (note R9): the main window keeps pumping messages while
//! the user picks a destination or cancels, and cancelling writes nothing.

use std::path::PathBuf;
#[cfg(windows)]
use std::sync::mpsc;
#[cfg(windows)]
use windows::Win32::Foundation::{ERROR_CANCELLED, HWND};
#[cfg(windows)]
use windows::Win32::System::Com::{
    CLSCTX_INPROC_SERVER, COINIT_APARTMENTTHREADED, CoCreateInstance, CoInitializeEx,
    CoTaskMemFree, CoUninitialize,
};
#[cfg(windows)]
use windows::Win32::UI::Shell::Common::COMDLG_FILTERSPEC;
#[cfg(windows)]
use windows::Win32::UI::Shell::{
    FOS_FORCEFILESYSTEM, FOS_OVERWRITEPROMPT, FOS_PATHMUSTEXIST, FileSaveDialog, IFileSaveDialog,
    SIGDN_FILESYSPATH,
};
#[cfg(windows)]
use windows::core::{HRESULT, HSTRING, w};

/// A COM apartment entered for this thread only, and left when the guard drops.
#[cfg(windows)]
pub(crate) struct Apartment;

#[cfg(windows)]
impl Apartment {
    pub(crate) fn enter() -> windows::core::Result<Self> {
        unsafe { CoInitializeEx(None, COINIT_APARTMENTTHREADED).ok()? };
        Ok(Self)
    }
}

#[cfg(windows)]
impl Drop for Apartment {
    fn drop(&mut self) {
        unsafe { CoUninitialize() };
    }
}

/// What a Save As offers to write: a Markdown export, or a clip's sound (playback R4).
#[derive(Clone, Copy)]
pub enum Kind {
    Markdown,
    Wave,
}

#[cfg(windows)]
fn configured_dialog(
    name: &str,
    title: &str,
    kind: Kind,
) -> windows::core::Result<IFileSaveDialog> {
    unsafe {
        let dialog: IFileSaveDialog =
            CoCreateInstance(&FileSaveDialog, None, CLSCTX_INPROC_SERVER)?;
        // Keep the native defaults, including the overwrite confirmation (R9).
        let options = dialog.GetOptions()?;
        dialog
            .SetOptions(options | FOS_FORCEFILESYSTEM | FOS_OVERWRITEPROMPT | FOS_PATHMUSTEXIST)?;
        let (type_name, spec, extension) = match kind {
            Kind::Markdown => (w!("Markdown"), w!("*.md"), w!("md")),
            Kind::Wave => (w!("WAV"), w!("*.wav"), w!("wav")),
        };
        dialog.SetFileTypes(&[COMDLG_FILTERSPEC {
            pszName: type_name,
            pszSpec: spec,
        }])?;
        dialog.SetFileTypeIndex(1)?;
        dialog.SetDefaultExtension(extension)?;
        dialog.SetFileName(&HSTRING::from(name))?;
        dialog.SetTitle(&HSTRING::from(title))?;
        Ok(dialog)
    }
}

/// Shows the dialog over `owner`. `None` when the user cancelled.
#[cfg(windows)]
fn show(
    owner: isize,
    name: &str,
    title: &str,
    kind: Kind,
) -> windows::core::Result<Option<PathBuf>> {
    let _apartment = Apartment::enter()?;
    let dialog = configured_dialog(name, title, kind)?;
    unsafe {
        if let Err(error) = dialog.Show(Some(HWND(owner as *mut _))) {
            return if error.code() == HRESULT::from_win32(ERROR_CANCELLED.0) {
                Ok(None)
            } else {
                Err(error)
            };
        }
        let raw = dialog.GetResult()?.GetDisplayName(SIGDN_FILESYSPATH)?;
        let path = raw.to_string();
        CoTaskMemFree(Some(raw.0.cast()));
        Ok(Some(PathBuf::from(path?)))
    }
}

/// The dialog on a dedicated single-threaded apartment, so a reused blocking worker's MTA is not inherited.
/// Blocks until the user answers; run it away from the UI thread.
#[cfg(windows)]
pub fn choose_path(
    owner: isize,
    name: &str,
    title: &str,
    kind: Kind,
) -> Result<Option<PathBuf>, String> {
    let (send, receive) = mpsc::channel();
    let name = name.to_string();
    let title = title.to_string();
    std::thread::Builder::new()
        .name("delia-note-export".into())
        .spawn(move || {
            let _ = send.send(show(owner, &name, &title, kind).map_err(|e| e.to_string()));
        })
        .map_err(|e| e.to_string())?;
    receive.recv().map_err(|e| e.to_string())?
}

#[cfg(target_os = "linux")]
pub fn choose_path(
    _owner: isize,
    name: &str,
    title: &str,
    kind: Kind,
) -> Result<Option<PathBuf>, String> {
    let (label, extension) = match kind {
        Kind::Markdown => ("Markdown", "md"),
        Kind::Wave => ("WAV", "wav"),
    };
    Ok(rfd::FileDialog::new()
        .set_title(title)
        .set_file_name(name)
        .add_filter(label, &[extension])
        .save_file())
}

/// Writes the chosen file whole, so a write that fails leaves a file it was replacing as it was; a cancellation
/// writes nothing and returns `None`.
pub fn write_selected(selected: Option<PathBuf>, content: &str) -> Result<Option<String>, String> {
    let Some(path) = selected else {
        return Ok(None);
    };
    delia_store::write_atomic(&path, content.as_bytes()).map_err(|e| e.to_string())?;
    Ok(Some(path.to_string_lossy().into_owned()))
}

#[cfg(test)]
mod tests {
    use super::write_selected;
    #[cfg(windows)]
    use super::{Apartment, configured_dialog};
    #[cfg(windows)]
    use windows::Win32::UI::Shell::{FOS_FORCEFILESYSTEM, FOS_OVERWRITEPROMPT, FOS_PATHMUSTEXIST};

    #[test]
    #[cfg(windows)]
    fn native_save_dialog_retains_overwrite_and_filesystem_checks() {
        let check = || {
            let _apartment = Apartment::enter().unwrap();
            let dialog =
                configured_dialog("Synthetic call.md", "Export", super::Kind::Markdown).unwrap();
            unsafe {
                let options = dialog.GetOptions().unwrap();
                for flag in [FOS_OVERWRITEPROMPT, FOS_PATHMUSTEXIST, FOS_FORCEFILESYSTEM] {
                    assert_eq!(options.0 & flag.0, flag.0);
                }
                assert_eq!(dialog.GetFileTypeIndex().unwrap(), 1);
            }
        };
        std::thread::spawn(check).join().unwrap();
    }

    // spec: note R9
    #[test]
    fn cancellation_writes_nothing_and_the_selected_file_receives_complete_utf8() {
        assert_eq!(write_selected(None, "cancelled"), Ok(None));
        let dir = std::env::temp_dir().join(format!("delia-note-export-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&dir);
        std::fs::create_dir_all(&dir).unwrap();
        let path = dir.join("Chosen destination.md");
        let text = "# Synthetic call\n\nCafé 世界 — verify both audio sources Friday.\n";
        assert_eq!(
            write_selected(Some(path.clone()), text).unwrap(),
            Some(path.to_string_lossy().into_owned())
        );
        assert_eq!(std::fs::read_to_string(&path).unwrap(), text);
        assert_eq!(std::fs::read_dir(&dir).unwrap().count(), 1);
        // Overwriting, after the dialog confirmed it, replaces the whole file and leaves nothing beside it.
        write_selected(
            Some(path.clone()),
            "# Short
",
        )
        .unwrap();
        assert_eq!(
            std::fs::read_to_string(&path).unwrap(),
            "# Short
"
        );
        assert_eq!(std::fs::read_dir(&dir).unwrap().count(), 1);
        assert!(write_selected(Some(dir.join("missing").join("call.md")), text).is_err());
        std::fs::remove_dir_all(&dir).unwrap();
    }
}
