"""The config check: the app identity in each app's config files equals shared/config/app.json, Windows CI's
sherpa-onnx archive is the version the speech crate pins, and the Windows window lets media come from the playback
scheme of shared/config/playback.json."""
import json
import re
from pathlib import Path

APP = "shared/config/app.json"
PLAYBACK = "shared/config/playback.json"
TAURI = "apps/windows/shell/tauri.conf.json"
PROJECT = "apps/mac/project.yml"
WORKFLOW = ".github/workflows/windows.yml"
SPEECH = "apps/windows/crates/delia-speech/Cargo.toml"
ARCHIVE = re.compile(r"^[ \t]*SHERPA_ONNX_VERSION:[ \t]*(\S+)", re.MULTILINE)
PIN = re.compile(r'^sherpa-onnx = \{ version = "=([^"]+)"', re.MULTILINE)
BUNDLE_ID = re.compile(r"^[ \t]*PRODUCT_BUNDLE_IDENTIFIER:[ \t]*(.*?)[ \t\r]*$", re.MULTILINE)  # no \s: it would cross lines


def _json(root, rel):
    """(parsed object or None, error lines) for a JSON file whose top level must be an object."""
    try:
        data = json.loads((root / rel).read_text(encoding="utf-8"))
    except OSError as e:
        return None, [f"{rel}: {e.strerror or e}"]
    except ValueError as e:  # bad JSON or bad UTF-8
        return None, [f"{rel}: {e}"]
    return (data, []) if isinstance(data, dict) else (None, [f"{rel}: must be a JSON object"])


def _differs(rel, key, found, expected):
    if found == expected:
        return []
    return [f"{rel}: {key} is {json.dumps(found)} but {APP} says {json.dumps(expected)}"]


def _sherpa(root):
    """Error lines unless Windows CI downloads the sherpa-onnx archive of the version the speech crate pins."""
    workflow, crate = root / WORKFLOW, root / SPEECH
    if not (workflow.exists() and crate.exists()):
        return []
    try:
        found = ARCHIVE.findall(workflow.read_text(encoding="utf-8"))
        pinned = PIN.findall(crate.read_text(encoding="utf-8"))
    except (OSError, ValueError) as e:
        return [f"{WORKFLOW}: {getattr(e, 'strerror', None) or e}"]
    if len(found) != 1 or len(pinned) != 1:
        return [f"{WORKFLOW} needs one SHERPA_ONNX_VERSION and {SPEECH} one sherpa-onnx pin"]
    if found[0] != pinned[0]:
        return [f"{WORKFLOW}: SHERPA_ONNX_VERSION is {found[0]} but {SPEECH} pins sherpa-onnx ={pinned[0]}"]
    return []


def check(root):
    """Return the error lines for the app identity and the archive; a file that does not exist yet is skipped."""
    root = Path(root)
    return _identity(root) + _sherpa(root) + _playback(root)


def _playback(root):
    """Error lines unless the Windows content security policy's media-src names the playback scheme's origin."""
    if not ((root / TAURI).exists() and (root / PLAYBACK).exists()):
        return []
    conf, errors = _json(root, TAURI)
    playback, more = _json(root, PLAYBACK)
    if conf is None or playback is None:
        return errors + more
    scheme = playback.get("scheme")
    if not isinstance(scheme, str) or not scheme:
        return [f"{PLAYBACK}: needs scheme, a non-empty string"]
    csp = ((conf.get("app") or {}).get("security") or {}).get("csp") or ""
    media = [part.split()[1:] for part in str(csp).split(";") if part.split()[:1] == ["media-src"]]
    origin = f"http://{scheme}.localhost"
    if not any(origin in sources for sources in media):
        return [f"{TAURI}: the csp's media-src must name {origin}, the scheme of {PLAYBACK}"]
    return []


def _identity(root):
    tauri, project = root / TAURI, root / PROJECT
    if not (tauri.exists() or project.exists()):
        return []
    app, errors = _json(root, APP)
    if app is None:
        return errors
    if not all(isinstance(app.get(key), str) and app[key] for key in ("identifier", "displayName", "repo")):
        return [f"{APP}: needs identifier, displayName and repo, each a non-empty string"]
    if tauri.exists():
        conf, errors = _json(root, TAURI)
        if conf is not None:
            errors += _differs(TAURI, "identifier", conf.get("identifier"), app["identifier"])
            errors += _differs(TAURI, "productName", conf.get("productName"), app["displayName"])
    if project.exists():
        try:
            ids = BUNDLE_ID.findall(project.read_text(encoding="utf-8"))
        except (OSError, ValueError) as e:
            return errors + [f"{PROJECT}: {getattr(e, 'strerror', None) or e}"]
        if not ids:
            errors.append(f"{PROJECT}: no PRODUCT_BUNDLE_IDENTIFIER line; it must be {app['identifier']}")
        for found in ids:
            errors += _differs(PROJECT, "PRODUCT_BUNDLE_IDENTIFIER", found.strip("\"'"), app["identifier"])
    return errors
