// Spec: docs/specs/note.md
//! Note R17: a note's folder moved to the Recycle Bin, where File Explorer can put it back.

use std::io;
use std::os::windows::ffi::OsStrExt;
use std::path::Path;
use windows::Win32::Foundation::HWND;
use windows::Win32::UI::Shell::{
    FO_DELETE, FOF_ALLOWUNDO, FOF_NOCONFIRMATION, FOF_NOERRORUI, FOF_SILENT, FOF_WANTNUKEWARNING,
    SHFILEOPSTRUCTW, SHFileOperationW,
};
use windows::core::PCWSTR;

/// Moves `folder` to the Recycle Bin with undo kept. Windows asks before it would delete instead, as for a folder
/// too big for the bin, over Delia's window (`owner`), and a No there moves and deletes nothing. A debug build with `DELIA_TEST_TRASH` set moves the
/// folder into that folder instead, so a run check never fills the owner's Recycle Bin; a release build never reads
/// the variable.
pub(crate) fn recycle(folder: &Path, owner: isize) -> io::Result<()> {
    #[cfg(debug_assertions)]
    if let Some(bin) = std::env::var_os("DELIA_TEST_TRASH") {
        let bin = Path::new(&bin);
        std::fs::create_dir_all(bin)?;
        let name = folder
            .file_name()
            .ok_or_else(|| io::Error::other("a note folder has a name"))?;
        // A note's audio file keeps its note's folder in its name, so two notes' `mic.wav` never meet in the bin.
        let name = match folder.parent().and_then(Path::file_name) {
            Some(note) if folder.is_file() => {
                let mut named = note.to_os_string();
                named.push("-");
                named.push(name);
                named
            }
            _ => name.to_os_string(),
        };
        return std::fs::rename(folder, bin.join(name));
    }
    // The list of paths ends with two NULs.
    let mut from: Vec<u16> = folder.as_os_str().encode_wide().collect();
    from.extend([0, 0]);
    let mut operation = SHFILEOPSTRUCTW {
        hwnd: HWND(owner as *mut _),
        wFunc: FO_DELETE,
        pFrom: PCWSTR(from.as_ptr()),
        fFlags: (FOF_ALLOWUNDO
            | FOF_NOCONFIRMATION
            | FOF_WANTNUKEWARNING
            | FOF_NOERRORUI
            | FOF_SILENT)
            .0 as u16,
        ..Default::default()
    };
    // SAFETY: `operation` points at `from`, which outlives the call and ends with two NULs.
    let code = unsafe { SHFileOperationW(&mut operation) };
    if code != 0 {
        return Err(io::Error::from_raw_os_error(code));
    }
    if operation.fAnyOperationsAborted.as_bool() {
        return Err(io::ErrorKind::Interrupted.into());
    }
    Ok(())
}
