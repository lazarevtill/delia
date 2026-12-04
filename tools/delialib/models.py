"""The models command: fetch a model set of a manifest, by default the one of the app this platform runs, into a models folder,
checking each file's size and sha256 (docs/specs/models.md R3, R4), so the hardware tests and the bench have models
before the app's own downloads exist."""
import errno
import hashlib
import http.client
import os
import ssl
import sys
import urllib.error
import urllib.request
from pathlib import Path

from . import notice

APP = "shared/config/app.json"
CHUNK = 1 << 20


def default_manifest():
    """shared/config/models.json for the Rust apps, shared/config/models-mac.json on macOS."""
    return notice.MODELS_MAC if sys.platform == "darwin" else notice.MODELS


def default_dir(root):
    """The models folder of the data folder (docs/architecture/storage.md), or the one DELIA_MODELS_DIR names."""
    if os.environ.get("DELIA_MODELS_DIR"):
        return Path(os.environ["DELIA_MODELS_DIR"])
    import json

    identifier = json.loads((Path(root) / APP).read_text(encoding="utf-8"))["identifier"]
    if sys.platform == "win32":
        return Path(os.environ["LOCALAPPDATA"]) / identifier / "models"
    if sys.platform == "linux":
        xdg = Path(os.environ.get("XDG_DATA_HOME", ""))
        base = xdg if xdg.is_absolute() else Path.home() / ".local/share"
        if not base.is_absolute():
            raise ValueError("Linux model data needs an absolute XDG_DATA_HOME or home folder")
        return base / identifier / "models"
    return Path.home() / "Library" / "Application Support" / identifier / "models"


def _sha256(path):
    digest = hashlib.sha256()
    with open(path, "rb") as f:
        for block in iter(lambda: f.read(CHUNK), b""):
            digest.update(block)
    return digest.hexdigest()


def _present(path, row):
    """R4: a file already there with its manifest size and sha256 is not fetched again."""
    return path.is_file() and path.stat().st_size == row["size"] and _sha256(path) == row["sha256"]


def _fetch(row, target, opener):
    """Writes the body to <target>.part, never past the manifest size, and renames it over target when the size and
    sha256 match (R3, R4). Returns a mismatch error or None; fetch handles IO errors and cleanup."""
    part = target.with_name(target.name + ".part")
    target.parent.mkdir(parents=True, exist_ok=True)
    digest = hashlib.sha256()
    size = 0
    try:
        response = opener(row["url"])
    except urllib.error.HTTPError as e:
        e.close()  # HTTPError owns a response body even though opener raised.
        raise
    with response, open(part, "wb") as out:
        while size <= row["size"]:
            block = response.read(min(CHUNK, row["size"] + 1 - size))
            if not block:
                break
            size += len(block)
            if size > row["size"]:
                break
            digest.update(block)
            out.write(block)
    if size != row["size"] or digest.hexdigest() != row["sha256"]:
        return f"{row['name']}: size or sha256 differs from the selected model manifest (got {size} bytes)"
    os.replace(part, target)
    return None


def _error_reason(error):
    """Report codes, never raw exception text, which can include URLs, queries or credentials."""
    if isinstance(error, urllib.error.HTTPError):
        return f"HTTP {error.code}"
    if isinstance(error, urllib.error.URLError) and isinstance(error.reason, OSError):
        return _error_reason(error.reason)
    # SSL error numbers are not OS errno values.
    if isinstance(error, OSError) and not isinstance(error, ssl.SSLError) and error.errno in errno.errorcode:
        return os.strerror(error.errno)
    return type(error).__name__


def fetch(root, models_dir, set_name, opener=urllib.request.urlopen, out=None, manifest=None):
    """Fetch every file of the set into models_dir/<set>/... from `manifest`, else default_manifest(); return the
    error lines."""
    out = out or sys.stdout
    manifest = manifest or default_manifest()
    rows, errors = notice._load(Path(root), manifest, notice.MODEL_FIELDS)
    if errors:
        return errors
    rows = [r for r in rows if r["name"].split("/", 1)[0] == set_name]
    if not rows:
        return [f"{manifest}: no rows for the set {set_name}"]
    errors = []
    for row in rows:
        target = Path(models_dir) / row["name"]
        try:
            if _present(target, row):
                print(f"{row['name']}: present", file=out)
                continue
            print(f"{row['name']}: fetching {row['size']} bytes", file=out)
            error = _fetch(row, target, opener)
        except (OSError, http.client.HTTPException) as e:
            error = f"{row['name']}: {_error_reason(e)}"
        if error:
            try:
                target.with_name(target.name + ".part").unlink(missing_ok=True)
            except OSError as e:
                error += f"; cleanup failed: {_error_reason(e)}"
            errors.append(error)
    return errors
