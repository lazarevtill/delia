#!/usr/bin/env python3
"""llama.cpp's server inside a built Delia.app, `Contents/Helpers/llama` (docs/operations/build.md#mac).

Usage: check-llama-server.py Debug|Release, after that build of the app. The folder holds exactly the files
shared/config/llama-server-mac.json pins, each a regular arm64 file that Xcode signed as it signed the app, not the
linker's ad-hoc signature it came with, and passing `codesign --verify --strict`; every `@rpath/` library they load is one
of those files, and every other is macOS's own; the app passes `codesign --verify --deep --strict`; and
`llama-server --version` exits 0 naming the pinned build, which loads every library and needs no model and no network.
Nothing else is run. The app's Contents/Resources holds the checkout's notices, asset licence and llama.cpp's own licence,
llama.cpp-LICENSE.txt, of the pinned sha256."""
import hashlib
import json
import re
from pathlib import Path
import subprocess
import sys

root = Path(__file__).resolve().parents[3]
configuration = sys.argv[1]
assert configuration in ('Debug', 'Release'), configuration
app = root / 'apps/mac/DerivedData/Build/Products' / configuration / 'Delia.app'
folder = app / 'Contents/Helpers/llama'
config = json.loads((root / 'shared/config/llama-server-mac.json').read_text())
pins = config['files']
timeout = json.loads((root / 'shared/config/mac-capture-checks.json').read_text())['timeoutSeconds']
if not folder.is_dir():
    raise SystemExit(f'Build {configuration} Delia before the llama.cpp check: no {folder}')


def run(*command):
    return subprocess.run(command, check=True, capture_output=True, text=True, timeout=timeout)


def signer(path):
    """Who signed `path` and the signature's flags, as `codesign -dv` prints them."""
    text = run('codesign', '-dv', str(path)).stderr
    return re.findall(r'flags=\S+', text) + re.findall(r'^(?:Signature|Authority|TeamIdentifier)=.*$', text, re.MULTILINE)


assert sorted(p.name for p in folder.iterdir()) == sorted(pins), f'{folder} holds {sorted(p.name for p in folder.iterdir())}'
app_signer = signer(app)
for name in pins:
    path = folder / name
    assert path.is_file() and not path.is_symlink(), f'{name} is not a regular file'
    assert run('lipo', '-archs', str(path)).stdout.split() == ['arm64'], f'{name} is not arm64 alone'
    run('codesign', '--verify', '--strict', str(path))
    # Xcode signs a copied file keeping the option flags it came with, none from the tarball, so not the app's runtime flag.
    assert signer(path) == app_signer, (f'{name} is signed {signer(path)}, the app {app_signer}: a file never signed again keeps '
                                        "the linker's signature, and a copied one the tarball's flags, so the app's runtime flag "
                                        'must be set on it too (docs/platforms/mac.md#signing)')
    for line in run('otool', '-L', str(path)).stdout.splitlines()[1:]:
        library = line.strip().split(' (')[0]
        if library.startswith('@rpath/'):
            assert library[len('@rpath/'):] in pins, f'{name} loads {library}, which the folder does not hold'
        else:
            assert library.startswith(('/usr/lib/', '/System/Library/')), f'{name} loads {library}'
run('codesign', '--verify', '--deep', '--strict', str(app))
for notice in ('NOTICE.md', 'LICENSE-ASSETS.md', 'shared/licenses/OpenMDW-1.1.txt'):
    resource = app / 'Contents/Resources' / Path(notice).name
    assert resource.is_file() and resource.read_bytes() == (root / notice).read_bytes(), f'the app does not ship {notice}'
license_file = app / 'Contents/Resources/llama.cpp-LICENSE.txt'
assert license_file.is_file() and hashlib.sha256(license_file.read_bytes()).hexdigest() == config['license']['sha256'], \
    "the app does not ship llama.cpp's pinned licence"
output = run(str(folder / 'llama-server'), '--version').stderr  # a warning may come before the version line
build = f'(build {config["version"].lstrip("b")},'
version = next((line for line in output.splitlines() if build in line), None)
assert version, f'llama-server --version names no {build}:\n{output}'
print(f'check-llama-server: {configuration} holds the {len(pins)} pinned files, arm64, signed as the app is, NOTICE.md, LICENSE-ASSETS.md and '
      f"llama.cpp's licence, and llama-server says {version.strip()}")
