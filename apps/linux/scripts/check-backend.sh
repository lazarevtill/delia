#!/usr/bin/env bash
# The reusable Rust backend only; no window, recording, model load or package is claimed by this check.
set -euo pipefail

repo=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../../.." && pwd)
if [[ $(uname -s) != Linux ]]; then
    echo "Run this check on Linux." >&2
    exit 1
fi

cd "$repo/apps/windows"
for tool in cargo rustc; do
    if ! command -v "$tool" >/dev/null; then
        echo "Install the Rust toolchain pinned in apps/windows/rust-toolchain.toml, including clippy and rustfmt." >&2
        exit 1
    fi
done
pinned=$(sed -n 's/^channel = "\([^"]*\)"/\1/p' rust-toolchain.toml)
read -r _ actual _ < <(rustc --version)
if [[ -z "$pinned" || "$actual" != "$pinned" ]]; then
    echo "This checkout requires Rust $pinned; found $actual." >&2
    exit 1
fi

# Keep the existing workspace and lockfile: Linux must exercise the same rules as Windows.
packages=(-p delia-core -p delia-store -p delia-strings -p delia-net -p delia-mcp)
export CARGO_TARGET_DIR="${CARGO_TARGET_DIR:-$repo/_prive/linux/target}"
python3 "$repo/tools/delia.py" check
cargo fmt "${packages[@]}" -- --check
cargo clippy --locked --all-targets "${packages[@]}" -- -D warnings
cargo test --locked "${packages[@]}"
cargo build --release --locked "${packages[@]}"
