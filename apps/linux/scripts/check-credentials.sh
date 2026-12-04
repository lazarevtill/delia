#!/usr/bin/env bash
# Run under dbus-run-session in a disposable container with gnome-keyring installed.
set -euo pipefail
: "${DELIA_PRIVATE_DBUS:?Set only inside a disposable private D-Bus session}"
[[ "$DELIA_PRIVATE_DBUS" == 1 ]]
repo=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../../.." && pwd)
private=$(mktemp -d)
trap 'rm -rf -- "$private"' EXIT
export XDG_DATA_HOME="$private/data" XDG_CONFIG_HOME="$private/config" XDG_CACHE_HOME="$private/cache" XDG_RUNTIME_DIR="$private/runtime"
mkdir -m 700 "$XDG_RUNTIME_DIR"
dbus-update-activation-environment XDG_DATA_HOME XDG_CONFIG_HOME XDG_CACHE_HOME XDG_RUNTIME_DIR
python3 - <<'PY'
import os, subprocess
subprocess.run(['gnome-keyring-daemon', '--unlock'], input=os.urandom(32).hex().encode(), check=True)
PY
cd "$repo/apps/windows"
cargo test --locked --release -p delia --lib -- --ignored private_secret_service_keeps_destination_and_secret_together
