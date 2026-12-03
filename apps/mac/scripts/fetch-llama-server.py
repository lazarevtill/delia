"""Stage llama.cpp's server for the Mac app from the checked upstream release bytes; no privileged operations.

Usage: python3 -I fetch-llama-server.py <checkout> <cache>. It downloads the tarball shared/config/llama-server-mac.json
names into the cache, checks its size and sha256, extracts it with tarfile's data filter and copies exactly the pinned
files, each checked by size and sha256, into apps/mac/Vendor/llama under their published names, with the receipt
llama-server-build.json beside the folder. A staged folder is never staged again: it is reused only when it and its
receipt match the pins, else the script fails until both are removed by hand."""
from pathlib import Path
import hashlib, json, shutil, sys, tarfile, tempfile, urllib.request

root = Path(sys.argv[1]).resolve()
config = json.loads((root / 'shared/config/llama-server-mac.json').read_text())
out = root / 'apps/mac/Vendor/llama'
receipt = out.parent / 'llama-server-build.json'
pins = dict(version=config['version'], files={name: row['sha256'] for name, row in config['files'].items()})


def sha256(path):
    return hashlib.sha256(path.read_bytes()).hexdigest()


def staged():
    """The folder's regular files by name and sha256; anything else in it, such as a link or a folder, is a mismatch."""
    entries = list(out.iterdir())
    return {p.name: sha256(p) for p in entries} if all(p.is_file() and not p.is_symlink() for p in entries) else None


if out.exists() or receipt.exists():
    if out.is_dir() and receipt.is_file() and json.loads(receipt.read_text()) == pins and staged() == pins['files']:
        raise SystemExit(0)
    raise SystemExit(f'staged-mismatch: remove {out} and {receipt}, then run this again')
cache = Path(sys.argv[2]).resolve()
cache.mkdir(parents=True, exist_ok=True)
row = config['archive']
archive = cache / row['name']
if not archive.exists():
    with urllib.request.urlopen(row['url'], timeout=60) as response, archive.open('xb') as dest:
        shutil.copyfileobj(response, dest)
if archive.stat().st_size != row['size'] or sha256(archive) != row['sha256']:
    raise SystemExit(f'archive-mismatch: remove {archive}')
out.parent.mkdir(parents=True, exist_ok=True)
stage = Path(tempfile.mkdtemp(dir=out.parent))  # renamed to `out` only once every file matches
try:
    with tempfile.TemporaryDirectory(dir=cache) as work:
        with tarfile.open(archive) as tar:
            tar.extractall(work, filter='data')  # refuses a member outside `work`, an absolute path and a link leaving it
        for name, pin in config['files'].items():
            source = Path(work) / config['folder'] / pin['from']
            if not source.is_file() or source.stat().st_size != pin['size'] or sha256(source) != pin['sha256']:
                raise SystemExit(f'file-mismatch: {pin["from"]} in {archive.name} is not the pinned file')
            shutil.copy2(source, stage / name)
    stage.chmod(0o755)
    stage.rename(out)
finally:
    shutil.rmtree(stage, ignore_errors=True)
receipt.write_text(json.dumps(pins, sort_keys=True) + '\n')
