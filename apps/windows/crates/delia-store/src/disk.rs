//! Free space on a volume, for the `disk-space` setup step (docs/specs/setup.md, R12).

use std::io;
use std::os::windows::ffi::OsStrExt;
use std::path::Path;
use windows_sys::Win32::Storage::FileSystem::GetDiskFreeSpaceExW;

/// Bytes available to the current user on the volume that holds `path` (`GetDiskFreeSpaceExW`).
pub fn free_bytes(path: &Path) -> io::Result<u64> {
    let wide: Vec<u16> = path.as_os_str().encode_wide().chain(Some(0)).collect();
    let mut available = 0u64;
    // SAFETY: `wide` is NUL-terminated and outlives the call, `available` is a valid out pointer,
    // and the API accepts null for the two totals it is not asked for.
    let ok = unsafe {
        GetDiskFreeSpaceExW(
            wide.as_ptr(),
            &mut available,
            std::ptr::null_mut(),
            std::ptr::null_mut(),
        )
    };
    if ok == 0 {
        Err(io::Error::last_os_error())
    } else {
        Ok(available)
    }
}

#[cfg(test)]
mod tests {
    use super::free_bytes;
    use crate::{DataDir, tests::TempDir};

    // spec: setup R12
    #[test]
    fn free_bytes_of_data_folder_is_positive() {
        let tmp = TempDir::new("disk");
        let dir = DataDir::at(tmp.path().join("data")).unwrap();
        assert!(free_bytes(dir.root()).unwrap() > 0);
    }

    // spec: setup R12
    #[test]
    fn free_bytes_of_a_missing_path_is_an_error() {
        let tmp = TempDir::new("disk-missing");
        assert!(free_bytes(&tmp.path().join("no-such")).is_err());
    }
}
