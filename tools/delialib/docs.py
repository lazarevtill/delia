"""The docs check and the generated doc index (docs/README.md)."""
import codecs
import itertools
import os
import re
from pathlib import Path
from urllib.parse import unquote

FOLDERS = ("specs", "architecture", "platforms", "operations", "development", "brand")
INDEX_SCOPE = "Every doc in this repository, one line each: its title and what it covers."
STALE = "docs/README.md is stale; run: python tools/delia.py docs --write"
MODULE_GLOBS = ("apps/windows/crates/*", "apps/windows/shell", "apps/mac/Packages/*", "apps/mac/Packages/*/Sources/*", "apps/mac/App")
MODULE_DOC_FOLDERS = ("specs", "architecture")

TITLE = re.compile(r"# (?=\S)")
# a heading, list item, table row, quote, HTML, code fence or thematic break (---): not a plain paragraph line
NOT_PLAIN = re.compile(r"\s*(?:#{1,6}(?:\s|$)|(?:[-*+]|\d+[.)])(?:\s|$)|[|><]|```|~~~|(?P<rule>[-*_])(?:\s*(?P=rule)){2,}\s*$)")
DELIMITER_ROW = re.compile(r"\s*\|?\s*:?-+:?\s*(?:\|\s*:?-+:?\s*)*\|?\s*$")  # the "--- | :-:" row under a table's header row
FENCE = re.compile(r"\s*(`{3,}(?=[^`]*$)|~{3,})")  # a backtick fence's info string holds no backtick
CODE = re.compile(r"`([^`]+)`")
PATH = re.compile(r"(?:apps|shared|tools|docs|plans|\.github)/\S*\Z", re.IGNORECASE)  # a wrong-case prefix is a wrong path
DEST = r"<?((?:[^\s()<>]|\([^\s()<>]*\))+)>?"  # a link target; it may hold one level of balanced parentheses: a_(b).md
LINK_TITLE = r"(?:\s+(?:\"[^\"]*\"|'[^']*'|\([^()]*\)))?"
LINK = re.compile(r"!?\[[^\]]*\]\(\s*" + DEST + LINK_TITLE + r"\s*\)")
DEFINITION = re.compile(r"^ {0,3}\[(?!\^)[^\]]+\]:\s*" + DEST + LINK_TITLE + r"\s*$")  # [ref]: target; [^1]: is a footnote
SCHEME = re.compile(r"[A-Za-z][A-Za-z0-9+.-]*:")
HEADING = re.compile(r"#{1,3} \S")


def _fenced(text):
    """([(number, line) outside fenced code blocks], number of the line that opens a fence never closed, or None).

    As in CommonMark, a fence closes only with the same character, at least as many of them, and nothing after.
    """
    outside, fence, opened = [], None, None
    for n, line in enumerate(text.splitlines(), 1):
        m = FENCE.match(line)
        if fence is None and m:
            fence, opened = m.group(1), n
        elif fence is None:
            outside.append((n, line))
        elif m and m.group(1)[0] == fence[0] and len(m.group(1)) >= len(fence) and not line[m.end():].strip():
            fence = None
    return outside, (opened if fence else None)


def _lines(text):
    """(number, line) for each line outside fenced code blocks."""
    return _fenced(text)[0]


def _head(text):
    """(title or None, scope line, the line after it) of a doc; the scope line is the first non-empty line after the title."""
    lines = text.splitlines()
    title = lines[0][2:].strip() if lines and TITLE.match(lines[0]) else None
    rest = list(itertools.dropwhile(lambda line: not line.strip(), lines[1:])) + ["", ""]
    return title, rest[0].strip(), rest[1]


def _exists(base, rel):
    """Whether rel exists under base with exactly this case, as on Linux; Windows and macOS ignore case."""
    here = Path(base)
    for part in Path(rel).parts:
        if part == "..":
            here = here.parent
            continue
        try:
            if part not in os.listdir(here):
                return False
        except OSError:  # not a folder, or unreadable
            return False
        here = here / part
    return not Path(rel).anchor


def _generated(root):
    """(folders, error lines): the folders the root .gitignore names by their path from the root, as `a/b/`, build
    outputs that a fresh checkout lacks, so a doc may name a path in them that does not exist. No .gitignore, none."""
    try:
        lines = (Path(root) / ".gitignore").read_text(encoding="utf-8").splitlines()
    except FileNotFoundError:
        return (), []
    except (OSError, ValueError) as e:  # unreadable, or bad UTF-8
        return (), [f".gitignore: {getattr(e, 'strerror', None) or e}"]
    folders = (line.strip().lstrip("/") for line in lines if not line.strip().startswith(("#", "!")))
    return tuple(f for f in folders if f.endswith("/") and "/" in f[:-1] and not any(c in f for c in "*?[\\")), []


