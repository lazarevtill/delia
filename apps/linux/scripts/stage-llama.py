#!/usr/bin/env python3
"""Stage only the checked llama.cpp server and its libraries for a Linux bundle."""
import argparse
import hashlib
import json
import os
from pathlib import Path
import tarfile
import tempfile
import urllib.request


def matches(path, expected):
    if path.is_symlink() or not path.is_file() or path.stat().st_size != expected["size"]:
        return False
    with path.open("rb") as source:
        digest = hashlib.sha256()
        for chunk in iter(lambda: source.read(1024 * 1024), b""):
            digest.update(chunk)
        return digest.hexdigest() == expected["sha256"]


def stage(config, arch, cache, output):
    selected = config["architectures"][arch]
    archive = selected["archive"]
    cache.mkdir(parents=True, exist_ok=True)
    path = cache / archive["name"]
    if not matches(path, archive):
        with tempfile.NamedTemporaryFile(dir=cache, delete=False) as temporary:
            partial = Path(temporary.name)
            try:
                with urllib.request.urlopen(archive["url"], timeout=60) as source:
                    count = 0
                    for chunk in iter(lambda: source.read(1024 * 1024), b""):
                        count += len(chunk)
                        if count > archive["size"]:
                            raise ValueError("llama.cpp archive exceeds its pinned size")
                        temporary.write(chunk)
                temporary.flush()
                if not matches(partial, archive):
                    raise ValueError("llama.cpp archive failed verification")
                partial.replace(path)
            finally:
                partial.unlink(missing_ok=True)
    output.mkdir(parents=True, exist_ok=True)
    with tarfile.open(path, "r:gz") as source:
        for name, entry in selected["files"].items():
            if Path(name).name != name:
                raise ValueError("bundle file must have a single component")
            destination = output / name
            if not matches(destination, entry):
                # No tar extraction onto disk: symlinks are resolved inside the verified archive,
                # and their verified contents are staged as regular files for Tauri's bundler.
                member = source.extractfile(entry["from"])
                if member is None:
                    raise ValueError("bundle member has no contents")
                data = member.read(entry["size"] + 1)
                if len(data) != entry["size"] or hashlib.sha256(data).hexdigest() != entry["sha256"]:
                    raise ValueError("llama.cpp bundle member failed verification")
                with tempfile.NamedTemporaryFile(dir=output, delete=False) as temporary:
                    partial = Path(temporary.name)
                    try:
                        temporary.write(data)
                        temporary.flush()
                        os.fchmod(temporary.fileno(), 0o755 if entry["executable"] else 0o644)
                        partial.replace(destination)
                    finally:
                        partial.unlink(missing_ok=True)
            destination.chmod(0o755 if entry["executable"] else 0o644)
    # This is exclusively a generated bundle resource folder. A build for another platform
    # must not accidentally retain DLLs, the RPC backend, or unverified old libraries.
    for item in output.iterdir():
        if item.name not in selected["files"]:
            if not item.is_file() and not item.is_symlink():
                raise ValueError("unexpected directory in generated llama bundle")
            item.unlink()


def main():
    root = Path(__file__).resolve().parents[3]
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--arch", required=True, choices=["x86_64", "aarch64"])
    parser.add_argument("--cache", type=Path, default=root / "_prive/linux/archives")
    parser.add_argument("--output", type=Path, default=root / "apps/windows/shell/llama")
    args = parser.parse_args()
    config = json.loads((root / "shared/config/llama-server-linux.json").read_text())
    stage(config, args.arch, args.cache, args.output)


if __name__ == "__main__":
    main()
