"""The fixtures check: all platform test suites read every shared fixture area, unless pending.json says a platform is still to come, and every valid note fixture is canonical."""
import json
import re
from pathlib import Path

from . import docs, rules

FIXTURES = "shared/fixtures"
PENDING = FIXTURES + "/pending.json"
NOTE_VALID = FIXTURES + "/note/valid"
# platform -> (apps folder, test-file suffix, suite name)
# Windows reads a fixture from its Rust tests or from its front-end tests (apps/windows/ui/tests/*.test.ts), as the
# front end holds pure rules of its own; their strings are scanned the same way.
PLATFORMS = {"windows": ("apps/windows/", (".rs", ".ts"), "Rust or front-end"), "mac": ("apps/mac/", ".swift", "Swift"), "linux": ("apps/windows/", (".rs", ".ts"), "Linux Rust or front-end")}
# A Rust raw string r#"…"#, a string "…" with its escapes, a char literal such as '"', or a comment. Scanning from the left
# keeps a // inside a string from starting a comment, and a quote inside a comment from opening a string.
# shortcut: nested block comments and Swift raw or multi-line strings are scanned in their plain form; upgrade if a test trips on one.
TOKEN = re.compile(r"""r(#*)"[\s\S]*?"\1|"(?:\\[\s\S]|[^"\\])*"|'(?:\\.|[^\\'\n])'|//[^\n]*|/\*[\s\S]*?\*/""")


def _literals(text):
    """The string literals of a Rust, Swift or TypeScript file, one per line, without its comments; a TypeScript string in single quotes or a template is not scanned (shortcut: use double quotes for a fixture path)."""
    return "\n".join(m.group(0) for m in TOKEN.finditer(text) if not m.group(0).startswith("/"))


def _pending(root):
    """({area: [platform, …]}, error lines) from shared/fixtures/pending.json; a missing file means nothing is pending."""
    path = root / PENDING
    if not path.exists():
        return {}, []
    try:
        data = json.loads(path.read_text(encoding="utf-8"))
    except OSError as e:
        return {}, [f"{PENDING}: {e.strerror or e}"]
    except ValueError as e:
        return {}, [f"{PENDING}: {e}"]
    if not (isinstance(data, dict) and all(isinstance(v, list) and all(isinstance(p, str) and p in PLATFORMS for p in v) for v in data.values())):
        return {}, [f'{PENDING}: must map each area to a list of platforms, for example {{"note": ["mac"]}}; platforms are {", ".join(PLATFORMS)}']
    return data, []


def _canonical_notes(root):
    """Error lines for the .json files in shared/fixtures/note/valid that are not in canonical form (docs/specs/note.md R1)."""
    if not (docs._exists(root, NOTE_VALID) and (root / NOTE_VALID).is_dir()):  # case-exact, as on Linux
        return []
    errors = []
    # the suffix is compared exactly: a *.json glob also finds X.JSON on Windows
    for path in sorted(p for p in (root / NOTE_VALID).iterdir() if p.suffix == ".json" and p.is_file()):
        rel = f"{NOTE_VALID}/{path.name}"
        try:
            data = path.read_bytes()
            canonical = (json.dumps(json.loads(data.decode("utf-8")), indent=2, ensure_ascii=False, allow_nan=False) + "\n").encode("utf-8")
        except OSError as e:
            errors.append(f"{rel}: {e.strerror or e}")
            continue
        except (ValueError, RecursionError) as e:  # not UTF-8, not JSON, NaN, or a lone surrogate such as "\ud800"
            errors.append(f"{rel}: not UTF-8 JSON: {e}")
            continue
        if canonical != data:
            errors.append(f'{rel}: not in canonical form; write json.dumps(value, indent=2, ensure_ascii=False) + "\\n" (docs/specs/note.md R1)')
    return errors


def check(root):
    """Return the error lines for the fixture areas; an empty list means the check passed."""
    root = Path(root)
    pending, errors = _pending(root)
    if errors:
        return errors
    base = root / FIXTURES
    areas = sorted(p.name for p in base.iterdir() if p.is_dir()) if base.is_dir() else []
    errors += [f"{PENDING}: {area} has no folder {FIXTURES}/{area}; remove from pending.json" for area in pending if area not in areas]
    tests, errors_read = rules.test_files(root)
    errors += errors_read
    literals = [(rel, _literals(text), text) for rel, text in tests]
    def eligible(platform, rel, source):
        if platform != "linux":
            return True
        if "#![cfg(windows)]" in source:
            return False
        # A native Linux adapter replaces its Windows sibling. Common files still count.
        path = root / rel
        return not (path.parent / "linux" / path.name).is_file()
    for area in areas:
        reference = re.compile(r"(?<![\w-])fixtures/" + re.escape(area) + r"(?![\w-])")
        for platform, (folder, suffix, suite) in PLATFORMS.items():
            reads = any(rel.startswith(folder) and rel.endswith(suffix) and reference.search(text) and eligible(platform, rel, source) for rel, text, source in literals)
            if reads and platform in pending.get(area, []):
                errors.append(f"{PENDING}: {area} is listed for {platform} but a {suite} test under {folder} already reads fixtures/{area}; remove from pending.json")
            elif not reads and platform not in pending.get(area, []):
                errors.append(f"{FIXTURES}/{area}: no {suite} test under {folder} reads fixtures/{area}; add one, or list {platform} for it in pending.json")
    return errors + _canonical_notes(root)
