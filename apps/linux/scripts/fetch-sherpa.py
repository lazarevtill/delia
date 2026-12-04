#!/usr/bin/env python3
"""Download and verify the pinned Linux sherpa-onnx archives before Cargo can use them."""
import argparse
import hashlib
import json
from pathlib import Path
import platform
import urllib.request


def main():
    root = Path(__file__).resolve().parents[3]
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--arch", choices=["x86_64", "aarch64", "all"], default=platform.machine())
    parser.add_argument("--output", type=Path, default=root / "_prive/linux/archives")
    args = parser.parse_args()
    config = json.loads((root / "shared/config/sherpa-linux.json").read_text())
    args.output.mkdir(parents=True, exist_ok=True)
    for arch, archive in config["archives"].items():
        if args.arch not in (arch, "all"):
            continue
        path = args.output / archive["name"]
        def valid(candidate):
            if not candidate.is_file() or candidate.stat().st_size != archive["size"]:
                return False
            digest = hashlib.sha256()
            with candidate.open("rb") as source:
                for chunk in iter(lambda: source.read(1024 * 1024), b""):
                    digest.update(chunk)
            return digest.hexdigest() == archive["sha256"]
        if not valid(path):
            partial = path.with_suffix(path.suffix + ".part")
            try:
                with urllib.request.urlopen(archive["url"], timeout=60) as source, partial.open("wb") as out:
                    count = 0
                    for chunk in iter(lambda: source.read(1024 * 1024), b""):
                        count += len(chunk)
                        if count > archive["size"]:
                            raise ValueError("archive exceeds its pinned size")
                        out.write(chunk)
                if not valid(partial):
                    raise ValueError("archive does not match its pinned size and SHA-256")
                partial.replace(path)
            finally:
                partial.unlink(missing_ok=True)
        print("Verified " + path.name)


if __name__ == "__main__":
    main()
