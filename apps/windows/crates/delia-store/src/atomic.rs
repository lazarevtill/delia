//! Whole-file writes that never leave a half-written file behind.

use serde::Deserialize;
use std::fs::{self, File};
use std::io::{self, Write};
use std::path::{Path, PathBuf};
use std::sync::LazyLock;
use std::sync::atomic::{AtomicU64, Ordering};
use std::time::Duration;

/// `shared/config/storage.json`, described in docs/architecture/storage.md.
#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct Config {
    held_attempts: u32,
    held_retry_ms: u64,
}

static CONFIG: LazyLock<Config> = LazyLock::new(|| {
    serde_json::from_str(include_str!(concat!(
        env!("CARGO_MANIFEST_DIR"),
        "/../../../../shared/config/storage.json"
    )))
    .expect("shared/config/storage.json is valid; a test parses it")
});

/// Makes each temp name unique, so two writers of one path never share a temp file.
static NEXT_TEMP: AtomicU64 = AtomicU64::new(0);

/// Writes `bytes` to a temp file in the same folder, flushes it to disk, then renames it over `path`.
pub fn write_atomic(path: &Path, bytes: &[u8]) -> io::Result<()> {
    let temp = temp_path(path)?;
    let written = (|| {
        let mut file = File::create(&temp)?;
        file.write_all(bytes)?;
        file.sync_all()?;
        drop(file);
        rename_retrying(&temp, path)
    })();
    if written.is_err() {
        let _ = fs::remove_file(&temp);
    }
    written
}

/// Renames `from` over `to`, waiting out another program that holds `to` for a moment.
/// A temp file beside `path`, `<name>.<process>.<n>.tmp`, which `remove_stale_temps` removes at the next launch.
pub(crate) fn temp_path(path: &Path) -> io::Result<PathBuf> {
    let name = path
        .file_name()
        .ok_or_else(|| io::Error::new(io::ErrorKind::InvalidInput, "the path has no file name"))?;
    let mut temp_name = name.to_os_string();
    temp_name.push(format!(
        ".{}.{}.tmp",
        std::process::id(),
        NEXT_TEMP.fetch_add(1, Ordering::Relaxed)
    ));
    Ok(path.with_file_name(temp_name))
}

fn rename_retrying(from: &Path, to: &Path) -> io::Result<()> {
    retrying(|| fs::rename(from, to))
}

/// Runs `op` on a file, waiting out another program that holds it for a moment, as a virus scanner, an indexer or a
/// backup tool does: `heldAttempts` tries, `heldRetryMs` apart.
pub(crate) fn retrying<T>(mut op: impl FnMut() -> io::Result<T>) -> io::Result<T> {
    let mut attempt = 1;
    loop {
        match op() {
            Ok(value) => return Ok(value),
            Err(e) if attempt < CONFIG.held_attempts && held(&e) => {
                std::thread::sleep(Duration::from_millis(CONFIG.held_retry_ms));
                attempt += 1;
            }
            Err(e) => return Err(e),
        }
    }
}

/// Access denied, a sharing violation or a lock violation: another program has the file open.
fn held(e: &io::Error) -> bool {
    cfg!(windows) && matches!(e.raw_os_error(), Some(5 | 32 | 33))
}

/// Removes the temp files `write_atomic` leaves when Delia is killed mid-write: `<name>.<pid>.<n>.tmp` in
/// `folder`. Delia runs once at a time, so at launch none of them is being written.
pub fn remove_stale_temps(folder: &Path) {
    let Ok(entries) = fs::read_dir(folder) else {
        return;
    };
    for entry in entries.flatten() {
        let name = entry.file_name().to_string_lossy().into_owned();
        if is_temp_name(&name) && entry.file_type().is_ok_and(|t| t.is_file()) {
            let _ = fs::remove_file(entry.path());
        }
    }
}

/// `<name>.<digits>.<digits>.tmp`, as `write_atomic` names its temp files.
fn is_temp_name(name: &str) -> bool {
    let Some(stem) = name.strip_suffix(".tmp") else {
        return false;
    };
    let mut parts = stem.rsplitn(3, '.');
    let digits =
        |p: Option<&str>| p.is_some_and(|p| !p.is_empty() && p.bytes().all(|b| b.is_ascii_digit()));
    digits(parts.next())
        && digits(parts.next())
        && parts.next().is_some_and(|rest| !rest.is_empty())
}

#[cfg(test)]
mod tests {
    use super::write_atomic;

    #[test]
    fn the_storage_config_parses() {
        assert!(super::CONFIG.held_attempts >= 1);
    }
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

    #[cfg(target_os = "linux")]
    #[test]
    fn linux_io_errors_are_not_windows_sharing_violations() {
        for code in [5, 32, 33] {
            assert!(!super::held(&std::io::Error::from_raw_os_error(code)));
        }
    }

    #[test]
    #[cfg(windows)]
    fn a_write_waits_out_another_program_holding_the_file() {
        use std::os::windows::fs::OpenOptionsExt;
        let tmp = TempDir::new("atomic-held");
        let file = tmp.path().join("note.json");
        write_atomic(&file, b"first").unwrap();
        // A scanner opens the file without letting anyone replace it, and lets go a moment later.
        let held = std::fs::OpenOptions::new()
            .read(true)
            .share_mode(0)
            .open(&file)
            .unwrap();
        let release = std::thread::spawn(move || {
            std::thread::sleep(std::time::Duration::from_millis(120));
            drop(held);
        });
        write_atomic(&file, b"second").unwrap();
        release.join().unwrap();
        assert_eq!(std::fs::read(&file).unwrap(), b"second");
    }

    #[test]
    fn stale_temp_files_of_a_killed_write_are_removed() {
        let tmp = TempDir::new("atomic-stale");
        let folder = tmp.path();
        for name in [
            "note.json.4242.7.tmp",
            "settings.json.1.0.tmp",
            "note.json",
            "model.onnx.part",
            "x.tmp",
        ] {
            std::fs::write(folder.join(name), b"x").unwrap();
        }
        super::remove_stale_temps(folder);
        let mut left: Vec<String> = std::fs::read_dir(folder)
            .unwrap()
            .map(|e| e.unwrap().file_name().to_string_lossy().into_owned())
            .collect();
        left.sort();
        assert_eq!(left, ["model.onnx.part", "note.json", "x.tmp"]);
    }

    #[test]
    fn atomic_write_into_a_missing_folder_is_an_error_and_leaves_nothing() {
        let tmp = TempDir::new("atomic-missing");
        assert!(write_atomic(&tmp.path().join("no-such").join("f"), b"x").is_err());
        assert_eq!(std::fs::read_dir(tmp.path()).unwrap().count(), 0);
    }
}
