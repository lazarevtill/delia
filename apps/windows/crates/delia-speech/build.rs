//! The sherpa-onnx static archive is built against the static C runtime (`/MT`), while a Rust binary links the
//! dynamic one by default, so a test binary of this crate would link two C runtimes (LNK4098). This links its
//! binaries the way the shell's tauri-build links `delia.exe`: the C startup and the VC runtime static, the
//! Universal CRT dynamic. Link arguments reach only this crate's own binaries; see docs/operations/build.md.

fn main() {
    if std::env::var("CARGO_CFG_TARGET_ENV").as_deref() != Ok("msvc") {
        return;
    }
    let excluded = [
        "msvcrt",
        "msvcrtd",
        "vcruntime",
        "vcruntimed",
        "libvcruntimed",
        "libcmtd",
        "libucrt",
        "libucrtd",
    ];
    for lib in excluded {
        println!("cargo:rustc-link-arg=/NODEFAULTLIB:{lib}.lib");
    }
    for lib in ["libcmt", "libvcruntime", "ucrt"] {
        println!("cargo:rustc-link-arg=/DEFAULTLIB:{lib}.lib");
    }
}
