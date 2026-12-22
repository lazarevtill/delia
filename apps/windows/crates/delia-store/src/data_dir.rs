//! The app's data folder: LOCALAPPDATA on Windows (design 6.3), XDG data on Linux
//! (docs/platforms/linux.md). The identifier always comes from shared config.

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
    /// The platform's data folder, created; an absent or invalid base is an error.
    pub fn system() -> io::Result<DataDir> {
        Self::open_system_path(Self::system_path()?)
    }

    /// Where `system` keeps the data folder, as it is: nothing is created or swept, for a reader beside the running app
    /// (mcp R2).
    pub fn system_path() -> io::Result<PathBuf> {
        #[cfg(windows)]
        let base = Self::windows_base(std::env::var_os("LOCALAPPDATA"))?;
        #[cfg(target_os = "linux")]
        let base = Self::linux_base(std::env::var_os("XDG_DATA_HOME"), std::env::var_os("HOME"))?;
        Self::under(base)
    }

    fn open_system_path(path: PathBuf) -> io::Result<DataDir> {
        let dir = DataDir::at(path)?;
        // The temp files of a settings or setup-state write cut short by a kill.
        crate::remove_stale_temps(dir.root());
        Ok(dir)
    }

    #[cfg(any(windows, test))]
    fn windows_base(local_app_data: Option<OsString>) -> io::Result<PathBuf> {
        local_app_data
            .filter(|v| !v.is_empty())
            .map(PathBuf::from)
            .ok_or_else(|| {
                io::Error::new(
                    io::ErrorKind::NotFound,
                    "the LOCALAPPDATA environment variable is not set",
                )
            })
    }

    /// XDG ignores relative paths. Never use the working directory as a fallback.
    #[cfg(target_os = "linux")]
    fn linux_base(xdg: Option<OsString>, home: Option<OsString>) -> io::Result<PathBuf> {
        if let Some(base) = xdg.map(PathBuf::from).filter(|p| p.is_absolute()) {
            return Ok(base);
        }
        let home = home
            .map(PathBuf::from)
            .filter(|p| p.is_absolute())
            .ok_or_else(|| {
                io::Error::new(
                    io::ErrorKind::NotFound,
                    "neither XDG_DATA_HOME nor HOME is an absolute path",
                )
            })?;
        // The standard's default, not an app-specific setting.
        Ok(home.join(".local/share"))
    }

    fn under(base: PathBuf) -> io::Result<PathBuf> {
        let config: serde_json::Value = serde_json::from_str(APP_CONFIG)?;
        let identifier = config["identifier"].as_str().ok_or_else(|| {
            io::Error::new(
                io::ErrorKind::InvalidData,
                "shared/config/app.json has no identifier",
            )
        })?;
        Ok(base.join(identifier))
    }

    /// A data folder at `root`, created. For tests.
    pub fn at(root: PathBuf) -> io::Result<DataDir> {
        #[cfg(target_os = "linux")]
        {
            use std::os::unix::fs::DirBuilderExt;
            std::fs::DirBuilder::new()
                .recursive(true)
                .mode(0o700)
                .create(&root)?;
        }
        #[cfg(not(target_os = "linux"))]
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
        let path = DataDir::under(DataDir::windows_base(Some(OsString::from(tmp.path()))).unwrap())
            .unwrap();
        let dir = DataDir::open_system_path(path).unwrap();
        assert_eq!(dir.root(), tmp.path().join("cloud.lazarev.delia"));
        assert!(dir.root().is_dir());
    }

    #[test]
    fn missing_or_empty_local_app_data_is_an_error() {
        assert!(DataDir::windows_base(None).is_err());
        assert!(DataDir::windows_base(Some(OsString::new())).is_err());
    }

    #[cfg(target_os = "linux")]
    #[test]
    fn linux_uses_absolute_xdg_else_home_without_creating_a_readers_folder() {
        let tmp = TempDir::new("data-dir-xdg");
        let xdg = tmp.path().join("xdg");
        let home = tmp.path().join("home");
        assert_eq!(
            DataDir::linux_base(Some(xdg.clone().into()), None).unwrap(),
            xdg
        );
        for invalid in [None, Some(OsString::new()), Some("relative".into())] {
            let base = DataDir::linux_base(invalid, Some(home.clone().into())).unwrap();
            assert_eq!(base, home.join(".local/share"));
            assert!(!DataDir::under(base).unwrap().exists());
        }
        for invalid in [None, Some(OsString::new()), Some("relative".into())] {
            assert!(DataDir::linux_base(None, invalid).is_err());
        }
    }

    #[cfg(target_os = "linux")]
    #[test]
    fn new_linux_data_folders_are_private_and_system_open_cleans_its_stale_temps() {
        use std::os::unix::fs::PermissionsExt;
        let tmp = TempDir::new("data-dir-private");
        let root = tmp.path().join("data");
        DataDir::at(root.clone()).unwrap();
        assert_eq!(
            std::fs::metadata(&root).unwrap().permissions().mode() & 0o077,
            0
        );
        std::fs::write(root.join("settings.json.42.0.tmp"), b"unfinished").unwrap();
        std::fs::write(root.join("settings.json"), b"{}").unwrap();
        DataDir::open_system_path(root.clone()).unwrap();
        assert!(!root.join("settings.json.42.0.tmp").exists());
        assert_eq!(std::fs::read(root.join("settings.json")).unwrap(), b"{}");
    }
}
