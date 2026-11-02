"""The config check: the app identity in each app's config files equals shared/config/app.json."""
import json
import re
from pathlib import Path

APP = "shared/config/app.json"
TAURI = "apps/windows/shell/tauri.conf.json"
PROJECT = "apps/mac/project.yml"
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


def check(root):
    """Return the error lines for the app identity; a config file that does not exist yet is skipped."""
    root = Path(root)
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
