//! The build's llama.cpp folder (docs/operations/build.md, The llama.cpp archive): it holds exactly the pinned files,
//! the VC++ runtime from Microsoft's redistributable no older than the config's floor, and a wrong hash, a missing
//! file, an extra one or an older runtime fails the build.
#![cfg(windows)]

#[path = "../build/llama_server.rs"]
mod llama_server;

use llama_server::{Config, stage};
use serde_json::{Value, json};
use sha2::{Digest, Sha256};
use std::collections::BTreeSet;
use std::fs;
use std::path::{Path, PathBuf};
use std::process::Command;

fn sha256(bytes: &[u8]) -> String {
    Sha256::digest(bytes)
        .iter()
        .map(|b| format!("{b:02x}"))
        .collect()
}

fn pin(body: &[u8]) -> Value {
    json!({"size": body.len(), "sha256": sha256(body)})
}

fn system32(program: &str) -> PathBuf {
    Path::new(&std::env::var_os("SystemRoot").unwrap())
        .join("System32")
        .join(program)
}

/// A runtime DLL as far as the build reads one: bytes with a version resource of `version`.
fn runtime(version: [u16; 4]) -> Vec<u8> {
    let mut bytes = b"runtime\0".to_vec();
    bytes.extend(
        "VS_VERSION_INFO\0"
            .encode_utf16()
            .flat_map(u16::to_le_bytes),
    );
    bytes.extend([0, 0]); // the padding to a 4-byte boundary before VS_FIXEDFILEINFO
    let [a, b, c, d] = version.map(u32::from);
    for word in [0xFEEF_04BD, 0x0001_0000, a << 16 | b, c << 16 | d] {
        bytes.extend(u32::to_le_bytes(word));
    }
    bytes
}

/// Windows' makecab packs `file` of `dir` into the cabinet `cab` in `dir`.
fn makecab(dir: &Path, file: &str, cab: &str) {
    let made = Command::new(system32("makecab.exe"))
        .current_dir(dir)
        .args([file, cab])
        .output()
        .unwrap();
    assert!(made.status.success(), "{made:?}");
}

/// A WiX Burn bundle as far as the build reads one: a PE header with a `.wixburn` section whose second container,
/// the attached one, is `container`, placed after the bundle's original signature.
fn bundle(container: &[u8]) -> Vec<u8> {
    let mut exe = vec![0; 0x200];
    exe[..2].copy_from_slice(b"MZ");
    exe[0x3c..0x40].copy_from_slice(&0x40u32.to_le_bytes());
    exe[0x40..0x44].copy_from_slice(b"PE\0\0");
    exe[0x46..0x48].copy_from_slice(&1u16.to_le_bytes()); // one section, no optional header
    exe[0x58..0x60].copy_from_slice(b".wixburn");
    exe[0x6c..0x70].copy_from_slice(&0x100u32.to_le_bytes()); // its raw data
    // Magic, version, then after the bundle id's 16 bytes: stub size, checksum, the original signature's offset and
    // size (the attached container follows it, at 0x200), format, container count and the containers' sizes.
    let size = container.len() as u32;
    let words = [0x00f1_4300, 2, 0x100, 0, 0x1e0, 0x20, 1, 2, 0, size];
    for (i, word) in words.into_iter().enumerate() {
        let at = 0x100 + 4 * i + if i >= 2 { 16 } else { 0 };
        exe[at..at + 4].copy_from_slice(&word.to_le_bytes());
    }
    exe.extend(container);
    exe
}

/// A folder removed at the end of the test: `archive\test.zip` with `server.exe`, `a.dll` and `tool.exe`, and
/// `redist\redist.exe`, whose attached container holds the cabinet `a4` with `vcruntime140.dll_amd64`.
struct Scratch(PathBuf);

impl Drop for Scratch {
    fn drop(&mut self) {
        let _ = fs::remove_dir_all(&self.0);
    }
}