def read(path):
    """The text of a doc. Raises ValueError, with a message that names no file, for a BOM or for invalid UTF-8."""
    data = Path(path).read_bytes()
    if data.startswith(codecs.BOM_UTF8):
        raise ValueError("starts with a UTF-8 BOM; save it without one")
    try:
        return data.decode("utf-8")
    except UnicodeDecodeError:
        raise ValueError("is not valid UTF-8; save it as UTF-8") from None


def _md_files(folder, deep=True):
    """The .md files in folder, and below it if deep, in name order.

    The suffix is compared exactly: a *.md glob also finds X.MD on Windows, but not on Linux.
    """
    paths = folder.rglob("*") if deep else folder.glob("*")
    return sorted((p for p in paths if p.suffix == ".md" and p.is_file()), key=lambda p: p.as_posix())


def _docs(root):
    """docs/**/*.md except the generated index."""
    readme = root / "docs" / "README.md"
    return [p for p in _md_files(root / "docs") if p != readme]


def _modules(root):
    return [p for pattern in MODULE_GLOBS for p in sorted(root.glob(pattern)) if p.is_dir()]


def _named_in_docs(root):
    """Every backticked span in the docs that may name a module."""
    spans = set()
    for folder in MODULE_DOC_FOLDERS:
        for doc in _md_files(root / "docs" / folder):
            try:
                text = read(doc)
            except (OSError, ValueError):  # the doc check reports it
                continue
            for _, line in _lines(text):
                spans.update(CODE.findall(line))
    return spans


def _doc_errors(root, doc, generated=()):
    rel = doc.relative_to(root).as_posix()
    errors = []
    folder = doc.relative_to(root / "docs").parts
    if len(folder) != 2 or folder[0] not in FOLDERS:
        errors.append(f"{rel}: not in the index; a doc must sit directly inside docs/<folder>, where <folder> is one of {', '.join(FOLDERS)}")
    try:
        text = read(doc)
    except (OSError, ValueError) as e:
        return errors + [f"{rel}: {getattr(e, 'strerror', None) or e}"]
    title, scope, after = _head(text)
    if title is None:
        errors.append(f"{rel}:1: line 1 must be '# <Title>'")
    elif not scope or NOT_PLAIN.match(scope) or ("|" in scope and DELIMITER_ROW.match(after)):
        errors.append(f"{rel}: no scope line; the first non-empty line after the title must be a plain sentence, not a heading, list, table, quote, HTML, code fence or rule")
    lines, unclosed = _fenced(text)
    if unclosed:
        errors.append(f"{rel}:{unclosed}: this code fence is never closed, so the rest of the doc is not checked")
    for n, line in lines:
        for span in CODE.findall(line):
            in_generated = ".." not in span.split("/") and (span + "/").startswith(generated)  # a .. can leave the folder
            if PATH.match(span) and not _exists(root, span) and not in_generated:
                errors.append(f"{rel}:{n}: `{span}` does not exist")
        for target in LINK.findall(CODE.sub("", line)) + DEFINITION.findall(line):
            path = unquote(re.split(r"[#?]", target, maxsplit=1)[0])
            if path and not SCHEME.match(target) and not _exists(doc.parent, path):
                errors.append(f"{rel}:{n}: link {target} does not resolve")
    return errors


def check(root):
    """Return the error lines for the docs; an empty list means the check passed."""
    root = Path(root)
    generated, errors = _generated(root)
    for doc in _docs(root):
        errors += _doc_errors(root, doc, generated)
    readme = root / "docs" / "README.md"
    try:
        if not readme.is_file() or readme.read_bytes() != index(root).encode("utf-8"):
            errors.append(STALE)
    except OSError as e:
        errors.append(f"docs/README.md: {e.strerror or e}")
    spans = _named_in_docs(root)
    for module in _modules(root):
        rel = module.relative_to(root).as_posix()
        if not any(s.rstrip("/") == rel or s.startswith(rel + "/") or s == module.name for s in spans):
            errors.append(f"module {rel} is not named in any doc under docs/specs/ or docs/architecture/")
    return errors


def index(root):
    """The text of docs/README.md."""
    root = Path(root)
    out = ["# Delia docs", "", INDEX_SCOPE]
    for folder in FOLDERS:
        entries = []
        for doc in _md_files(root / "docs" / folder, deep=False):
            try:
                title, scope, _ = _head(read(doc))
            except (OSError, ValueError):  # the doc check reports it
                title, scope = None, ""
            entries.append(f"- [{title or doc.stem}]({folder}/{doc.name}) — {scope}")
        if entries:
            out += ["", f"## {folder}", ""] + entries
    return "\n".join(out) + "\n"


def write_index(root):
    """Write docs/README.md; return an error line if it cannot be written."""
    try:
        with open(Path(root) / "docs" / "README.md", "w", encoding="utf-8", newline="\n") as f:
            f.write(index(root))
    except OSError as e:
        return [f"docs/README.md: {e.strerror or e}"]
    return []


def outline(text):
    """The #, ## and ### heading lines of a doc, in order."""
    return [line.rstrip() for _, line in _lines(text) if HEADING.match(line)]
