use std::env;
use std::fs;
use std::path::PathBuf;

#[path = "build/llama_server.rs"]
mod llama_server;

fn main() {
    if env::var("CARGO_CFG_TARGET_OS").as_deref() == Ok("linux") {
        linux();
        return;
    }
    // Tauri embeds its app manifest in the binary only. The linker embeds the same one in every executable of this
    // crate, the tests' too: without its Common Controls 6 dependency, a test executable whose code reaches
    // `TaskDialogIndirect` fails to start with STATUS_ENTRYPOINT_NOT_FOUND (docs/operations/build.md).
    let crate_dir = PathBuf::from(env::var("CARGO_MANIFEST_DIR").unwrap());
    let manifest = crate_dir.join("windows-app-manifest.xml");
    println!("cargo:rerun-if-changed={}", manifest.display());
    println!("cargo:rustc-link-arg=/MANIFEST:EMBED");
    println!("cargo:rustc-link-arg=/MANIFESTINPUT:{}", manifest.display());

    // The folder `bundle.resources` of tauri.conf.json ships as `llama`; Tauri's step below requires it to exist.
    let config = crate_dir.join("../../../shared/config/llama-server.json");
    println!("cargo:rerun-if-changed={}", config.display());
    println!("cargo:rerun-if-env-changed=LLAMA_SERVER_ARCHIVE_DIR");
    println!("cargo:rerun-if-env-changed=VC_REDIST_DIR");
    let text = fs::read_to_string(&config).unwrap_or_else(|e| panic!("{}: {e}", config.display()));
    let config = llama_server::Config::parse(&text).unwrap_or_else(|e| panic!("{e}"));
    let archive_dir = env::var_os("LLAMA_SERVER_ARCHIVE_DIR").map(PathBuf::from);
    let redist_dir = env::var_os("VC_REDIST_DIR").map(PathBuf::from);
    llama_server::stage(
        &config,
        &crate_dir.join("llama"),
        archive_dir.as_deref(),
        redist_dir.as_deref(),
    )
    .unwrap_or_else(|e| panic!("{e}"));

    tauri_build::try_build(
        tauri_build::Attributes::new()
            .windows_attributes(tauri_build::WindowsAttributes::new_without_app_manifest()),
    )
    .expect("the Tauri build step");
}

fn linux() {
    let crate_dir = PathBuf::from(env::var_os("CARGO_MANIFEST_DIR").unwrap());
    let script = crate_dir.join("../../linux/scripts/stage-llama.py");
    println!("cargo:rerun-if-changed={}", script.display());
    println!("cargo:rerun-if-changed=../../../shared/config/llama-server-linux.json");
    println!("cargo:rerun-if-env-changed=LLAMA_SERVER_ARCHIVE_DIR");
    let mut command = std::process::Command::new("python3");
    command
        .arg(&script)
        .args(["--arch", &env::var("CARGO_CFG_TARGET_ARCH").unwrap()]);
    if let Some(cache) = env::var_os("LLAMA_SERVER_ARCHIVE_DIR") {
        command.arg("--cache").arg(cache);
    }
    assert!(
        command
            .status()
            .expect("Python 3 stages the checked Linux server")
            .success(),
        "Linux llama.cpp staging failed"
    );
    tauri_build::build();
}