impl Scratch {
    /// The folder and a config that ships `server.exe`, `a.dll` and the runtime of `version`, not `tool.exe`, with
    /// a floor of 14.51.
    fn new(name: &str, version: [u16; 4]) -> (Scratch, Value) {
        let root = std::env::temp_dir().join(format!("delia-llama-{}-{name}", std::process::id()));
        let _ = fs::remove_dir_all(&root);
        let (files, archive, redist) = (
            root.join("files"),
            root.join("archive"),
            root.join("redist"),
        );
        for dir in [&files, &archive, &redist] {
            fs::create_dir_all(dir).unwrap();
        }
        for (name, body) in [
            ("server.exe", "server"),
            ("a.dll", "a"),
            ("tool.exe", "tool"),
        ] {
            fs::write(files.join(name), body).unwrap();
        }
        let zip = archive.join("test.zip");
        let zipped = Command::new(system32("tar.exe"))
            .arg("-a")
            .arg("-cf")
            .arg(&zip)
            .arg("-C")
            .arg(&files)
            .args(["server.exe", "a.dll", "tool.exe"])
            .status()
            .unwrap();
        assert!(zipped.success());
        let zip = fs::read(&zip).unwrap();
        let dll = runtime(version);
        fs::write(files.join("vcruntime140.dll_amd64"), &dll).unwrap();
        makecab(&files, "vcruntime140.dll_amd64", "a4");
        makecab(&files, "a4", "attached.cab");
        let exe = bundle(&fs::read(files.join("attached.cab")).unwrap());
        fs::write(redist.join("redist.exe"), &exe).unwrap();
        let config = json!({
            "archive": {
                "name": "test.zip",
                "url": "https://example.org/test.zip",
                "size": zip.len(),
                "sha256": sha256(&zip),
            },
            "files": {"server.exe": pin(b"server"), "a.dll": pin(b"a")},
            "vcRuntime": {
                "minVersion": "14.51",
                "version": "14.52.37029.0",
                "redist": {
                    "name": "redist.exe",
                    "url": "https://example.org/redist.exe",
                    "size": exe.len(),
                    "sha256": sha256(&exe),
                    "cabinet": "a4",
                    "memberSuffix": "_amd64",
                },
                "files": {"vcruntime140.dll": pin(&dll)},
            },
        });
        (Scratch(root), config)
    }

    fn folder(&self) -> PathBuf {
        self.0.join("llama")
    }

    fn stage(&self, config: &Value) -> Result<(), String> {
        let config = Config::parse(&config.to_string())?;
        let (archive, redist) = (self.0.join("archive"), self.0.join("redist"));
        stage(&config, &self.folder(), Some(&archive), Some(&redist))
    }

    fn listing(&self) -> BTreeSet<String> {
        fs::read_dir(self.folder())
            .unwrap()
            .map(|e| e.unwrap().file_name().into_string().unwrap())
            .collect()
    }
}

const NEW: [u16; 4] = [14, 52, 37029, 0];

#[test]
fn the_folder_holds_exactly_the_pinned_files() {
    let (s, config) = Scratch::new("exact", NEW);
    s.stage(&config).unwrap();
    let names = ["a.dll", "server.exe", "vcruntime140.dll"];
    assert_eq!(s.listing(), BTreeSet::from(names.map(String::from)));
    assert_eq!(fs::read(s.folder().join("a.dll")).unwrap(), b"a");
    assert_eq!(
        fs::read(s.folder().join("vcruntime140.dll")).unwrap(),
        runtime(NEW)
    );
    assert!(!s.0.join("llama.partial").exists());
    // A folder that holds them already needs neither the zip nor the redistributable.
    let config = Config::parse(&config.to_string()).unwrap();
    stage(&config, &s.folder(), None, None).unwrap();
}

#[test]
fn an_archive_of_another_hash_is_refused() {
    let (s, mut config) = Scratch::new("archive", NEW);
    config["archive"]["sha256"] = json!(sha256(b"another"));
    let error = s.stage(&config).unwrap_err();
    assert!(
        error.contains("test.zip") && error.contains("pins"),
        "{error}"
    );
    assert!(!s.folder().exists());
}

#[test]
fn a_file_the_archive_lacks_is_refused() {
    let (s, mut config) = Scratch::new("lacks", NEW);
    config["files"]["b.dll"] = pin(b"b");
    let error = s.stage(&config).unwrap_err();
    assert!(error.contains("b.dll"), "{error}");
    assert!(!s.folder().exists());
}

#[test]
fn a_file_of_another_hash_is_refused() {
    let (s, mut config) = Scratch::new("file", NEW);
    config["files"]["a.dll"] = pin(b"not a");
    let error = s.stage(&config).unwrap_err();
    assert!(error.contains("a.dll") && error.contains("pins"), "{error}");
    assert!(!s.folder().exists());
}

#[test]
fn a_redistributable_of_another_hash_is_refused() {
    let (s, mut config) = Scratch::new("redist", NEW);
    config["vcRuntime"]["redist"]["sha256"] = json!(sha256(b"another"));
    let error = s.stage(&config).unwrap_err();
    assert!(
        error.contains("redist.exe") && error.contains("pins"),
        "{error}"
    );
    assert!(!s.folder().exists());
}

#[test]
fn a_runtime_the_redistributable_lacks_is_refused() {
    let (s, mut config) = Scratch::new("redist-lacks", NEW);
    config["vcRuntime"]["files"]["msvcp140.dll"] = pin(b"msvcp");
    let error = s.stage(&config).unwrap_err();
    assert!(error.contains("msvcp140.dll_amd64"), "{error}");
    assert!(!s.folder().exists());
}

#[test]
fn another_vc_runtime_is_refused() {
    let (s, mut config) = Scratch::new("runtime", NEW);
    config["vcRuntime"]["files"]["vcruntime140.dll"] = pin(&runtime([14, 52, 37030, 0]));
    let error = s.stage(&config).unwrap_err();
    assert!(error.contains("VC++ runtime 14.52.37029.0"), "{error}");
    assert!(!s.folder().exists());
}

