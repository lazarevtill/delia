fn main() {
    // Tauri embeds its app manifest in the binary only. The linker embeds the same one in every executable of this
    // crate, the tests' too: without its Common Controls 6 dependency, a test executable whose code reaches
    // `TaskDialogIndirect` fails to start with STATUS_ENTRYPOINT_NOT_FOUND (docs/operations/build.md).
    let manifest = std::path::Path::new(&std::env::var("CARGO_MANIFEST_DIR").unwrap())
        .join("windows-app-manifest.xml");
    println!("cargo:rerun-if-changed={}", manifest.display());
    println!("cargo:rustc-link-arg=/MANIFEST:EMBED");
    println!("cargo:rustc-link-arg=/MANIFESTINPUT:{}", manifest.display());
    tauri_build::try_build(
        tauri_build::Attributes::new()
            .windows_attributes(tauri_build::WindowsAttributes::new_without_app_manifest()),
    )
    .expect("the Tauri build step");
}
