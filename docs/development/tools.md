# The delia.py tool

The commands of `tools/delia.py`, their exit codes and the rules of the docs check and the strings check. Code: `tools/delia.py`, `tools/delialib/`.

Run every command from the repository root. The tool uses only the Python standard library and needs Python 3.9 or later. It runs on Windows and on the Mac.

## Commands

| Command | What it does |
|---|---|
| `python tools/delia.py check` | Runs every check. This is the one command to run before a commit. |
| `python tools/delia.py docs` | Runs the docs check alone. |
| `python tools/delia.py docs --write` | Regenerates `docs/README.md`, then runs the docs check. |
| `python tools/delia.py strings` | Writes the three generated string files from `shared/strings/catalog.json`. If the catalog has errors, it prints them and writes nothing. See [Strings](strings.md). |
| `python tools/delia.py outline <doc>` | Prints the `#`, `##` and `###` headings of one doc, in order, so a reader can pick a section without opening the file. |

## Exit codes

| Code | Meaning |
|---|---|
| 0 | Every check passed, or `outline` printed the headings. |
| 1 | A check failed, or `outline` could not read the doc (missing, not UTF-8, or with a BOM). Each error is one line on stderr. |
| 2 | Wrong usage: an unknown command or a missing argument. The usage text is on stderr. |

## The docs check

It reads every `.md` file under `docs/` except `docs/README.md`. The extension is compared exactly, so `NOTES.MD` is not a doc. Each error names the file and, where it has one, the line.

- Every doc sits directly inside one of the six folders listed under The index, because the index lists no other doc.
- Every doc is UTF-8 without a BOM. A doc that is not is reported on its own line and skipped by the other rules.
- Line 1 is `# <Title>`.
- The first non-empty line after the title is the scope line: a plain sentence, not a heading and not a list item.
- Every relative Markdown link and image resolves, from the folder of the doc that holds it. Letter case must match the file name exactly, because Linux is case-sensitive. A `#fragment` or `?query` is ignored. Links with a scheme (`https:`, `mailto:`) and links to a heading in the same doc are not checked.
- Every backticked path that starts with apps/, shared/, tools/, docs/, plans/ or .github/ (in any letter case) exists with exactly that case. Only text with no space in it counts as a path; a command such as `python tools/delia.py check` is not read as one. A path is literal: wildcards and placeholders are reported as missing.
- Fenced code blocks are skipped, and the text inside inline code is not read as a link.
- `docs/README.md` equals what `docs --write` generates, byte for byte: LF line endings and a trailing newline.
- Every module is named in at least one doc in the `specs` or `architecture` folder of `docs/`. The modules are each folder in apps/windows/crates, apps/windows/shell, each folder in apps/mac/Packages and apps/mac/App. A doc names a module with a backticked path to the module or to a file inside it, or with the module's folder name alone in backticks.

## The strings check

It reads `shared/strings/catalog.json` and the three generated files named in [Strings](strings.md). Each error is one line that names the key or the file. It reports:

- A catalog that cannot be read, is not valid JSON, repeats a key, or does not declare `"languages": ["en", "ru"]` and a `"strings"` object.
- A key that is not lowercase dotted words, or whose accessor name is reserved or is also another key's.
- A key with a missing or empty text in a language, or an unknown language.
- A text with a control character, a brace that is not a placeholder, or placeholders that skip a number.
- A key whose placeholders differ between the two languages.
- A generated file that is missing, or that differs from what the generator writes. The comparison is by bytes, so a file with CRLF line endings is stale.
- A key that no source file under apps/ uses: `S.<name>` in a `.ts`, `.svelte` or `.swift` file, or `s::<name>(` in a `.rs` file. The generated files and the build folders `node_modules`, `target`, `dist`, `.build`, `.svelte-kit` and `DerivedData` do not count. This rule is skipped while `shared/strings/pending-usage.json` exists.
- A generated file when `shared/strings/catalog.json` is missing. With neither the catalog nor a generated file, the check passes.

After the catalog errors, the other rules do not run; fix the catalog first.

## The index

`docs/README.md` is generated; never edit it by hand. It holds one section per folder of `docs/`, in this order: `specs`, `architecture`, `platforms`, `operations`, `development`, `brand`. A folder with no docs has no section. Each doc is one line, `- [Title](folder/file.md) — scope line`, in file-name order. Only the `.md` files directly inside those folders are listed.

## Adding a check

A check is a module in `tools/delialib/` with `check(root: Path) -> list[str]`, which returns one error line per problem and an empty list when it passes. Add it to `CHECKS` in `tools/delia.py` and `check` runs it. `tools/delia.py` only parses arguments and dispatches; the rules live in the modules.

Each module has its tests in `tools/tests/`, which build a temporary repository tree. Run them with `python -m unittest discover -s tools/tests -v`.
