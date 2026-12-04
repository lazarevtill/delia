#!/usr/bin/env python3
"""Stage verified Linux resources and create native packages from an already built app."""
import argparse
import hashlib
import importlib.util
import json
import os
from pathlib import Path
import re
import shutil
import struct
import subprocess
import tarfile

ROOT = Path(__file__).resolve().parents[3]


def config(name):
    return json.loads((ROOT / 'shared/config' / (name + '.json')).read_text(encoding='utf-8'))


def run(*args, **kwargs):
    subprocess.run([str(a) for a in args], check=True, **kwargs)


def version():
    return re.search(r'(?m)^version = "([^"]+)"', (ROOT / 'apps/windows/Cargo.toml').read_text())[1]


def elf_arch(path):
    with path.open('rb') as source:
        header = source.read(20)
    if len(header) != 20 or header[:6] != b'\x7fELF\x02\x01':
        raise ValueError('expected a 64-bit little-endian ELF: ' + str(path))
    return {62: 'x86_64', 183: 'aarch64'}.get(struct.unpack('<H', header[18:20])[0])


def copy(source, target):
    target.parent.mkdir(parents=True, exist_ok=True)
    shutil.copy2(source, target)


def module(name):
    spec = importlib.util.spec_from_file_location(name, Path(__file__).with_name(name + '.py'))
    result = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(result)
    return result


def stage(args):
    identity, linux = config('app'), config('linux')
    # Validate both inputs before creating any output. A renamed x86 build is never ARM64.
    for name in (linux['executable'], linux['mcpExecutable']):
        if elf_arch(args.bin_dir / name) != args.arch:
            raise ValueError('binary architecture does not match ' + args.arch)
    if args.stage.exists():
        raise ValueError('choose a new, empty staging path')
    prefix = args.stage / 'usr'
    for name in (linux['executable'], linux['mcpExecutable']):
        destination = prefix / 'bin' / name
        copy(args.bin_dir / name, destination)
        destination.chmod(0o755)
        run(args.strip, '--strip-unneeded', destination)
    module('stage-llama').stage(config('llama-server-linux'), args.arch, args.cache,
                              prefix / 'lib' / linux['executable'] / 'llama')
    app_id = identity['identifier']
    desktop = prefix / 'share/applications' / (app_id + '.desktop')
    desktop.parent.mkdir(parents=True, exist_ok=True)
    desktop.write_text('[Desktop Entry]\nType=Application\nName=' + identity['displayName'] +
                       '\nExec=' + linux['executable'] + '\nIcon=' + app_id +
                       '\nTerminal=false\nCategories=' + linux['packaging']['category'] + '\n', encoding='utf-8')
    copy(ROOT / 'shared/brand/icons/windows/delia-windows-256.png',
         prefix / 'share/icons/hicolor/256x256/apps' / (app_id + '.png'))
    for name in ('LICENSE', 'NOTICE.md'):
        copy(ROOT / name, prefix / 'share/licenses' / linux['executable'] / name)
    copy(ROOT / 'apps/windows/ui/src/assets/icons/LICENSE', prefix / 'share/licenses' / linux['executable'] / 'fluent-icons.txt')
    # Retain all dependency notices supplied by this repository, including Unicode's data license.
    licenses = ROOT / 'shared/licenses'
    if licenses.exists():
        shutil.copytree(licenses, prefix / 'share/licenses' / linux['executable'] / 'dependencies')
    (args.stage / '.delia-package.json').write_text(json.dumps({'version': version(), 'arch': args.arch}) + '\n')


def metadata(args):
    value = json.loads((args.stage / '.delia-package.json').read_text())
    if value != {'version': version(), 'arch': args.arch}:
        raise ValueError('staging metadata does not match the requested package')
    for name in (config('linux')['executable'], config('linux')['mcpExecutable']):
        if elf_arch(args.stage / 'usr/bin' / name) != args.arch:
            raise ValueError('staged binary architecture does not match')
    args.output.mkdir(parents=True, exist_ok=True)
    return value


