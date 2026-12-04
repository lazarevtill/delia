#!/usr/bin/env python3
"""Bundle a staged Linux app with the Ubuntu baseline's desktop/media runtime."""
import argparse
import hashlib
import importlib.util
import json
import os
from pathlib import Path
import platform
import re
import shutil
import subprocess
import tempfile
import urllib.request

spec = importlib.util.spec_from_file_location('package', Path(__file__).with_name('package.py'))
package = importlib.util.module_from_spec(spec)
spec.loader.exec_module(package)


def download(entry, cache):
    path = cache / entry['name']
    cache.mkdir(parents=True, exist_ok=True)
    verified = package.module('stage-llama').matches
    if not verified(path, entry):
        with tempfile.NamedTemporaryFile(dir=cache, delete=False) as target:
            partial = Path(target.name)
            try:
                with urllib.request.urlopen(entry['url'], timeout=60) as source:
                    size = 0
                    for chunk in iter(lambda: source.read(1024 * 1024), b''):
                        size += len(chunk)
                        if size > entry['size']:
                            raise ValueError('download exceeds its pinned size')
                        target.write(chunk)
                target.flush()
                if not verified(partial, entry):
                    raise ValueError('AppImage tooling failed SHA-256 verification')
                partial.replace(path)
            finally:
                partial.unlink(missing_ok=True)
    return path


def dependencies(source):
    result = subprocess.run(['readelf', '-d', str(source)], capture_output=True, text=True)
    return re.findall(r'\(NEEDED\).*\[([^]]+)\]', result.stdout)


# The host supplies glibc and its matching graphics/Wayland driver stack. Mixing an older
# Mesa/Wayland loader with a newer host DRI driver can crash WebKit before the first frame.
SYSTEM = re.compile(r'^(ld-linux.*|lib(c|m|pthread|dl|rt|resolv|util|anl)\.so\..*|lib(EGL|GL|GLESv1_CM|GLESv2|GLX|GLdispatch|OpenGL|gbm|glapi|drm[^.]*|wayland-[^.]*)\.so\..*)$')


def relocate_webkit(data, original):
    # Release WebKitGTK ignores WEBKIT_EXEC_PATH (developer-mode only). As in Tauri's
    # AppImage bundler, relocate its compiled helper directory relative to AppRun's cwd.
    # Keep every ELF offset unchanged, including suffix pointers into merged string data.
    suffix = b'lib/webkit2gtk-4.1'
    replacement = b'.' + b'/' * (len(original) - len(suffix) - 1) + suffix
    if len(replacement) != len(original) or original not in data:
        raise ValueError('unrecognized WebKitGTK helper directory; qualify this runtime first')
    return data.replace(original, replacement)


def runtime(appdir, arch):
    triple = arch + '-linux-gnu'
    search = [Path('/usr/lib') / triple, Path('/lib') / triple]
    seeds = list((appdir / 'usr/bin').iterdir()) + list((appdir / 'usr/lib/delia/llama').iterdir())
    for binary in ('ffmpeg', 'ffprobe'):
        source = Path('/usr/bin') / binary
        if package.elf_arch(source) != arch:
            raise ValueError('media binaries must match the target architecture')
        package.copy(source, appdir / 'usr/bin' / binary)
        seeds.append(source)
    for folder in ('webkit2gtk-4.1', 'gstreamer-1.0', 'gstreamer1.0', 'gio/modules', 'gdk-pixbuf-2.0'):
        source = search[0] / folder
        if source.exists():
            target = appdir / 'usr/lib' / folder
            shutil.copytree(source, target, dirs_exist_ok=True)
            seeds.extend(p for p in target.rglob('*') if p.is_file())
    for folder in ('glib-2.0/schemas', 'mime', 'icons/Adwaita'):
        source = Path('/usr/share') / folder
        if source.exists():
            shutil.copytree(source, appdir / 'usr/share' / folder, dirs_exist_ok=True)
    # Libraries loaded by name rather than DT_NEEDED must enter the same dependency closure.
    for name in ('libayatana-appindicator3.so.1', 'libvulkan.so.1'):
        seeds.append(search[0] / name)
    indexed = {}
    for folder in search:
        for path in folder.rglob('*.so*'):
            if path.is_file(): indexed.setdefault(path.name, path)
    seen = set()
    while seeds:
        source = seeds.pop()
        if source in seen or not source.is_file():
            continue
        seen.add(source)
        names = dependencies(source)
        if not source.is_relative_to(appdir) and source.name.startswith('lib') and not SYSTEM.match(source.name):
            package.copy(source, appdir / 'usr/lib' / source.name)
        for name in names:
            if SYSTEM.match(name):
                continue
            target = indexed.get(name)
            # llama.cpp's private siblings already live beside its executable.
            if target is None and (appdir / 'usr/lib/delia/llama' / name).is_file():
                continue
            if target is None:
                raise ValueError('unresolved runtime dependency: ' + name)
            seeds.append(target)
    webkit = appdir / 'usr/lib/libwebkit2gtk-4.1.so.0'
    before = webkit.read_bytes()
    after = relocate_webkit(before, str(search[0] / 'webkit2gtk-4.1').encode())
    webkit.write_bytes(after)
    (appdir / 'usr/lib/webkit-relocation.json').write_text(json.dumps({
        'sourceSha256': hashlib.sha256(before).hexdigest(),
        'relocatedSha256': hashlib.sha256(after).hexdigest(),
        'original': str(search[0] / 'webkit2gtk-4.1'),
        'relative': 'lib/webkit2gtk-4.1'
    }, indent=2) + '\n')
    # Preserve distro copyright and exact binary-package versions with the portable runtime.
    notices = appdir / 'usr/share/licenses/delia/runtime'
    notices.mkdir(parents=True, exist_ok=True)
    for source in Path('/usr/share/doc').glob('*/copyright'):
        package.copy(source, notices / (source.parent.name + '.copyright'))
    (notices / 'packages.txt').write_text(subprocess.check_output(
        ['dpkg-query', '-W', '-f=${binary:Package}\t${Version}\n'], text=True))


