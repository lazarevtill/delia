#!/usr/bin/env bash
# Native or configured cross build; packaging consumes the resulting binaries separately.
set -euo pipefail
repo=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../../.." && pwd)
cd "$repo/apps/windows"
pinned=$(sed -n 's/^channel = "\([^"]*\)"/\1/p' rust-toolchain.toml)
read -r _ actual _ < <(rustc --version)
[[ "$actual" == "$pinned" ]] || { echo "Rust $pinned is required" >&2; exit 1; }
[[ $(node --version) == "v$(cat .nvmrc)" ]] || { echo "Use the Node version in apps/windows/.nvmrc" >&2; exit 1; }
arch=${DELIA_LINUX_ARCH:-$(uname -m)}
case "$arch" in x86_64|aarch64) ;; *) echo 'Only Linux x86_64 and aarch64 are supported' >&2; exit 1;; esac
export CARGO_TARGET_DIR="${CARGO_TARGET_DIR:-$repo/_prive/linux/target}"
export SHERPA_ONNX_ARCHIVE_DIR="${SHERPA_ONNX_ARCHIVE_DIR:-$repo/_prive/linux/archives}"
export LLAMA_SERVER_ARCHIVE_DIR="${LLAMA_SERVER_ARCHIVE_DIR:-$SHERPA_ONNX_ARCHIVE_DIR}"
python3 "$repo/apps/linux/scripts/fetch-sherpa.py" --arch "$arch" --output "$SHERPA_ONNX_ARCHIVE_DIR"
npm ci
npm run build
cargo build --release --locked --target "$arch-unknown-linux-gnu" -p delia --bins --features custom-protocol
