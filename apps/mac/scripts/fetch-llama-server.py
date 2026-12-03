"""Stage llama.cpp's server for the Mac app from the checked upstream release bytes; no privileged operations.

Usage: python3 -I fetch-llama-server.py <checkout> <cache>. It downloads the tarball shared/config/llama-server-mac.json
names over https into the cache, reading at most one byte past its pinned size, and keeps it only once its size and
sha256 match. It extracts it with tarfile's data filter and copies exactly the pinned files, each checked by size and
sha256, into apps/mac/Vendor/llama under their published names, and its pinned LICENSE beside the folder as
llama.cpp-LICENSE.txt, with the receipt llama-server-build.json. A staged folder is never staged again: it is reused only
when it, the licence and the receipt match the pins, else the script fails until all three are removed by hand."""
from pathlib import Path
import hashlib, json, shutil, sys, tarfile, tempfile, urllib.request

root = Path(sys.argv[1]).resolve()
config = json.loads((root / 'shared/config/llama-server-mac.json').read_text())
out = root / 'apps/mac/Vendor/llama'
receipt = out.parent / 'llama-server-build.json'
license_file = out.parent / 'llama.cpp-LICENSE.txt'  # beside the folder, so the folder holds only the program and its libraries
pins = dict(version=config['version'], files={name: row['sha256'] for name, row in config['files'].items()},
            license=config['license']['sha256'])


def sha256(path):
    return hashlib.sha256(path.read_bytes()).hexdigest()


def matches(path):
    """True when `path` is the pinned tarball, by size and sha256."""
    return path.stat().st_size == config['archive']['size'] and sha256(path) == config['archive']['sha256']


def staged():
    """The folder's regular files by name and sha256; anything else in it, such as a link or a folder, is a mismatch."""
    entries = list(out.iterdir())
    return {p.name: sha256(p) for p in entries} if all(p.is_file() and not p.is_symlink() for p in entries) else None


if out.exists() or receipt.exists() or license_file.exists():
    if (out.is_dir() and receipt.is_file() and json.loads(receipt.read_text()) == pins and staged() == pins['files']
            and license_file.is_file() and not license_file.is_symlink() and sha256(license_file) == pins['license']):
        raise SystemExit(0)
    raise SystemExit(f'staged-mismatch: remove {out}, {license_file} and {receipt}, then run this again')
cache = Path(sys.argv[2]).resolve()
cache.mkdir(parents=True, exist_ok=True)
row = config['archive']
if not row['url'].startswith('https://'):
    raise SystemExit('archive-url: the tarball comes over https only')
archive = cache / row['name']
if not archive.exists():
    part = archive.with_name(archive.name + '.part')  # takes the tarball's name only once it matches
    with urllib.request.urlopen(row['url'], timeout=60) as response:
        part.write_bytes(response.read(row['size'] + 1))  # a byte past the pinned size shows a longer file
    if not matches(part):
        part.unlink()
        raise SystemExit(f'archive-mismatch: {row["url"]} is not the pinned tarball')
    part.rename(archive)
elif not matches(archive):
    raise SystemExit(f'archive-mismatch: remove {archive}')
out.parent.mkdir(parents=True, exist_ok=True)
stage = Path(tempfile.mkdtemp(dir=out.parent))  # renamed to `out` only once every file matches
try:
    with tempfile.TemporaryDirectory(dir=cache) as work:
        with tarfile.open(archive) as tar:
            tar.extractall(work, filter='data')  # refuses a member outside `work`, an absolute path and a link leaving it
        wanted = [(pin, stage / name) for name, pin in config['files'].items()] + [(config['license'], stage / '.license')]
        for pin, dest in wanted:
            source = Path(work) / config['folder'] / pin['from']
            if not source.is_file() or source.stat().st_size != pin['size'] or sha256(source) != pin['sha256']:
                raise SystemExit(f'file-mismatch: {pin["from"]} in {archive.name} is not the pinned file')
            shutil.copy2(source, dest)
    (stage / '.license').rename(license_file)
    stage.chmod(0o755)
    stage.rename(out)
finally:
    shutil.rmtree(stage, ignore_errors=True)
receipt.write_text(json.dumps(pins, sort_keys=True) + '\n')
