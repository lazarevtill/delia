//! llama.cpp's server, shipped beside `delia.exe` as the Tauri resource folder `llama`
//! (docs/operations/build.md, The llama.cpp archive): the allowlisted files of the pinned zip in
//! `LLAMA_SERVER_ARCHIVE_DIR`, and the VC++ runtime they import, out of Microsoft's pinned redistributable in
//! `VC_REDIST_DIR`, each refused unless its size and sha256 are the ones `shared/config/llama-server.json` pins, and
//! the runtime also when its version is below the config's floor. `build.rs` and `tests/llama_server.rs` compile
//! this file.

use serde::Deserialize;
use sha2::{Digest, Sha256};
use std::collections::{BTreeMap, BTreeSet};
use std::fs;
use std::path::Path;
use std::process::Command;

/// `shared/config/llama-server.json`.
#[derive(Deserialize)]
#[serde(deny_unknown_fields, rename_all = "camelCase")]
pub struct Config {
    pub archive: Archive,
    /// The files taken out of the zip, and nothing else of it.
    pub files: BTreeMap<String, Pin>,
    pub vc_runtime: VcRuntime,
    /// How the app starts the program, which the build does not read (`src/local_engine.rs`).
    #[serde(rename = "run", default)]
    _run: serde::de::IgnoredAny,
    /// When the app downloads the file the program writes with, which the build does not read either.
    #[serde(rename = "download", default)]
    _download: serde::de::IgnoredAny,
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
#[serde(deny_unknown_fields, rename_all = "camelCase")]
pub struct VcRuntime {
    /// The oldest file version shipped: the newest MSVC toolset among the zip's files, as Microsoft supports a
    /// runtime only that new or newer.
    pub min_version: String,
    pub version: String,
    pub redist: Redist,
    /// Taken out of the redistributable, as the zip's files import them.
    pub files: BTreeMap<String, Pin>,
}

/// Microsoft's Visual C++ Redistributable, a WiX Burn bundle: its attached container holds `cabinet`, which holds
/// each runtime file as its name and `member_suffix`.
#[derive(Deserialize)]
#[serde(deny_unknown_fields, rename_all = "camelCase")]
pub struct Redist {
    pub name: String,
    pub url: String,
    pub size: u64,
    pub sha256: String,
    pub cabinet: String,
    pub member_suffix: String,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
pub struct Pin {
    pub size: u64,
    pub sha256: String,
}

const CONFIG: &str = "shared/config/llama-server.json";

impl Config {
    /// Reads the config and refuses one whose names are not plain file names, whose hashes are not sha256 or whose
    /// floor is not a version.
    pub fn parse(text: &str) -> Result<Config, String> {
        let config: Config = serde_json::from_str(text).map_err(|e| format!("{CONFIG}: {e}"))?;
        let runtime = &config.vc_runtime;
        let pins = config.files.iter().chain(&runtime.files);
        for (name, sha256) in pins
            .map(|(name, pin)| (name.as_str(), &pin.sha256))
            .chain([(config.archive.name.as_str(), &config.archive.sha256)])
            .chain([(runtime.redist.name.as_str(), &runtime.redist.sha256)])
        {
            if !plain(name) {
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
        let suffix = &runtime.redist.member_suffix;
        if !plain(&runtime.redist.cabinet) || !plain(&format!("x{suffix}")) {
            return Err(format!(
                "{CONFIG}: the redistributable's cabinet or member suffix is not a plain name"
            ));
        }
        if version(&runtime.min_version).is_none() {
            return Err(format!(
                "{CONFIG}: minVersion {:?} is not a version",
                runtime.min_version
            ));
        }
        if config.files.is_empty() {
            return Err(format!("{CONFIG}: files is empty"));
        }
        if let Some(name) = config.files.keys().find(|n| runtime.files.contains_key(*n)) {
            return Err(format!(
                "{CONFIG}: {name} is both in files and in vcRuntime"
            ));
        }
        Ok(config)
    }
}

/// A name reaches tar and a path join, so it must stay inside the folder.
fn plain(name: &str) -> bool {
    !name.is_empty() && !name.starts_with('.') && !name.contains(['/', '\\', ':'])
}

/// `major.minor`, with up to two more parts, as four numbers.
fn version(text: &str) -> Option<[u16; 4]> {
    let parts: Vec<u16> = text
        .split('.')
        .map(|p| p.parse().ok())
        .collect::<Option<_>>()?;
    let mut four = [0; 4];
    four.get_mut(..parts.len())?.copy_from_slice(&parts);
    (parts.len() >= 2).then_some(four)
}

/// Makes `folder` hold exactly the pinned files, unless it holds them already. Only a missing folder is made, from
/// the zip in `archive_dir` and the redistributable in `redist_dir`; an existing one that holds anything else, a file
/// of another size or sha256, or an older runtime than the floor, fails the build until it is removed.
pub fn stage(
    config: &Config,
    folder: &Path,
    archive_dir: Option<&Path>,
    redist_dir: Option<&Path>,
) -> Result<(), String> {
    if !folder.exists() {
        let unset = |variable: &str, url: &str| {
            format!(
                "{variable} is not set: download {url} into a folder, check its sha256 and set the variable to \
                 that folder (docs/operations/build.md)"
            )
        };
        let (archive, redist) = (&config.archive, &config.vc_runtime.redist);
        let zip = archive_dir
            .ok_or_else(|| unset("LLAMA_SERVER_ARCHIVE_DIR", &archive.url))?
            .join(&archive.name);
        let exe = redist_dir
            .ok_or_else(|| unset("VC_REDIST_DIR", &redist.url))?
            .join(&redist.name);
        check(&zip, archive.size, &archive.sha256)?;
        let bundle = check(&exe, redist.size, &redist.sha256)?;
        // Made beside the folder and renamed, so a stopped build never leaves a folder that looks done.
        let partial = folder.with_extension("partial");
        if partial.exists() {
            fs::remove_dir_all(&partial).map_err(|e| format!("{}: {e}", partial.display()))?;
        }
        let work = partial.join("redist");
        fs::create_dir_all(&work).map_err(|e| format!("{}: {e}", work.display()))?;
        extract(&zip, &partial, config.files.keys())?;
        let attached = attached_container(&bundle)
            .ok_or_else(|| format!("{}: no WiX Burn attached container", exe.display()))?;
        let cab = work.join("attached.cab");
        fs::write(&cab, attached).map_err(|e| format!("{}: {e}", cab.display()))?;
        extract(&cab, &work, [&redist.cabinet].into_iter())?;
        let members: Vec<String> = config
            .vc_runtime
            .files
            .keys()
            .map(|n| format!("{n}{}", redist.member_suffix))
            .collect();
        extract(&work.join(&redist.cabinet), &work, members.iter())?;
        for (name, member) in config.vc_runtime.files.keys().zip(&members) {
            fs::rename(work.join(member), partial.join(name))
                .map_err(|e| format!("{member}: {e}"))?;
        }
        fs::remove_dir_all(&work).map_err(|e| format!("{}: {e}", work.display()))?;
        verify(config, &partial)?;
        fs::rename(&partial, folder).map_err(|e| format!("{}: {e}", folder.display()))?;
    }
    verify(config, folder).map_err(|e| format!("{e}; remove {} and build again", folder.display()))
}

/// The first attached container of a WiX Burn bundle: its `.wixburn` section says it starts right after the bundle's
/// original signature and gives its size.
fn attached_container(exe: &[u8]) -> Option<&[u8]> {
    let word = |at: usize| Some(u32::from_le_bytes(exe.get(at..at + 4)?.try_into().ok()?) as usize);
    let half = |at: usize| Some(u16::from_le_bytes(exe.get(at..at + 2)?.try_into().ok()?) as usize);
    let pe = word(0x3c)?;
    let table = pe + 24 + half(pe + 20)?;
    let section = (0..half(pe + 6)?)
        .map(|i| table + 40 * i)
        .find(|&s| exe.get(s..s + 8) == Some(b".wixburn"))?;
    let burn = word(section + 20)?;
    // magic, version, the bundle id, stub size, checksum, signature offset and size, format, count, sizes
    if word(burn)? != 0x00f1_4300 || word(burn + 44)? < 2 {
        return None;
    }
    let start = word(burn + 32)? + word(burn + 36)?;
    exe.get(start..start + word(burn + 52)?)
}

/// The file version of a PE file's version resource: the `VS_FIXEDFILEINFO` after its `VS_VERSION_INFO` key.
fn file_version(bytes: &[u8]) -> Option<[u16; 4]> {
    let key: Vec<u8> = "VS_VERSION_INFO"
        .encode_utf16()
        .flat_map(u16::to_le_bytes)
        .collect();
    let after = bytes.windows(key.len()).position(|w| w == key)? + key.len();
    let near = bytes.get(after..(after + 64).min(bytes.len()))?;
    let fixed = after
        + near
            .windows(4)
            .position(|w| w == 0xFEEF_04BDu32.to_le_bytes())?;
    let word = |at: usize| Some(u32::from_le_bytes(bytes.get(at..at + 4)?.try_into().ok()?));
    let (high, low) = (word(fixed + 8)?, word(fixed + 12)?);
    Some([
        (high >> 16) as u16,
        high as u16,
        (low >> 16) as u16,
        low as u16,
    ])
}

/// Takes exactly `names` out of the zip or cabinet with Windows' own tar, which fails on a name it lacks.
fn extract<'a>(
    archive: &Path,
    into: &Path,
    names: impl Iterator<Item = &'a String>,
) -> Result<(), String> {
    let root = std::env::var_os("SystemRoot").ok_or("SystemRoot is not set")?;
    let out = Command::new(Path::new(&root).join("System32").join("tar.exe"))
        .arg("-xf")
        .arg(archive)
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
            archive.display(),
            String::from_utf8_lossy(&out.stderr).trim()
        ))
    }
}

