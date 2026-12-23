"""The version check: each app's version is the same everywhere it is written, and a version that was given out, tagged, is never the version of a changed app."""
import json
import re
import subprocess

CARGO = "apps/windows/Cargo.toml"
PACKAGE = "apps/windows/package.json"
LOCK = "apps/windows/package-lock.json"
PROJECT = "apps/mac/project.yml"
NUMBER = r"(\d+\.\d+\.\d+)"
NOT_THE_APP = [":(exclude,glob)**/*.md", ":(exclude)shared/fixtures", ":(exclude)apps/windows/ui/tests"]
# app -> (the file its version is in, the version there, its tag's prefix, what it is built from)
APPS = {
    "Windows and Linux": (CARGO, rf'(?m)^version = "{NUMBER}"', "v", ["apps/windows", "apps/linux", "shared", ":(exclude,glob)shared/config/*mac*", *NOT_THE_APP]),
    "the Mac": (PROJECT, rf'(?m)^\s*CFBundleShortVersionString: "{NUMBER}"', "mac-v", ["apps/mac", "shared", *NOT_THE_APP]),
}


def _git(root, *args):
    """git's exit code in `root`, or None when git cannot run."""
    try:
        return subprocess.run(["git", "-C", str(root), *args], capture_output=True).returncode
    except OSError:
        return None


def _changed(root, tag, paths):
    """Whether the tag exists and the app's tracked files differ from it. A checkout without tags, as CI's, has nothing to compare."""
    return _git(root, "rev-parse", "-q", "--verify", f"refs/tags/{tag}") == 0 and _git(root, "diff", "--quiet", tag, "--", *paths) == 1


def _read(root, file, errors):
    """The file's text, or None with an error line."""
    try:
        return (root / file).read_text(encoding="utf-8")
    except (OSError, ValueError) as e:
        errors.append(f"{file}: {getattr(e, 'strerror', None) or e}")
        return None


def _package_versions(text):
    """The versions a package.json or package-lock.json names for the package itself."""
    data = json.loads(text)
    return {data.get("version"), data.get("packages", {}).get("", data).get("version")}


def check(root):
    errors = []
    for app, (file, pattern, prefix, paths) in APPS.items():
        text = _read(root, file, errors) if (root / file).is_file() else None
        if text is None:
            continue
        found = re.search(pattern, text)
        if not found:
            errors.append(f"{file}: no version of the form 1.2.3")
            continue
        version = found[1]
        for other in (PACKAGE, LOCK) if file == CARGO else ():
            text = _read(root, other, errors) if (root / other).is_file() else None
            if text is None:
                continue
            try:
                if _package_versions(text) != {version}:
                    errors.append(f"{other}: its version is not {version}, the one of {file}")
            except ValueError as e:
                errors.append(f"{other}: {e}")
        if _changed(root, prefix + version, paths):
            errors.append(f"{file}: {version} was given out (tag {prefix}{version}) and {app} changed since: raise the version (docs/operations/build.md#versions)")
    return errors
