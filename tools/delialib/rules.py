"""The rules check: every live spec rule has a test that names it, unless the spec's fixture area is pending on every platform, and every tag in a test names a live rule."""
import os
import re
from pathlib import Path

from . import docs
from .strings import SKIP_DIRS

# "- **R3** …", "- **R3** (manual) …" and "- **R3 (retired)** …": a marker counts only right after the label
RULE = re.compile(r"- \*\*R(\d+)(?: \((retired|manual)\))?\*\*(?: \((retired|manual)\))?")
ITEM = re.compile(r"(?:[-*+]|\d+[.)])(?:\s|$)")  # an unindented list item
INDENTED_RULE = re.compile(r"\s+(?:[-*+]|\d+[.)])\s+\*\*R\d")  # "  - **R5** …"
RULES_HEADING = re.compile(r"\s*#{1,6}[ \t]+rules", re.IGNORECASE)  # "### Rules", "## rules", "  ## Rules", "## Rules and limits"
# "spec: setup R22 R23" and "spec: setup R22 recording R30": each spec's name, then its rules
TAG = re.compile(r"(?<!\w)spec:((?: +(?!R\d)[\w-]+(?: +R\d+)+)+)(?!\w)")
GROUP = re.compile(r"((?!R\d)[\w-]+)((?: +R\d+)+)")


def _spec_rules(text):
    """({number: (status, line)}, [(line, problem)]) for the ## Rules section of a spec.

    The status is "live", "retired" or "manual". A malformed rule is never silently dropped: inside the section, an
    unindented list item that is not a rule, or an indented one that starts like a rule, is a problem; other indented
    sub-bullets are free text. Outside the section, a heading other than the title that starts with "rules" is a problem.
    """
    found, problems, inside = {}, [], False
    for n, line in docs._lines(text):
        if line.startswith("## "):
            inside = line.rstrip() == "## Rules"
        if not inside and n > 1 and RULES_HEADING.match(line):
            problems.append((n, "the rules heading must be exactly '## Rules'"))
        elif inside and (m := RULE.match(line)):
            number = int(m.group(1))
            if number in found:
                problems.append((n, f"duplicate rule R{number}"))
            else:
                found[number] = (m.group(2) or m.group(3) or "live", n)
        elif inside and ITEM.match(line):
            problems.append((n, "not a rule; write '- **R<n>** …'"))
        elif inside and INDENTED_RULE.match(line):
            problems.append((n, "an indented rule is not read; write '- **R<n>** …' at the start of the line"))
    return found, problems


def test_files(root):
    """([(path relative to root, text)], error lines) for the test files under apps/ and tools/.

    A test file sits inside a folder named `tests` (Cargo integration tests, the front-end tests, the tool tests),
    `Tests` (Swift package tests) or `AppTests` (the Mac app's tests), or is a Rust file that holds #[cfg(test)].
    Bytes that are not UTF-8 are replaced: tags and the strings searched for are ASCII.
    """
    found, errors = [], []
    for folder, dirs, names in (step for top in ("apps", "tools") for step in os.walk(root / top)):
        dirs[:] = sorted(d for d in dirs if d not in SKIP_DIRS)
        by_path = bool({"tests", "Tests", "AppTests"} & set(Path(folder).relative_to(root).parts))
        for name in sorted(names):
            path = Path(folder, name)
            rel = path.relative_to(root).as_posix()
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
            found, problems = _spec_rules(docs.read(path))
        except (OSError, ValueError) as e:
            specs[path.stem] = None
            errors.append(f"{rel}: {getattr(e, 'strerror', None) or e}")
            continue
        specs[path.stem] = found
        errors += [f"{rel}:{n}: {problem}" for n, problem in problems]
    tests, read_errors = test_files(root)
    errors += read_errors
    tagged = set()
    for rel, text in tests:
        for m in TAG.finditer(text):
            start = text.rfind("\n", 0, m.start()) + 1
            # A Python test's tag is a comment line: the tool tests also hold tags in strings, as data.
            if rel.endswith(".py") and not text[start : m.start()].lstrip().startswith("#"):
                continue
            line = text.count("\n", 0, m.start()) + 1
            for stem, named in GROUP.findall(m.group(1)):
                if stem not in specs:
                    errors.append(f"{rel}:{line}: 'spec: {stem}{named}' names no spec; there is no docs/specs/{stem}.md")
                    continue
                if specs[stem] is None:  # an unreadable spec is reported above
                    continue
                for number in (int(r[1:]) for r in named.split()):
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
