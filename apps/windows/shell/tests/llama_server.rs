//! The build's llama.cpp folder (docs/operations/build.md, The llama.cpp archive): it holds exactly the pinned files,
//! and a wrong hash, a missing file or an extra one fails the build.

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

fn pin(body: &str) -> Value {
    json!({"size": body.len(), "sha256": sha256(body.as_bytes())})
}

/// A folder removed at the end of the test: `archive\test.zip` with `server.exe`, `a.dll` and `tool.exe`, and
/// `crt\vcruntime140.dll`.
struct Scratch(PathBuf);

impl Drop for Scratch {
    fn drop(&mut self) {
        let _ = fs::remove_dir_all(&self.0);
    }
}

impl Scratch {
    /// The folder and a config that ships `server.exe`, `a.dll` and the runtime, and not `tool.exe`.
    fn new(name: &str) -> (Scratch, Value) {
        let root = std::env::temp_dir().join(format!("delia-llama-{}-{name}", std::process::id()));
        let _ = fs::remove_dir_all(&root);
        let (files, archive, crt) = (root.join("files"), root.join("archive"), root.join("crt"));
        for dir in [&files, &archive, &crt] {
            fs::create_dir_all(dir).unwrap();
        }
        for (name, body) in [
            ("server.exe", "server"),
            ("a.dll", "a"),
            ("tool.exe", "tool"),
        ] {
            fs::write(files.join(name), body).unwrap();
        }
        fs::write(crt.join("vcruntime140.dll"), "runtime").unwrap();
        let tar = Path::new(&std::env::var_os("SystemRoot").unwrap()).join(r"System32\tar.exe");
        let zip = archive.join("test.zip");
        let zipped = Command::new(tar)
            .arg("-a")
            .arg("-cf")
            .arg(&zip)
            .arg("-C")
            .arg(&files)
            .args(["server.exe", "a.dll", "tool.exe"])
            .status()
            .unwrap();
        assert!(zipped.success());
        let bytes = fs::read(&zip).unwrap();
        let config = json!({
            "archive": {
                "name": "test.zip",
                "url": "https://example.org/test.zip",
                "size": bytes.len(),
                "sha256": sha256(&bytes),
            },
            "files": {"server.exe": pin("server"), "a.dll": pin("a")},
            "vcRuntime": {"version": "14.0", "files": {"vcruntime140.dll": pin("runtime")}},
        });
        (Scratch(root), config)
    }

    fn folder(&self) -> PathBuf {
        self.0.join("llama")
    }

    fn stage(&self, config: &Value) -> Result<(), String> {
        let config = Config::parse(&config.to_string())?;
        stage(
            &config,
            &self.folder(),
            Some(&self.0.join("archive")),
            || Ok(self.0.join("crt")),
        )
    }

    fn listing(&self) -> BTreeSet<String> {
        fs::read_dir(self.folder())
            .unwrap()
            .map(|e| e.unwrap().file_name().into_string().unwrap())
            .collect()
    }
}

#[test]
fn the_folder_holds_exactly_the_pinned_files() {
    let (s, config) = Scratch::new("exact");
    s.stage(&config).unwrap();
    let names = ["a.dll", "server.exe", "vcruntime140.dll"];
    assert_eq!(s.listing(), BTreeSet::from(names.map(String::from)));
    assert_eq!(fs::read(s.folder().join("a.dll")).unwrap(), b"a");
    assert!(!s.0.join("llama.partial").exists());
    // A folder that holds them already needs neither the zip nor the runtime.
    let config = Config::parse(&config.to_string()).unwrap();
    stage(&config, &s.folder(), None, || Err("not asked".into())).unwrap();
}

#[test]
fn an_archive_of_another_hash_is_refused() {
    let (s, mut config) = Scratch::new("archive");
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
    let (s, mut config) = Scratch::new("lacks");
    config["files"]["b.dll"] = pin("b");
    let error = s.stage(&config).unwrap_err();
    assert!(error.contains("b.dll"), "{error}");
    assert!(!s.folder().exists());
}

#[test]
fn a_file_of_another_hash_is_refused() {
    let (s, mut config) = Scratch::new("file");
    config["files"]["a.dll"] = pin("not a");
    let error = s.stage(&config).unwrap_err();
    assert!(error.contains("a.dll") && error.contains("pins"), "{error}");
    assert!(!s.folder().exists());
}

#[test]
fn another_vc_runtime_is_refused() {
    let (s, config) = Scratch::new("runtime");
    fs::write(s.0.join(r"crt\vcruntime140.dll"), "an older runtime").unwrap();
    let error = s.stage(&config).unwrap_err();
    assert!(error.contains("VC++ runtime 14.0"), "{error}");
    assert!(!s.folder().exists());
}

#[test]
fn an_extra_missing_or_changed_file_in_the_folder_is_refused() {
    let (s, config) = Scratch::new("folder");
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
fn without_the_variable_no_folder_is_made() {
    let (s, config) = Scratch::new("variable");
    let config = Config::parse(&config.to_string()).unwrap();
    let error = stage(&config, &s.folder(), None, || Ok(s.0.join("crt"))).unwrap_err();
    assert!(error.contains("LLAMA_SERVER_ARCHIVE_DIR"), "{error}");
    assert!(!s.folder().exists());
}

#[test]
fn a_name_outside_the_folder_or_a_bad_hash_is_refused() {
    let (_s, config) = Scratch::new("names");
    for name in [r"..\a.dll", "sub/a.dll", "C:a.dll", ".."] {
        let mut bad = config.clone();
        bad["files"][name] = pin("a");
        assert!(Config::parse(&bad.to_string()).is_err(), "{name}");
    }
    let mut bad = config.clone();
    bad["files"]["a.dll"]["sha256"] = json!(sha256(b"a").to_uppercase());
    assert!(Config::parse(&bad.to_string()).is_err());
    let mut bad = config;
    bad["vcRuntime"]["files"]["a.dll"] = pin("a");
    assert!(Config::parse(&bad.to_string()).is_err());
}

#[test]
fn the_shipped_config_takes_only_the_server_and_its_libraries() {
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
    let runtime: Vec<_> = config.vc_runtime.files.keys().map(String::as_str).collect();
    assert_eq!(
        runtime,
        ["msvcp140.dll", "vcruntime140.dll", "vcruntime140_1.dll"]
    );
}
