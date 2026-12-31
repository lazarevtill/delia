"""Linux package identity, architecture and verified resource boundaries."""
import hashlib
import importlib.util
import io
import json
import os
import subprocess
from pathlib import Path
import re
import struct
import tarfile
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[2]


def load(name):
    spec = importlib.util.spec_from_file_location(name, ROOT / 'apps/linux/scripts' / (name + '.py'))
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


@unittest.skipUnless(os.name == 'posix', 'Linux staging requires POSIX file modes and rename semantics')
class LinuxResources(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.root = Path(self.temp.name)
        self.cache, self.output = self.root / 'cache', self.root / 'output'
        self.cache.mkdir()
        self.output.mkdir()
        self.data = b'checked executable\n'
        archive = self.cache / 'server.tar.gz'
        with tarfile.open(archive, 'w:gz') as tar:
            info = tarfile.TarInfo('upstream/server')
            info.size = len(self.data)
            tar.addfile(info, io.BytesIO(self.data))
            link = tarfile.TarInfo('upstream/alias')
            link.type = tarfile.SYMTYPE
            link.linkname = 'server'
            tar.addfile(link)
        raw = archive.read_bytes()
        self.config = {'architectures': {'x86_64': {
            'archive': {'name': archive.name, 'size': len(raw), 'sha256': hashlib.sha256(raw).hexdigest(), 'url': 'must-not-download'},
            'files': {'llama-server': {'from': 'upstream/alias', 'size': len(self.data), 'sha256': hashlib.sha256(self.data).hexdigest(), 'executable': True}}
        }}}
        self.stage = load('stage-llama').stage

    def test_only_verified_members_are_regular_executable_files(self):
        # spec: summary R28. An archive symlink supplies verified bytes, never a filesystem escape.
        self.stage(self.config, 'x86_64', self.cache, self.output)
        target = self.output / 'llama-server'
        self.assertFalse(target.is_symlink())
        self.assertEqual(target.read_bytes(), self.data)
        if os.name == 'posix':
            self.assertEqual(target.stat().st_mode & 0o777, 0o755)

    def test_existing_symlinks_and_wrong_modes_are_not_trusted(self):
        # spec: summary R28. Rebuilding cannot preserve an external file or lose execution permission.
        outside = self.root / 'outside'
        outside.write_bytes(self.data)
        target = self.output / 'llama-server'
        try:
            target.symlink_to(outside)
        except OSError:
            self.skipTest('symlinks unavailable on this host')
        self.stage(self.config, 'x86_64', self.cache, self.output)
        self.assertFalse(target.is_symlink())
        target.chmod(0o600)
        self.stage(self.config, 'x86_64', self.cache, self.output)
        if os.name == 'posix':
            self.assertEqual(target.stat().st_mode & 0o777, 0o755)
        self.assertEqual(outside.read_bytes(), self.data)

    def test_member_tampering_fails_before_publishing_it(self):
        # spec: summary R28.
        self.config['architectures']['x86_64']['files']['llama-server']['sha256'] = '0' * 64
        with self.assertRaisesRegex(ValueError, 'verification'):
            self.stage(self.config, 'x86_64', self.cache, self.output)
        self.assertFalse((self.output / 'llama-server').exists())

    def test_other_platform_and_unapproved_backends_are_removed(self):
        # spec: summary R28.
        (self.output / 'server.exe').write_bytes(b'old')
        (self.output / 'libggml-rpc.so').write_bytes(b'not shipped')
        self.stage(self.config, 'x86_64', self.cache, self.output)
        self.assertEqual([p.name for p in self.output.iterdir()], ['llama-server'])



class PortableRuntime(unittest.TestCase):
    def test_packaging_reads_elf_architecture_instead_of_filename(self):
        with tempfile.TemporaryDirectory() as folder:
            package = load('package')
            for machine, expected in ((62, 'x86_64'), (183, 'aarch64')):
                binary = Path(folder) / 'pretend-arm64'
                binary.write_bytes(b'\x7fELF\x02\x01' + bytes(12) + struct.pack('<H', machine))
                self.assertEqual(package.elf_arch(binary), expected)
            binary.write_bytes(b'not an executable')
            with self.assertRaises(ValueError):
                package.elf_arch(binary)

    @unittest.skipUnless(os.name == 'posix', 'the AppImage launcher requires a POSIX shell')
    def test_stdio_helper_launch_needs_no_desktop_and_preserves_arguments(self):
        # spec: mcp R1. The installed image is usable after its desktop mount has closed.
        with tempfile.TemporaryDirectory() as folder:
            appdir = Path(folder) / "Image with spaces"
            binaries = appdir / 'usr/bin'
            binaries.mkdir(parents=True)
            for name in ('delia', 'delia-mcp'):
                executable = binaries / name
                executable.write_text('#!/bin/sh\nprintf \"%s\\n\" \"' + name + '\" \"$@\"\n')
                executable.chmod(0o755)
            load('appimage').write_launcher(appdir)
            for args, expected in ((['--mcp', 'space $value'], ['delia-mcp', 'space $value']),
                                   (['--login'], ['delia', '--login'])):
                result = subprocess.run([str(appdir / 'AppRun'), *args],
                    env={'PATH': os.defpath}, capture_output=True, text=True, check=True)
                self.assertEqual(result.stdout.splitlines(), expected)

    def test_webkit_helper_relocation_preserves_elf_offsets_and_refuses_unknown_layouts(self):
        appimage = load('appimage')
        old = b'/usr/lib/x86_64-linux-gnu/webkit2gtk-4.1'
        data = b'ELF-prefix\0' + old + b'\0suffix'
        result = appimage.relocate_webkit(data, old)
        self.assertEqual(len(result), len(data))
        self.assertTrue(result.startswith(b'ELF-prefix\0.'))
        self.assertTrue(result.endswith(b'lib/webkit2gtk-4.1\0suffix'))
        self.assertNotIn(old, result)
        with self.assertRaises(ValueError):
            appimage.relocate_webkit(b'unknown layout', old)


def icon_points(source):
    # Fluent uses the BMP Private Use Area. Formatting characters such as the object replacement
    # character used while parsing Markdown are outside it and are never displayed as icons.
    escapes = re.finditer(r'\\u([0-9a-fA-F]{4})|\\u\{([0-9a-fA-F]+)\}|&#[xX]([0-9a-fA-F]+);?', source)
    points = {int(match[match.lastindex], 16) for match in escapes}
    points.update(map(ord, re.findall(r'[\uE000-\uF8FF]', source)))
    return {point for point in points if 0xE000 <= point <= 0xF8FF}


class LinuxIcons(unittest.TestCase):
    def test_private_use_icons_include_literal_glyphs_and_exclude_text_processing_characters(self):
        # spec: setup R23
        sample = r'\uDFFF \uE000 \u{E128} &#xf8ff; \uF900 \uFFFC &#xF0000;' + chr(0xED20)
        self.assertEqual(icon_points(sample), {0xE000, 0xE128, 0xED20, 0xF8FF})

    def test_every_icon_has_an_offline_glyph_and_upstream_bytes(self):
        # spec: setup R23. The Linux UI cannot rely on a Windows-installed font or a CDN.
        config = json.loads((ROOT / 'shared/config/fluent-icons.json').read_text(encoding='utf-8'))
        folder = ROOT / 'apps/windows/ui/src/assets/icons'
        points = set()
        for name, metadata in config['files'].items():
            self.assertEqual(hashlib.sha256((folder / name).read_bytes()).hexdigest(), metadata['sha256'])
            points.update(int(code, 16) for code in metadata['codepoints'])
        self.assertEqual(hashlib.sha256((folder / 'LICENSE').read_bytes()).hexdigest(), config['licenseSha256'])
        used = set()
        for source in (ROOT / 'apps/windows/ui/src').rglob('*'):
            if source.suffix in ('.ts', '.svelte'):
                used.update(icon_points(source.read_text(encoding='utf-8')))
        self.assertTrue(used)
        self.assertFalse(used - points, 'every icon used by the UI needs a bundled glyph')


if __name__ == '__main__':
    unittest.main()
