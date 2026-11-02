//! Whole-file writes that never leave a half-written file behind.

use std::fs::{self, File};
use std::io::{self, Write};
use std::path::Path;
use std::sync::atomic::{AtomicU64, Ordering};

/// Makes each temp name unique, so two writers of one path never share a temp file.
static NEXT_TEMP: AtomicU64 = AtomicU64::new(0);

/// Writes `bytes` to a temp file in the same folder, flushes it to disk, then renames it over `path`.
pub fn write_atomic(path: &Path, bytes: &[u8]) -> io::Result<()> {
    let name = path
        .file_name()
        .ok_or_else(|| io::Error::new(io::ErrorKind::InvalidInput, "the path has no file name"))?;
    let mut temp_name = name.to_os_string();
    temp_name.push(format!(
        ".{}.{}.tmp",
        std::process::id(),
        NEXT_TEMP.fetch_add(1, Ordering::Relaxed)
    ));
    let temp = path.with_file_name(temp_name);
    let written = (|| {
        let mut file = File::create(&temp)?;
        file.write_all(bytes)?;
        file.sync_all()?;
        drop(file);
        fs::rename(&temp, path)
    })();
    if written.is_err() {
        let _ = fs::remove_file(&temp);
    }
    written
}

#[cfg(test)]
mod tests {
    use super::write_atomic;
    use crate::tests::TempDir;

    #[test]
    fn atomic_write_replaces_whole_file() {
        let tmp = TempDir::new("atomic");
        let file = tmp.path().join("note.json");
        write_atomic(&file, b"a long first version").unwrap();
        write_atomic(&file, b"short").unwrap();
        assert_eq!(std::fs::read(&file).unwrap(), b"short");
        let names: Vec<_> = std::fs::read_dir(tmp.path()).unwrap().collect();
        assert_eq!(names.len(), 1, "no temp file is left behind");
    }

    #[test]
    fn atomic_write_into_a_missing_folder_is_an_error_and_leaves_nothing() {
        let tmp = TempDir::new("atomic-missing");
        assert!(write_atomic(&tmp.path().join("no-such").join("f"), b"x").is_err());
        assert_eq!(std::fs::read_dir(tmp.path()).unwrap().count(), 0);
    }
}
