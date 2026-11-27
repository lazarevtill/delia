//! The app's data folder: `%LOCALAPPDATA%\<identifier>`, never the roaming `%APPDATA%` (design 6.3).

use std::ffi::OsString;
use std::io;
use std::path::{Path, PathBuf};

/// The identifier is shared with every other module through `shared/config/app.json`.
const APP_CONFIG: &str = include_str!("../../../../../shared/config/app.json");

#[derive(Clone)]
pub struct DataDir {
    root: PathBuf,
}

impl DataDir {
    /// `%LOCALAPPDATA%\<identifier>`, created. A missing `LOCALAPPDATA` is an error.
    pub fn system() -> io::Result<DataDir> {
        DataDir::system_in(std::env::var_os("LOCALAPPDATA"))
    }

    /// Where `system` keeps the data folder, as it is: nothing is created or swept, for a reader beside the running app
    /// (mcp R2).
    pub fn system_path() -> io::Result<PathBuf> {
        DataDir::path_in(std::env::var_os("LOCALAPPDATA"))
    }

    fn system_in(local_app_data: Option<OsString>) -> io::Result<DataDir> {
        let dir = DataDir::at(DataDir::path_in(local_app_data)?)?;
        // The temp files of a settings or setup-state write cut short by a kill.
        crate::remove_stale_temps(dir.root());
        Ok(dir)
    }

    fn path_in(local_app_data: Option<OsString>) -> io::Result<PathBuf> {
        let base = local_app_data.filter(|v| !v.is_empty()).ok_or_else(|| {
            io::Error::new(
                io::ErrorKind::NotFound,
                "the LOCALAPPDATA environment variable is not set",
            )
        })?;
        let config: serde_json::Value = serde_json::from_str(APP_CONFIG)?;
        let identifier = config["identifier"].as_str().ok_or_else(|| {
            io::Error::new(
                io::ErrorKind::InvalidData,
                "shared/config/app.json has no identifier",
            )
        })?;
        Ok(PathBuf::from(base).join(identifier))
    }

    /// A data folder at `root`, created. For tests.
    pub fn at(root: PathBuf) -> io::Result<DataDir> {
        std::fs::create_dir_all(&root)?;
        Ok(DataDir { root })
    }

    pub fn root(&self) -> &Path {
        &self.root
    }
}

#[cfg(test)]
mod tests {
    use super::DataDir;
    use crate::tests::TempDir;
    use std::ffi::OsString;

    #[test]
    fn data_dir_under_unwritable_parent_is_an_error() {
        let tmp = TempDir::new("data-dir-file");
        let file = tmp.path().join("a-file");
        std::fs::write(&file, b"x").unwrap();
        assert!(DataDir::at(file.join("data")).is_err());
    }

    #[test]
    fn system_dir_is_the_identifier_under_local_app_data() {
        let tmp = TempDir::new("data-dir-system");
        let dir = DataDir::system_in(Some(OsString::from(tmp.path()))).unwrap();
        assert_eq!(dir.root(), tmp.path().join("cloud.lazarev.delia"));
        assert!(dir.root().is_dir());
    }

    #[test]
    fn missing_or_empty_local_app_data_is_an_error() {
        assert!(DataDir::system_in(None).is_err());
        assert!(DataDir::system_in(Some(OsString::new())).is_err());
    }
}