def description():
    return json.loads((ROOT / 'shared/strings/catalog.json').read_text())['strings']['app.description']['en']


def deb(args):
    meta = metadata(args)
    linux, identity = config('linux'), config('app')
    arch = {'x86_64': 'amd64', 'aarch64': 'arm64'}[args.arch]
    work = args.output / ('deb-' + args.arch)
    work.mkdir()
    shutil.copytree(args.stage / 'usr', work / 'usr')
    (work / 'DEBIAN').mkdir()
    (work / 'DEBIAN/control').write_text(
        f'Package: {linux["executable"]}\nVersion: {meta["version"]}\nArchitecture: {arch}\n'
        f'Installed-Size: {sum(p.stat().st_size for p in (work / "usr").rglob("*") if p.is_file()) // 1024}\n'
        f'Maintainer: {identity["displayName"]} contributors\nSection: sound\nPriority: optional\n'
        f'Depends: {", ".join(linux["packaging"]["debDepends"])}\n'
        f'Homepage: https://github.com/{identity["repo"]}\nDescription: {description()}\n')
    output = args.output / f'{linux["executable"]}_{meta["version"]}_{arch}.deb'
    run('dpkg-deb', '--root-owner-group', '--build', work, output)
    shutil.rmtree(work)


def arch_package(args):
    meta = metadata(args)
    linux, identity = config('linux'), config('app')
    work = args.output / ('arch-' + args.arch)
    work.mkdir()
    shutil.copytree(args.stage / 'usr', work / 'usr')
    size = sum(p.stat().st_size for p in work.rglob('*') if p.is_file())
    (work / '.PKGINFO').write_text(
        f'pkgname = {linux["executable"]}\npkgbase = {linux["executable"]}\npkgver = {meta["version"]}-1\n'
        f'pkgdesc = {description()}\nurl = https://github.com/{identity["repo"]}\n'
        f'builddate = {os.environ.get("SOURCE_DATE_EPOCH", "0")}\npackager = {identity["displayName"]} contributors\n'
        f'size = {size}\narch = {args.arch}\nlicense = MIT\n' +
        ''.join('depend = ' + item + '\n' for item in linux['packaging']['archDepends']))
    output = args.output / f'{linux["executable"]}-{meta["version"]}-1-{args.arch}.pkg.tar.zst'
    run('tar', '--zstd', '--sort=name', '--owner=0', '--group=0', '--numeric-owner',
        '-cf', output, '-C', work, '.PKGINFO', 'usr')
    shutil.rmtree(work)


def rpm(args):
    meta = metadata(args)
    linux, identity = config('linux'), config('app')
    work = (args.output / ('rpm-' + args.arch)).resolve()
    work.mkdir()
    for name in ('BUILD', 'BUILDROOT', 'RPMS', 'SOURCES', 'SPECS', 'SRPMS'):
        (work / name).mkdir()
    with tarfile.open(work / 'SOURCES/install.tar', 'w') as archive:
        archive.add(args.stage / 'usr', arcname='usr')
    spec = work / 'SPECS/delia.spec'
    spec.write_text(f'''Name: {linux['executable']}
Version: {meta['version']}
Release: 1
Summary: {description()}
License: MIT
URL: https://github.com/{identity['repo']}
Source0: install.tar
AutoReqProv: no
Requires: {', '.join(linux['packaging']['rpmDepends'])}
%description
{description()}
%prep
%build
%install
mkdir -p %{{buildroot}}
tar -xf %{{SOURCE0}} -C %{{buildroot}}
%files
/usr/bin/*
/usr/lib/{linux['executable']}
/usr/share/applications/*
/usr/share/icons/hicolor/256x256/apps/*
/usr/share/licenses/{linux['executable']}
''')
    run('rpmbuild', '-bb', '--target', args.arch, '--define', '_topdir ' + str(work),
        '--define', '__os_install_post %{nil}', '--define', '_build_id_links none', spec)
    for output in (work / 'RPMS').rglob('*.rpm'):
        copy(output, args.output / output.name)
    shutil.rmtree(work)


