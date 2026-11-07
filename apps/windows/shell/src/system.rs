//! Windows' own settings as Delia reads and opens them: a registry value, and a Settings page by its `ms-settings:`
//! URI. Launch at login (docs/specs/setup.md R18, R19) and the microphone's permission (R20) use them.

use crate::strings::s;
use std::io;
use windows_sys::Win32::Foundation::{
    ERROR_FILE_NOT_FOUND, ERROR_MORE_DATA, ERROR_SUCCESS, WIN32_ERROR,
};
use windows_sys::Win32::System::Registry::{HKEY, RRF_NOEXPAND, RRF_RT_ANY, RegGetValueW};
use windows_sys::Win32::UI::Shell::ShellExecuteW;
use windows_sys::Win32::UI::WindowsAndMessaging::SW_SHOWNORMAL;

/// A value's type and bytes under `<root>\<subkey>`; `None` when the key or the value is missing.
pub(crate) fn read(root: HKEY, subkey: &str, name: &str) -> io::Result<Option<(u32, Vec<u8>)>> {
    let (subkey, name) = (wide(subkey), wide(name));
    loop {
        let mut size = 0u32;
        // SAFETY: both names are NUL-terminated; with no buffer the call only reports the size.
        let status = unsafe {
            RegGetValueW(
                root,
                subkey.as_ptr(),
                name.as_ptr(),
                RRF_RT_ANY | RRF_NOEXPAND,
                std::ptr::null_mut(),
                std::ptr::null_mut(),
                &mut size,
            )
        };
        match status {
            ERROR_FILE_NOT_FOUND => return Ok(None),
            status => result(status)?,
        }
        let mut kind = 0u32;
        let mut bytes = vec![0u8; size as usize];
        // SAFETY: as above, with a buffer of `size` bytes and valid out pointers.
        let status = unsafe {
            RegGetValueW(
                root,
                subkey.as_ptr(),
                name.as_ptr(),
                RRF_RT_ANY | RRF_NOEXPAND,
                &mut kind,
                bytes.as_mut_ptr().cast(),
                &mut size,
            )
        };
        match status {
            ERROR_FILE_NOT_FOUND => return Ok(None),
            ERROR_MORE_DATA => continue, // it grew between the two calls
            status => result(status)?,
        }
        bytes.truncate(size as usize);
        return Ok(Some((kind, bytes)));
    }
}

/// Opens a Settings page by its `ms-settings:` URI. On the main thread, whose COM the shell call may need.
pub(crate) fn open_uri(uri: &str) -> Result<(), String> {
    let uri = wide(uri);
    // SAFETY: a NUL-terminated string that outlives the call; the other pointers may be null.
    let opened = unsafe {
        ShellExecuteW(
            std::ptr::null_mut(),
            std::ptr::null(),
            uri.as_ptr(),
            std::ptr::null(),
            std::ptr::null(),
            SW_SHOWNORMAL,
        )
    };
    // A value above 32 is success.
    if opened as usize > 32 {
        Ok(())
    } else {
        Err(s::error_unexpected(&io::Error::last_os_error().to_string()))
    }
}

pub(crate) fn wide(text: &str) -> Vec<u16> {
    text.encode_utf16().chain([0]).collect()
}

pub(crate) fn result(status: WIN32_ERROR) -> io::Result<()> {
    match status {
        ERROR_SUCCESS => Ok(()),
        error => Err(io::Error::from_raw_os_error(error as i32)),
    }
}
