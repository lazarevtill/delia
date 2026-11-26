//! llama.cpp's server, shipped beside `delia.exe` as the Tauri resource folder `llama`
//! (docs/operations/build.md, The llama.cpp archive): the pinned zip from `LLAMA_SERVER_ARCHIVE_DIR`, the
//! allowlisted files out of it, and the VC++ runtime from the Build Tools, each refused unless its size and sha256
//! are the ones `shared/config/llama-server.json` pins. `build.rs` and `tests/llama_server.rs` compile this file.

use serde::Deserialize;
use sha2::{Digest, Sha256};
use std::collections::{BTreeMap, BTreeSet};
use std::fs;
use std::path::{Path, PathBuf};
use std::process::Command;

/// `shared/config/llama-server.json`.
#[derive(Deserialize)]
#[serde(deny_unknown_fields, rename_all = "camelCase")]
pub struct Config {
    pub archive: Archive,
    /// The files taken out of the zip, and nothing else of it.
    pub files: BTreeMap<String, Pin>,
    pub vc_runtime: VcRuntime,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
pub struct Archive {
    pub name: String,
    pub url: String,
    pub size: u64,
    pub sha256: String,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
pub struct VcRuntime {
    pub version: String,
    /// Copied from the Build Tools' `Microsoft.VC*.CRT` folder, as the zip's files import them.
    pub files: BTreeMap<String, Pin>,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
pub struct Pin {
    pub size: u64,
    pub sha256: String,
}

const CONFIG: &str = "shared/config/llama-server.json";

impl Config {
    /// Reads the config and refuses one whose names are not plain file names or whose hashes are not sha256.
    pub fn parse(text: &str) -> Result<Config, String> {
        let config: Config = serde_json::from_str(text).map_err(|e| format!("{CONFIG}: {e}"))?;
        let pins = config.files.iter().chain(&config.vc_runtime.files);
        for (name, sha256) in pins
            .map(|(name, pin)| (name.as_str(), &pin.sha256))
            .chain([(config.archive.name.as_str(), &config.archive.sha256)])
        {
            // A name reaches tar and a path join, so it must stay inside the folder.
            let plain =
                !name.is_empty() && !name.starts_with('.') && !name.contains(['/', '\\', ':']);
            if !plain {
                return Err(format!("{CONFIG}: {name:?} is not a plain file name"));
            }
            if sha256.len() != 64
                || !sha256
                    .bytes()
                    .all(|b| matches!(b, b'0'..=b'9' | b'a'..=b'f'))
            {
                return Err(format!(
                    "{CONFIG}: the sha256 of {name} is not 64 lowercase hex digits"
                ));
            }
        }
        if config.files.is_empty() {
            return Err(format!("{CONFIG}: files is empty"));
        }
        if let Some(name) = config
            .files
            .keys()
            .find(|n| config.vc_runtime.files.contains_key(*n))
        {
            return Err(format!(
                "{CONFIG}: {name} is both in files and in vcRuntime"
            ));
        }
        Ok(config)
    }

    fn pins(&self) -> BTreeMap<&str, &Pin> {
        self.files
            .iter()
            .chain(&self.vc_runtime.files)
            .map(|(n, p)| (n.as_str(), p))
            .collect()
    }
}

/// Makes `folder` hold exactly the pinned files, unless it holds them already. Only a missing folder is made, from
/// the zip in `archive_dir` and the VC++ runtime in the folder `crt` finds; an existing one that holds anything else,
/// or a file of another size or sha256, fails the build until it is removed.
pub fn stage(
    config: &Config,
    folder: &Path,
    archive_dir: Option<&Path>,
    crt: impl FnOnce() -> Result<PathBuf, String>,
) -> Result<(), String> {
    if !folder.exists() {
        let dir = archive_dir.ok_or_else(|| {
            format!(
                "LLAMA_SERVER_ARCHIVE_DIR is not set: download {} into a folder, check its sha256 and set the variable \
                 to that folder (docs/operations/build.md)",
                config.archive.url
            )
        })?;
        let zip = dir.join(&config.archive.name);
        check(&zip, config.archive.size, &config.archive.sha256)?;
        // Made beside the folder and renamed, so a stopped build never leaves a folder that looks done.
        let partial = folder.with_extension("partial");
        if partial.exists() {
            fs::remove_dir_all(&partial).map_err(|e| format!("{}: {e}", partial.display()))?;
        }
        fs::create_dir_all(&partial).map_err(|e| format!("{}: {e}", partial.display()))?;
        extract(&zip, &partial, config.files.keys())?;
        let crt = crt()?;
        for (name, pin) in &config.vc_runtime.files {
            let from = crt.join(name);
            check(&from, pin.size, &pin.sha256).map_err(|e| {
                format!(
                    "{e}; {CONFIG} pins the VC++ runtime {}",
                    config.vc_runtime.version
                )
            })?;
            fs::copy(&from, partial.join(name)).map_err(|e| format!("{}: {e}", from.display()))?;
        }
        verify(config, &partial)?;
        fs::rename(&partial, folder).map_err(|e| format!("{}: {e}", folder.display()))?;
    }
    verify(config, folder).map_err(|e| format!("{e}; remove {} and build again", folder.display()))
}

/// Takes exactly `names` out of the zip with Windows' own tar, which fails on a name the zip lacks.
fn extract<'a>(
    zip: &Path,
    into: &Path,
    names: impl Iterator<Item = &'a String>,
) -> Result<(), String> {
    let root = std::env::var_os("SystemRoot").ok_or("SystemRoot is not set")?;
    let out = Command::new(Path::new(&root).join("System32").join("tar.exe"))
        .arg("-xf")
        .arg(zip)
        .arg("-C")
        .arg(into)
        .args(names)
        .output()
        .map_err(|e| format!("tar.exe: {e}"))?;
    if out.status.success() {
        Ok(())
    } else {
        Err(format!(
            "{}: {}",
            zip.display(),
            String::from_utf8_lossy(&out.stderr).trim()
        ))
    }
}

/// The folder holds the pinned files and nothing else.
fn verify(config: &Config, folder: &Path) -> Result<(), String> {
    let pins = config.pins();
    let mut found = BTreeSet::new();
    for entry in fs::read_dir(folder).map_err(|e| format!("{}: {e}", folder.display()))? {
        let name = entry
            .map_err(|e| format!("{}: {e}", folder.display()))?
            .file_name();
        let name = name.to_string_lossy().into_owned();
        if !pins.contains_key(name.as_str()) {
            return Err(format!(
                "{} holds {name}, which {CONFIG} does not list",
                folder.display()
            ));
        }
        found.insert(name);
    }
    for (name, pin) in pins {
        if !found.contains(name) {
            return Err(format!("{} lacks {name}", folder.display()));
        }
        check(&folder.join(name), pin.size, &pin.sha256)?;
    }
    Ok(())
}

/// The file has the pinned size and sha256.
fn check(path: &Path, size: u64, sha256: &str) -> Result<(), String> {
    let bytes = fs::read(path).map_err(|e| format!("{}: {e}", path.display()))?;
    let found: String = Sha256::digest(&bytes)
        .iter()
        .map(|b| format!("{b:02x}"))
        .collect();
    if bytes.len() as u64 == size && found == sha256 {
        Ok(())
    } else {
        Err(format!(
            "{}: {} bytes, sha256 {found}, but {CONFIG} pins {size} bytes, sha256 {sha256}",
            path.display(),
            bytes.len()
        ))
    }
}
