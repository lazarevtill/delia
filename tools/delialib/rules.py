"""The rules check: every live spec rule has a test that names it, unless the spec's fixture area is pending on every platform, and every tag in a test names a live rule."""
import os
import re
from pathlib import Path

from . import docs
from .strings import SKIP_DIRS

RULE = re.compile(r"[-*] \*\*R(\d+)\b")  # "- **R3** …" and "- **R3 (retired)** …"
MARK = re.compile(r"\((retired|manual)\)")
TAG = re.compile(r"(?<!\w)spec: ([\w-]+)((?: +R\d+)+)(?!\w)")


def _spec_rules(text):
    """({number: (status, line)}, [(number, line)] of repeated numbers) for the ## Rules section of a spec.

    The status is "live", "retired" or "manual"; a marker counts on the first line of the rule.
    """
    found, repeated, inside = {}, [], False
    for n, line in docs._lines(text):
        if line.startswith("## "):
            inside = line.rstrip() == "## Rules"
        elif inside and (m := RULE.match(line)):
            number = int(m.group(1))
            if number in found:
                repeated.append((number, n))
            else:
                mark = MARK.search(line)
                found[number] = (mark.group(1) if mark else "live", n)
    return found, repeated


def test_files(root):
    """([(path relative to root, text)], error lines) for the test files under apps/.

    A test file has `test` or `Tests` in its path, or is a Rust file that holds #[cfg(test)].
    Bytes that are not UTF-8 are replaced: tags and the strings searched for are ASCII.
    """
    found, errors = [], []
    for folder, dirs, names in os.walk(root / "apps"):
        dirs[:] = sorted(d for d in dirs if d not in SKIP_DIRS)
        for name in sorted(names):
            path = Path(folder, name)
            rel = path.relative_to(root).as_posix()
            by_path = "test" in rel or "Tests" in rel
            if not by_path and path.suffix != ".rs":
                continue
            try:
                text = path.read_text(encoding="utf-8", errors="replace")
            except OSError as e:
                errors.append(f"{rel}: {e.strerror or e}")
                continue
            if by_path or "#[cfg(test)]" in text:
                found.append((rel, text))
    return found, errors


def check(root):
    """Return the error lines for the specs' rules and the tests' tags; an empty list means the check passed."""
    root = Path(root)
    specs, errors = {}, []  # stem -> {number: (status, line)}, or None when the spec cannot be read
    for path in docs._md_files(root / "docs" / "specs", deep=False):
        rel = path.relative_to(root).as_posix()
        try:
            found, repeated = _spec_rules(docs.read(path))
        except (OSError, ValueError) as e:
            specs[path.stem] = None
            errors.append(f"{rel}: {getattr(e, 'strerror', None) or e}")
            continue
        specs[path.stem] = found
        errors += [f"{rel}:{n}: duplicate rule R{number}" for number, n in repeated]
    tests, read_errors = test_files(root)
    errors += read_errors
    tagged = set()
    for rel, text in tests:
        for m in TAG.finditer(text):
            stem = m.group(1)
            line = text.count("\n", 0, m.start()) + 1
            if stem not in specs:
                errors.append(f"{rel}:{line}: '{m.group(0)}' names no spec; there is no docs/specs/{stem}.md")
            elif specs[stem] is not None:  # an unreadable spec is reported above
                for number in (int(r[1:]) for r in m.group(2).split()):
                    status = specs[stem].get(number, ("missing",))[0]
                    if status == "missing":
                        errors.append(f"{rel}:{line}: R{number} is not a rule of docs/specs/{stem}.md")
                    elif status == "retired":
                        errors.append(f"{rel}:{line}: R{number} of {stem} is retired; a test names only a live rule")
                    else:
                        tagged.add((stem, number))
    from . import fixtures  # here, not at the top: fixtures imports this module

    pending, _ = fixtures._pending(root)  # the fixtures check reports a bad pending.json
    for stem, found in specs.items():
        if set(fixtures.PLATFORMS) <= set(pending.get(stem, [])):
            continue  # its fixture area is pending on every platform, so no suite can tag its rules yet
        for number, (status, n) in (found or {}).items():
            if status == "live" and (stem, number) not in tagged:
                errors.append(f"docs/specs/{stem}.md:{n}: R{number} has no test that names it; add 'spec: {stem} R{number}' to a test, or mark the rule (manual)")
    return errors
