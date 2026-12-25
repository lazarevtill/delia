//! The Windows `store` module: the only code that touches files and the clock (design 6.1 to 6.3).
//! The data folder, atomic writes, the saved setup state (docs/specs/setup.md, R7), the free space on a volume, and the
//! note file and the note store (docs/specs/note.md).

pub(crate) mod atomic;
pub mod collections_file;
mod data_dir;
mod disk;
mod json_file;
pub mod losses_file;
pub mod marks_file;
pub mod meeting_file;
pub mod note_file;
pub mod notes;
pub mod settings;
mod setup_state;
pub mod stop_file;
pub mod summary_file;
pub mod templates_file;
pub mod title_file;
pub mod vocabulary_file;

pub use atomic::{remove_stale_temps, write_atomic};
pub use data_dir::DataDir;
pub use disk::free_bytes;
pub use setup_state::{load_setup_state, save_setup_state};

/// Milliseconds since the Unix epoch. Pure rules take the time as a parameter; this is where it comes from.
pub fn now_ms() -> i64 {
    use std::time::{SystemTime, UNIX_EPOCH};
    match SystemTime::now().duration_since(UNIX_EPOCH) {
        Ok(since) => since.as_millis() as i64,
        Err(before) => -(before.duration().as_millis() as i64),
    }
}

#[cfg(test)]
mod tests {
    use super::now_ms;
    use std::path::{Path, PathBuf};

    /// A fresh folder under the system temp dir, removed on drop.
    pub(crate) struct TempDir(PathBuf);

    impl TempDir {
        pub(crate) fn new(name: &str) -> TempDir {
            let path =
                std::env::temp_dir().join(format!("delia-store-{}-{name}", std::process::id()));
            let _ = std::fs::remove_dir_all(&path);
            std::fs::create_dir_all(&path).unwrap();
            TempDir(path)
        }

        pub(crate) fn path(&self) -> &Path {
            &self.0
        }
    }

    impl Drop for TempDir {
        fn drop(&mut self) {
            let _ = std::fs::remove_dir_all(&self.0);
        }
    }

    #[test]
    fn now_ms_counts_milliseconds() {
        // 2023-11-14 in milliseconds; seconds would be a thousand times smaller.
        assert!(now_ms() > 1_700_000_000_000);
    }
}
