#!/usr/bin/env python3
"""Build the workspace's actual GLib and exercise VariantStrIter in release mode, without a desktop."""
import json
import os
from pathlib import Path
import re
import resource
import subprocess
import sys


def main():
    if sys.platform != "linux":
        raise SystemExit("Run this regression on Linux with the GLib development libraries installed.")
    root = Path(__file__).resolve().parents[3]
    workspace = root / "apps/windows"
    libraries = json.loads((root / "shared/config/libraries.json").read_text(encoding="utf-8"))
    glib_version, = [item["version"] for item in libraries if item["name"] == "glib (Rust bindings)"]
    env = os.environ.copy()
    env.setdefault("CARGO_TARGET_DIR", str(root / "_prive/linux/target"))
    pinned = re.search(r'^channel = "([^"]+)"$', (workspace / "rust-toolchain.toml").read_text(), re.M).group(1)
    version = subprocess.check_output(["rustc", "-vV"], cwd=workspace, env=env, text=True)
    if re.search(r"^release: (.+)$", version, re.M).group(1) != pinned:
        raise SystemExit("Use the Rust version pinned in apps/windows/rust-toolchain.toml.")
    host = re.search(r"^host: (.+)$", version, re.M).group(1)
    built = subprocess.run(
        ["cargo", "build", "--release", "--locked", "--target", host, "-p", "glib", "--message-format=json"],
        cwd=workspace, env=env, text=True, stdout=subprocess.PIPE, check=True,
    )
    rows = [json.loads(line) for line in built.stdout.splitlines() if line.strip()]
    artifacts = [row for row in rows if row.get("reason") == "compiler-artifact" and row["target"]["name"] == "glib"]
    if len(artifacts) != 1:
        raise SystemExit("Expected exactly one GLib library artifact.")
    artifact = artifacts[0]
    expected = f"registry+https://github.com/rust-lang/crates.io-index#glib@{glib_version}"
    if artifact["package_id"] != expected:
        raise SystemExit("Cargo did not select the locked upstream GLib release in the notices.")
    library = Path(next(name for name in artifact["filenames"] if name.endswith(".rlib")))
    binary = library.parent / "delia-variant-str-iter-tests"
    command = [
        "rustc", "--edition=2024", "--test", "-O", "--target", host,
        str(root / "apps/linux/tests/variant_str_iter.rs"),
        "--extern", "glib=" + str(library), "-o", str(binary),
    ]
    # Cargo gives each package its own output folder, and the proc-macro ones are the host's: rustc needs them all
    # to load GLib's dependencies and re-exported macros.
    for folder in sorted({str(Path(name).parent) for row in rows if row.get("reason") == "compiler-artifact" for name in row["filenames"]}):
        command.extend(["-L", "dependency=" + folder])
    # Preserve nonstandard system-library search paths emitted by the native build scripts.
    for path in sorted({path for row in rows if row.get("reason") == "build-script-executed" for path in row.get("linked_paths", [])}):
        command.extend(["-L", path])
    subprocess.run(command, cwd=workspace, env=env, check=True)
    # A regression must fail the check, without leaving a crash dump on the host.
    resource.setrlimit(resource.RLIMIT_CORE, (0, 0))
    print(f"Testing the workspace's GLib {glib_version} with optimization enabled.", flush=True)
    subprocess.run([str(binary), "--test-threads=1"], cwd=workspace, env=env, check=True)
    return 0


if __name__ == "__main__":
    try:
        raise SystemExit(main())
    except (OSError, subprocess.CalledProcessError) as error:
        print(error, file=sys.stderr)
        raise SystemExit(1)
