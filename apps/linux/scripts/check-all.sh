#!/usr/bin/env bash
# Full native Linux check. No real devices, desktop input, model download or model load.
set -euo pipefail
repo=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../../.." && pwd)
export CARGO_TARGET_DIR="${CARGO_TARGET_DIR:-$repo/_prive/linux/target}"
export SHERPA_ONNX_ARCHIVE_DIR="${SHERPA_ONNX_ARCHIVE_DIR:-$repo/_prive/linux/archives}"
export LLAMA_SERVER_ARCHIVE_DIR="${LLAMA_SERVER_ARCHIVE_DIR:-$SHERPA_ONNX_ARCHIVE_DIR}"
cd "$repo"
python3 tools/delia.py check
python3 -m unittest discover -s tools/tests
python3 apps/linux/scripts/fetch-sherpa.py --output "$SHERPA_ONNX_ARCHIVE_DIR"
cd apps/windows
pinned=$(sed -n 's/^channel = "\([^"]*\)"/\1/p' rust-toolchain.toml)
read -r _ actual _ < <(rustc --version)
[[ "$actual" == "$pinned" ]] || { echo "Rust $pinned is required" >&2; exit 1; }
[[ $(node --version) == "v$(cat .nvmrc)" ]] || { echo "Use the Node version in apps/windows/.nvmrc" >&2; exit 1; }
npm ci
npm test
npm run check
npm run build
cargo fmt --all --check
cargo clippy --workspace --all-targets --locked -- -D warnings
cargo test --workspace --locked
cargo build --locked -p delia --bins --features custom-protocol
python3 -I "$repo/tools/check-mcp-stream.py" "$CARGO_TARGET_DIR/debug/delia-mcp"
python3 "$repo/apps/linux/scripts/check-glib.py"