def flatpak(args):
    metadata(args)
    linux, identity, runtime = config('linux'), config('app'), config('flatpak')
    # Use a caller-selected isolated installation. Do not update the user's desktop runtimes.
    if not os.environ.get('FLATPAK_USER_DIR'):
        raise ValueError('set FLATPAK_USER_DIR to an isolated build installation')
    for kind in ('runtime', 'sdk'):
        ref = f'{runtime[kind]}/{args.arch}/{runtime["branch"]}'
        installed = subprocess.check_output(['flatpak', 'info', '--user', '--show-commit', ref], text=True).strip()
        if installed != runtime['architectures'][args.arch][kind]:
            raise ValueError('install the pinned ' + kind + ' commit before building')
    work = args.output / ('flatpak-' + args.arch)
    run('flatpak', 'build-init', '--arch=' + args.arch, work, identity['identifier'],
        runtime['sdk'], runtime['runtime'], runtime['branch'])
    shutil.copytree(args.stage / 'usr', work / 'files', dirs_exist_ok=True)
    # GNOME supplies WebKitGTK, FFmpeg/FFprobe, ALSA/PulseAudio, OpenSSL and Vulkan. Optional
    # AppIndicator libraries are supplied separately; no host library paths enter the sandbox.
    if args.extra_libs:
        shutil.copytree(args.extra_libs, work / 'files/lib', dirs_exist_ok=True)
    run('flatpak', 'build-finish', '--command=' + linux['executable'], '--share=network',
        '--share=ipc', '--socket=pulseaudio', '--socket=wayland', '--socket=fallback-x11',
        '--device=dri', '--talk-name=org.freedesktop.secrets',
        '--talk-name=org.kde.StatusNotifierWatcher', work)
    repo = args.output / ('flatpak-repo-' + args.arch)
    run('flatpak', 'build-export', '--arch=' + args.arch, repo, work, 'stable')
    run('flatpak', 'build-bundle', '--arch=' + args.arch, '--runtime-repo=' + runtime['remote'],
        repo, args.output / f'{identity["displayName"]}-{version()}-{args.arch}.flatpak', identity['identifier'], 'stable')


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('format', choices=['stage', 'deb', 'arch', 'rpm', 'flatpak'])
    parser.add_argument('--arch', choices=['x86_64', 'aarch64'], required=True)
    parser.add_argument('--stage', type=Path, required=True)
    parser.add_argument('--bin-dir', type=Path)
    parser.add_argument('--strip', default='strip')
    parser.add_argument('--cache', type=Path, default=ROOT / '_prive/linux/archives')
    parser.add_argument('--output', type=Path, default=ROOT / '_prive/linux/packages')
    parser.add_argument('--extra-libs', type=Path)
    args = parser.parse_args()
    args.stage, args.output = args.stage.resolve(), args.output.resolve()
    if args.format == 'stage' and args.bin_dir is None:
        parser.error('stage requires --bin-dir')
    {'stage': stage, 'deb': deb, 'arch': arch_package, 'rpm': rpm, 'flatpak': flatpak}[args.format](args)
    if args.format != 'stage':
        write_sums(args.output)


def write_sums(output):
    files = sorted(p for p in output.iterdir() if p.is_file() and p.name != 'SHA256SUMS')
    with (output / 'SHA256SUMS').open('w') as sums:
        for path in files:
            digest = hashlib.sha256()
            with path.open('rb') as source:
                for chunk in iter(lambda: source.read(1024 * 1024), b''):
                    digest.update(chunk)
            sums.write(f'{digest.hexdigest()}  {path.name}\n')


if __name__ == '__main__':
    main()
