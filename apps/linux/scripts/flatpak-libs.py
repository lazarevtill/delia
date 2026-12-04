#!/usr/bin/env python3
"""Supply optional AppIndicator libraries absent from the pinned GNOME runtime."""
import argparse
import importlib.util
from pathlib import Path
import shutil

spec = importlib.util.spec_from_file_location('appimage', Path(__file__).with_name('appimage.py'))
appimage = importlib.util.module_from_spec(spec)
spec.loader.exec_module(appimage)

parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument('--arch', required=True, choices=['x86_64', 'aarch64'])
parser.add_argument('--runtime-files', required=True, type=Path)
parser.add_argument('--output', required=True, type=Path)
args = parser.parse_args()
triple = args.arch + '-linux-gnu'
source = Path('/usr/lib') / triple
provided = [args.runtime_files / 'lib' / triple, args.runtime_files / 'lib']
args.output.mkdir(parents=True, exist_ok=True)
pending, seen = ['libayatana-appindicator3.so.1'], set()
while pending:
    name = pending.pop()
    if name in seen or any((folder / name).exists() for folder in provided):
        continue
    seen.add(name)
    path = source / name
    if not path.is_file() or appimage.package.elf_arch(path) != args.arch:
        raise ValueError('missing target library: ' + name)
    shutil.copy2(path, args.output / name)
    pending.extend(appimage.dependencies(path))