#[test]
fn a_runtime_older_than_the_floor_is_refused_even_when_pinned() {
    let (s, config) = Scratch::new("older", [14, 44, 35211, 0]);
    let error = s.stage(&config).unwrap_err();
    assert!(
        error.contains("14.44.35211.0") && error.contains("14.51"),
        "{error}"
    );
    assert!(!s.folder().exists());
}

#[test]
fn an_extra_missing_or_changed_file_in_the_folder_is_refused() {
    let (s, config) = Scratch::new("folder", NEW);
    s.stage(&config).unwrap();
    fs::write(s.folder().join("tool.exe"), "tool").unwrap();
    let error = s.stage(&config).unwrap_err();
    assert!(
        error.contains("tool.exe") && error.contains("remove"),
        "{error}"
    );
    fs::remove_file(s.folder().join("tool.exe")).unwrap();
    fs::write(s.folder().join("a.dll"), "b").unwrap();
    let error = s.stage(&config).unwrap_err();
    assert!(error.contains("a.dll") && error.contains("pins"), "{error}");
    fs::remove_file(s.folder().join("a.dll")).unwrap();
    let error = s.stage(&config).unwrap_err();
    assert!(error.contains("lacks a.dll"), "{error}");
}

#[test]
fn without_either_variable_no_folder_is_made() {
    let (s, config) = Scratch::new("variable", NEW);
    let config = Config::parse(&config.to_string()).unwrap();
    let (archive, redist) = (s.0.join("archive"), s.0.join("redist"));
    let error = stage(&config, &s.folder(), None, Some(&redist)).unwrap_err();
    assert!(error.contains("LLAMA_SERVER_ARCHIVE_DIR"), "{error}");
    let error = stage(&config, &s.folder(), Some(&archive), None).unwrap_err();
    assert!(error.contains("VC_REDIST_DIR"), "{error}");
    assert!(!s.folder().exists());
}

#[test]
fn a_name_outside_the_folder_a_bad_hash_or_a_bad_floor_is_refused() {
    let (_s, config) = Scratch::new("names", NEW);
    for name in [r"..\a.dll", "sub/a.dll", "C:a.dll", ".."] {
        let mut bad = config.clone();
        bad["files"][name] = pin(b"a");
        assert!(Config::parse(&bad.to_string()).is_err(), "{name}");
    }
    for (key, value) in [
        ("cabinet", r"..\a4"),
        ("memberSuffix", r"\x"),
        ("name", "sub/r.exe"),
    ] {
        let mut bad = config.clone();
        bad["vcRuntime"]["redist"][key] = json!(value);
        assert!(Config::parse(&bad.to_string()).is_err(), "{key}");
    }
    let mut bad = config.clone();
    bad["files"]["a.dll"]["sha256"] = json!(sha256(b"a").to_uppercase());
    assert!(Config::parse(&bad.to_string()).is_err());
    let mut bad = config.clone();
    bad["vcRuntime"]["files"]["a.dll"] = pin(b"a");
    assert!(Config::parse(&bad.to_string()).is_err());
    for floor in ["", "14", "14.x", "14.51.0.0.1"] {
        let mut bad = config.clone();
        bad["vcRuntime"]["minVersion"] = json!(floor);
        assert!(Config::parse(&bad.to_string()).is_err(), "{floor}");
    }
}

#[test]
fn the_shipped_config_takes_only_the_server_its_libraries_and_a_new_enough_runtime() {
    let config =
        Config::parse(include_str!("../../../../shared/config/llama-server.json")).unwrap();
    assert!(
        config
            .archive
            .url
            .ends_with(&format!("/{}", config.archive.name))
    );
    assert!(config.files.contains_key("llama-server.exe"));
    for name in config.files.keys() {
        assert!(
            name == "llama-server.exe" || name.ends_with(".dll"),
            "{name}"
        );
        assert!(!name.contains("rpc") && !name.contains("connect"), "{name}");
    }
    let runtime = &config.vc_runtime;
    let names: Vec<_> = runtime.files.keys().map(String::as_str).collect();
    assert_eq!(
        names,
        ["msvcp140.dll", "vcruntime140.dll", "vcruntime140_1.dll"]
    );
    let redist = &runtime.redist;
    assert!(
        redist
            .url
            .starts_with("https://download.visualstudio.microsoft.com/")
    );
    assert!(redist.url.ends_with(&format!("/{}", redist.name)));
    // The floor is ggml-vulkan.dll's MSVC 14.51; the pinned files are no older.
    assert_eq!(runtime.min_version, "14.51");
    let [major, minor] = [0, 1].map(|i| runtime.version.split('.').nth(i).unwrap());
    assert!((major.parse::<u16>().unwrap(), minor.parse::<u16>().unwrap()) >= (14, 51));
}