/// The folder holds the pinned files and nothing else, and a runtime no older than the floor.
fn verify(config: &Config, folder: &Path) -> Result<(), String> {
    let runtime = &config.vc_runtime;
    let mut found = BTreeSet::new();
    for entry in fs::read_dir(folder).map_err(|e| format!("{}: {e}", folder.display()))? {
        let name = entry
            .map_err(|e| format!("{}: {e}", folder.display()))?
            .file_name();
        let name = name.to_string_lossy().into_owned();
        if !config.files.contains_key(&name) && !runtime.files.contains_key(&name) {
            return Err(format!(
                "{} holds {name}, which {CONFIG} does not list",
                folder.display()
            ));
        }
        found.insert(name);
    }
    if let Some(name) = config
        .files
        .keys()
        .chain(runtime.files.keys())
        .find(|n| !found.contains(*n))
    {
        return Err(format!("{} lacks {name}", folder.display()));
    }
    for (name, pin) in &config.files {
        check(&folder.join(name), pin.size, &pin.sha256)?;
    }
    let floor = version(&runtime.min_version).ok_or("minVersion is checked by Config::parse")?;
    for (name, pin) in &runtime.files {
        let path = folder.join(name);
        let bytes = check(&path, pin.size, &pin.sha256)
            .map_err(|e| format!("{e}; {CONFIG} pins the VC++ runtime {}", runtime.version))?;
        let found = file_version(&bytes)
            .ok_or_else(|| format!("{}: no version resource", path.display()))?;
        if found < floor {
            let found = found.map(|n| n.to_string()).join(".");
            return Err(format!(
                "{}: version {found}, older than {CONFIG}'s minVersion {}",
                path.display(),
                runtime.min_version
            ));
        }
    }
    Ok(())
}

/// The file's bytes, when it has the pinned size and sha256.
fn check(path: &Path, size: u64, sha256: &str) -> Result<Vec<u8>, String> {
    let bytes = fs::read(path).map_err(|e| format!("{}: {e}", path.display()))?;
    let found: String = Sha256::digest(&bytes)
        .iter()
        .map(|b| format!("{b:02x}"))
        .collect();
    if bytes.len() as u64 == size && found == sha256 {
        Ok(bytes)
    } else {
        Err(format!(
            "{}: {} bytes, sha256 {found}, but {CONFIG} pins {size} bytes, sha256 {sha256}",
            path.display(),
            bytes.len()
        ))
    }
}
