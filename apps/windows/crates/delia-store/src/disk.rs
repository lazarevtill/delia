//! Free space on a volume, for the `disk-space` setup step (docs/specs/setup.md, R12).

use std::io;
use std::path::Path;

/// Bytes available to the current user on the volume that holds `path` (`GetDiskFreeSpaceExW`).
#[cfg(windows)]
pub fn free_bytes(path: &Path) -> io::Result<u64> {
    use std::os::windows::ffi::OsStrExt;
    use windows_sys::Win32::Storage::FileSystem::GetDiskFreeSpaceExW;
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

/// Bytes available to this user, excluding the filesystem's reserved blocks.
#[cfg(target_os = "linux")]
pub fn free_bytes(path: &Path) -> io::Result<u64> {
    use std::ffi::CString;
    use std::os::unix::ffi::OsStrExt;
    let path = CString::new(path.as_os_str().as_bytes())
        .map_err(|_| io::Error::new(io::ErrorKind::InvalidInput, "the path contains a NUL"))?;
    let mut space = std::mem::MaybeUninit::<libc::statvfs>::uninit();
    // SAFETY: the path is NUL-terminated and the writable buffer has libc's exact layout.
    if unsafe { libc::statvfs(path.as_ptr(), space.as_mut_ptr()) } != 0 {
        return Err(io::Error::last_os_error());
    }
    // SAFETY: a successful statvfs initialized the buffer.
    let space = unsafe { space.assume_init() };
    (u128::from(space.f_bavail) * u128::from(space.f_frsize))
        .try_into()
        .map_err(|_| io::Error::new(io::ErrorKind::InvalidData, "available space exceeds u64"))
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

    // spec: setup R12
    #[cfg(target_os = "linux")]
    #[test]
    fn a_nul_in_a_linux_path_is_rejected_instead_of_querying_its_prefix() {
        assert_eq!(
            free_bytes(std::path::Path::new("/tmp\0ignored"))
                .unwrap_err()
                .kind(),
            std::io::ErrorKind::InvalidInput
        );
    }
}
