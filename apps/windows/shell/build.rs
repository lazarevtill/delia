use std::env;
use std::fs;
use std::path::{Path, PathBuf};
use std::process::Command;

#[path = "build/llama_server.rs"]
mod llama_server;

fn main() {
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
    let text = fs::read_to_string(&config).unwrap_or_else(|e| panic!("{}: {e}", config.display()));
    let config = llama_server::Config::parse(&text).unwrap_or_else(|e| panic!("{e}"));
    let archive_dir = env::var_os("LLAMA_SERVER_ARCHIVE_DIR").map(PathBuf::from);
    llama_server::stage(
        &config,
        &crate_dir.join("llama"),
        archive_dir.as_deref(),
        vc_crt,
    )
    .unwrap_or_else(|e| panic!("{e}"));

    tauri_build::try_build(
        tauri_build::Attributes::new()
            .windows_attributes(tauri_build::WindowsAttributes::new_without_app_manifest()),
    )
    .expect("the Tauri build step");
}

/// The x64 C++ runtime of the newest Visual Studio with the C++ tools, as vswhere names it: the `Microsoft.VC*.CRT`
/// folder of its default redist version (`Microsoft.VC143.CRT` for Visual Studio 2022).
fn vc_crt() -> Result<PathBuf, String> {
    let programs = env::var_os("ProgramFiles(x86)").ok_or("ProgramFiles(x86) is not set")?;
    let vswhere = Path::new(&programs).join(r"Microsoft Visual Studio\Installer\vswhere.exe");
    let out = Command::new(&vswhere)
        .args(["-latest", "-products", "*", "-property", "installationPath"])
        .args([
            "-requires",
            "Microsoft.VisualStudio.Component.VC.Tools.x86.x64",
        ])
        .output()
        .map_err(|e| format!("{}: {e}", vswhere.display()))?;
    let vs = PathBuf::from(String::from_utf8_lossy(&out.stdout).trim());
    if !out.status.success() || vs.as_os_str().is_empty() {
        return Err("vswhere found no Visual Studio with the C++ build tools".into());
    }
    let pin = vs.join(r"VC\Auxiliary\Build\Microsoft.VCRedistVersion.default.txt");
    let version = fs::read_to_string(&pin).map_err(|e| format!("{}: {e}", pin.display()))?;
    let x64 = vs.join(r"VC\Redist\MSVC").join(version.trim()).join("x64");
    let crt: Vec<PathBuf> = fs::read_dir(&x64)
        .map_err(|e| format!("{}: {e}", x64.display()))?
        .filter_map(|entry| entry.ok().map(|e| e.path()))
        .filter(|p| {
            let name = p.file_name().unwrap_or_default().to_string_lossy();
            name.starts_with("Microsoft.VC") && name.ends_with(".CRT")
        })
        .collect();
    match crt.as_slice() {
        [one] => Ok(one.clone()),
        _ => Err(format!(
            "{} holds no single Microsoft.VC*.CRT folder",
            x64.display()
        )),
    }
}
