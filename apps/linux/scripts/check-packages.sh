#!/usr/bin/env bash
# Exercise the packagers without installing Delia, publishing files or changing desktop runtimes.
set -euo pipefail
repo=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../../.." && pwd)
cd "$repo"
arch=$(uname -m)
scripts="$repo/apps/linux/scripts"
mkdir -p "$repo/_prive/linux"
work=$(mktemp -d "$repo/_prive/linux/packages-check.XXXXXXXX")
trap 'rm -rf -- "$work"' EXIT
stage="$work/stage"
out="$work/packages"
options=(--arch "$arch" --stage "$stage" --output "$out")
python3 "$scripts/package.py" stage "${options[@]}" --bin-dir "${CARGO_TARGET_DIR:-$repo/_prive/linux/target}/debug"
(cd "$stage/usr" && find . -type f -print0 | sort -z | xargs -0 sha256sum > "$work/payload")

# Check every staged file after extraction, including the MCP helper, writing engine and licences.
check_payload() {
    (cd "$1" && sha256sum --quiet -c "$work/payload")
    for binary in "$stage"/usr/bin/*; do
        test -x "$1/bin/${binary##*/}"
    done
    echo "Verified the $2 payload for $arch"
}
for format in deb arch rpm; do
    python3 "$scripts/package.py" "$format" "${options[@]}"
done
dpkg-deb -x "$out"/*.deb "$work/deb"
check_payload "$work/deb/usr" DEB
mkdir "$work/arch" "$work/rpm"
tar --zstd -xf "$out"/*.pkg.tar.zst -C "$work/arch"
check_payload "$work/arch/usr" Arch
rpm2cpio "$out"/*.rpm | (cd "$work/rpm" && cpio --quiet -idm)
check_payload "$work/rpm/usr" RPM

python3 "$scripts/appimage.py" "${options[@]}"
(cd "$work" && "$out"/*.AppImage --appimage-extract > /dev/null)
check_payload "$work/squashfs-root/usr" AppImage

# Resolve both refs in a fresh Flatpak installation. Only the configured commits may enter build-init.
export FLATPAK_USER_DIR="$work/installation" XDG_DATA_HOME="$work/data" XDG_CACHE_HOME="$work/cache"
python3 - "$arch" > "$work/refs" <<'PY'
import json
import sys
from pathlib import Path

pins = json.loads(Path('shared/config/flatpak.json').read_text())
arch = sys.argv[1]
print(pins['remote'])
for kind in ('runtime', 'sdk'):
    print(f"{pins[kind]}/{arch}/{pins['branch']}", pins['architectures'][arch][kind])
PY
mapfile -t refs < "$work/refs"
flatpak remote-add --user --from flathub "${refs[0]}"
for pin in "${refs[@]:1}"; do
    read -r ref commit <<< "$pin"
    flatpak install --user --noninteractive --no-related --no-deps flathub "runtime/$ref"
    flatpak update --user --noninteractive --no-related --no-deps --commit="$commit" "runtime/$ref"
done
read -r runtime _ <<< "${refs[1]}"
location=$(flatpak info --user --show-location "$runtime")
python3 "$scripts/flatpak-libs.py" --arch "$arch" --runtime-files "$location/files" --output "$work/extra"
python3 "$scripts/package.py" flatpak "${options[@]}" --extra-libs "$work/extra"
ostree init --repo="$work/bundle" --mode=archive
flatpak build-import-bundle "$work/bundle" "$out"/*.flatpak
ref=$(ostree refs --repo="$work/bundle")
ostree checkout --repo="$work/bundle" --user-mode "$ref" "$work/unpacked"
check_payload "$work/unpacked/files" Flatpak
(cd "$out" && sha256sum --check SHA256SUMS)