def write_launcher(appdir):
    # Loader modules and WebKit helper locations are relative to this mounted/extracted AppDir.
    launcher = appdir / 'AppRun'
    launcher.write_text('''#!/bin/sh
set -eu
APPDIR=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
export APPDIR
export PATH="$APPDIR/usr/bin:$PATH"
export LD_LIBRARY_PATH="$APPDIR/usr/lib${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}"
export WEBKIT_INJECTED_BUNDLE_PATH="$APPDIR/usr/lib/webkit2gtk-4.1/injected-bundle"
export GSETTINGS_SCHEMA_DIR="$APPDIR/usr/share/glib-2.0/schemas"
export GIO_MODULE_DIR="$APPDIR/usr/lib/gio/modules"
export GIO_EXTRA_MODULES="$APPDIR/usr/lib/gio/modules"
export GST_PLUGIN_SCANNER_1_0="$APPDIR/usr/lib/gstreamer1.0/gstreamer-1.0/gst-plugin-scanner"
export GST_PLUGIN_SYSTEM_PATH_1_0="$APPDIR/usr/lib/gstreamer-1.0"
export XDG_DATA_DIRS="$APPDIR/usr/share:${XDG_DATA_DIRS:-/usr/local/share:/usr/share}"
cd "$APPDIR/usr"
if [ "${1:-}" = "@MCP_ARGUMENT@" ]; then
    shift
    exec "$APPDIR/usr/bin/@MCP_EXECUTABLE@" "$@"
fi
exec "$APPDIR/usr/bin/@EXECUTABLE@" "$@"
'''.replace('@EXECUTABLE@', package.config('linux')['executable'])
   .replace('@MCP_EXECUTABLE@', package.config('linux')['mcpExecutable'])
   .replace('@MCP_ARGUMENT@', package.config('linux')['mcpArgument']))
    launcher.chmod(0o755)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--stage', required=True, type=Path)
    parser.add_argument('--arch', required=True, choices=['x86_64', 'aarch64'])
    parser.add_argument('--output', required=True, type=Path)
    parser.add_argument('--cache', type=Path, default=package.ROOT / '_prive/linux/archives')
    args = parser.parse_args()
    args.stage, args.output = args.stage.resolve(), args.output.resolve()
    package.metadata(args)
    identity, config = package.config('app'), package.config('appimage')
    appdir = args.output / (identity['displayName'] + '-' + args.arch + '.AppDir')
    appdir.mkdir()
    shutil.copytree(args.stage / 'usr', appdir / 'usr')
    runtime(appdir, args.arch)
    desktop = identity['identifier'] + '.desktop'
    icon = identity['identifier'] + '.png'
    package.copy(appdir / 'usr/share/applications' / desktop, appdir / desktop)
    package.copy(appdir / 'usr/share/icons/hicolor/256x256/apps' / icon, appdir / icon)
    package.copy(appdir / icon, appdir / '.DirIcon')
    write_launcher(appdir)
    host = platform.machine()
    tool = download(config['appimagetool']['architectures'][host], args.cache)
    tool.chmod(0o755)
    image_runtime = download(config['runtime']['architectures'][args.arch], args.cache)
    env = dict(os.environ, APPIMAGE_EXTRACT_AND_RUN='1', ARCH=args.arch, NO_APPSTREAM='1')
    output = args.output / f'{identity["displayName"]}-{package.version()}-{args.arch}.AppImage'
    package.run(tool.resolve(), '--runtime-file', image_runtime.resolve(), '--no-appstream', appdir, output, env=env)
    package.write_sums(args.output)


if __name__ == '__main__':
    main()
