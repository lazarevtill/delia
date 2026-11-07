import contextlib
import io
import sys
import tempfile
import unittest
from pathlib import Path

TOOLS = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(TOOLS))

import delia  # noqa: E402
from delialib import docs  # noqa: E402

STALE = "docs/README.md is stale; run: python tools/delia.py docs --write"


class DocsTree(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name)

    def write(self, rel, text=""):
        path = self.root / rel
        path.parent.mkdir(parents=True, exist_ok=True)
        with open(path, "w", encoding="utf-8", newline="\n") as f:
            f.write(text)

    def write_bytes(self, rel, data):
        path = self.root / rel
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_bytes(data)

    def errors(self):
        """Check the tree with an up-to-date index, so only the doc rules can fail."""
        self.write("docs/README.md", docs.index(self.root))
        return docs.check(self.root)

    def run_cli(self, *argv):
        out, err = io.StringIO(), io.StringIO()
        with contextlib.redirect_stdout(out), contextlib.redirect_stderr(err):
            code = delia.main(list(argv), root=self.root)
        return code, out.getvalue(), err.getvalue()


class DocChecks(DocsTree):
    def test_missing_scope_line_is_reported(self):
        self.write("docs/specs/x.md", "# X\n\n## X\n\nBody.\n")
        errors = self.errors()
        self.assertEqual(len(errors), 1, errors)
        self.assertIn("docs/specs/x.md", errors[0])

    def test_title_and_list_scope_lines_are_reported(self):
        self.write("docs/specs/a.md", "No title here.\n")
        self.write("docs/specs/b.md", "# B\n\n- a list item\n")
        self.write("docs/specs/c.md", "# C\n")
        errors = self.errors()
        self.assertEqual(len(errors), 3, errors)
        self.assertTrue(errors[0].startswith("docs/specs/a.md"), errors)
        self.assertTrue(errors[1].startswith("docs/specs/b.md"), errors)
        self.assertTrue(errors[2].startswith("docs/specs/c.md"), errors)

    def test_only_a_plain_paragraph_line_is_a_scope_line(self):
        for block in ("| a | b |\n|---|---|", "> A quote.", "---", "***", "_ _ _", "```text\ncode\n```", "~~~\ncode\n~~~", "<!-- a comment -->", "<div>"):
            self.write("docs/specs/x.md", f"# X\n\n{block}\n\nScope.\n")
            errors = self.errors()
            self.assertEqual(len(errors), 1, (block, errors))
            self.assertTrue(errors[0].startswith("docs/specs/x.md: no scope line; "), (block, errors))
        for scope in ("Scope with a | pipe and a > sign.", "**Bold** words start it.", "__init__.py starts it."):
            self.write("docs/specs/x.md", f"# X\n\n{scope}\n")
            self.assertEqual(self.errors(), [], scope)

    def test_broken_link_and_missing_path_are_reported(self):
        self.write("docs/specs/x.md", "# X\n\nScope.\n\n[a](nope.md)\n\n`apps/none/x`\n")
        errors = self.errors()
        self.assertEqual(len(errors), 2, errors)
        self.assertIn("nope.md", errors[0])
        self.assertIn("apps/none/x", errors[1])

    def test_a_path_in_a_generated_folder_need_not_exist(self):
        # A folder .gitignore names by its path from the root is built, so a fresh checkout lacks it.
        self.write(".gitignore", "_prive/\nout/\n# apps/notes/\napps/gen/Frameworks/\n")
        self.write("docs/specs/x.md", "# X\n\nScope: `apps/gen/Frameworks/`, `apps/gen/Frameworks/A.xcframework` and `apps/gen/Frameworks`.\n")
        self.assertEqual(self.errors(), [])
        self.write("docs/specs/x.md", "# X\n\nScope: `apps/gen/out/x`, `apps/notes/y` and `apps/gen/FrameworksX`.\n")
        errors = self.errors()
        self.assertEqual(len(errors), 3, errors)
        for span in ["apps/gen/out/x", "apps/notes/y", "apps/gen/FrameworksX"]:
            self.assertTrue(any(span in e for e in errors), (span, errors))
        # A .. leaves the generated folder: the path must exist like any other.
        self.write("docs/specs/x.md", "# X\n\nScope: `apps/gen/Frameworks/../Sources/DefinitelyMissing.swift`.\n")
        errors = self.errors()
        self.assertEqual(len(errors), 1, errors)
        self.assertIn("apps/gen/Frameworks/../Sources/DefinitelyMissing.swift", errors[0])

    def test_good_links_and_paths_pass(self):
        self.write("tools/delia.py", "")
        self.write("docs/specs/y.md", "# Y\n\nScope.\n")
        self.write("docs/specs/img.png", "")
        self.write(
            "docs/specs/x.md",
            "# X\n\nScope, see `tools/delia.py` and `docs/`.\n\n"
            "[y](y.md#top) ![i](img.png) [web](https://example.com/nope) [here](#x) [up](../specs/y.md)\n",
        )
        self.assertEqual(self.errors(), [])

    def test_a_table_header_without_a_leading_pipe_is_not_a_scope_line(self):
        for table in ("a | b\n--- | ---", "a | b |\n:-|-:", "a |\n--- |"):
            self.write("docs/specs/x.md", f"# X\n\n{table}\n\nScope.\n")
            errors = self.errors()
            self.assertEqual(len(errors), 1, (table, errors))
            self.assertTrue(errors[0].startswith("docs/specs/x.md: no scope line; "), (table, errors))
        self.write("docs/specs/x.md", "# X\n\nA scope line with a | in it\ngoes on in prose.\n")
        self.assertEqual(self.errors(), [])

    def test_reference_link_definitions_are_checked(self):
        self.write("docs/specs/y.md", "# Y\n\nScope.\n")
        self.write("docs/specs/img.png", "")
        self.write(
            "docs/specs/x.md",
            "# X\n\nScope.\n\nSee [the spec][r], [y][], ![i][img] and [web].\n\n"
            "[r]: nope.md\n"
            "[y]: y.md#top \"Y\"\n"
            "[img]: <img.png> 'image'\n"
            "[web]: https://example.com/nope\n"
            "   [deep]: nope2.md (title)\n"
            "[^1]: A footnote is not a link.\n"
            "[Environment]::SetEnvironmentVariable(\"X\", $dir, \"User\")\n",
        )
        errors = self.errors()
        self.assertEqual(errors, ["docs/specs/x.md:7: link nope.md does not resolve", "docs/specs/x.md:11: link nope2.md does not resolve"])

    def test_link_targets_may_hold_balanced_parentheses(self):
        self.write("docs/specs/a_(b).md", "# A\n\nScope.\n")
        self.write("docs/specs/x.md", "# X\n\nScope.\n\n[a](a_(b).md) and [c](c_(d).md#top \"C\")\n\n[r]: a_(b).md\n")
        errors = self.errors()
        self.assertEqual(errors, ["docs/specs/x.md:5: link c_(d).md#top does not resolve"])

    def test_wrong_case_path_is_reported(self):
        # Windows and macOS find these; a Linux runner does not.
        self.write("shared/brand/x")
        self.write("docs/specs/y.md", "# Y\n\nScope.\n")
        self.write(
            "docs/specs/x.md",
            "# X\n\nScope.\n\n`shared/brand/x`\n\n`Shared/Brand/x` and `shared/Brand/x`\n\n[y](Y.md)\n",
        )
        errors = self.errors()
        self.assertEqual(len(errors), 3, errors)
        self.assertIn("Shared/Brand/x", errors[0])
        self.assertIn("shared/Brand/x", errors[1])
        self.assertIn("Y.md", errors[2])

    def test_doc_outside_index_folders_is_reported(self):
        scope = "# T\n\nScope.\n"
        self.write("docs/specs/ok.md", scope)
        self.write("docs/x.md", scope)
        self.write("docs/misc/y.md", scope)
        self.write("docs/specs/sub/z.md", scope)
        errors = self.errors()
        self.assertEqual(len(errors), 3, errors)  # docs/README.md is the one exception
        for error, name in zip(errors, ("docs/misc/y.md", "docs/specs/sub/z.md", "docs/x.md")):
            self.assertTrue(error.startswith(name + ": "), errors)

    def test_bom_and_non_utf8_docs_are_reported(self):
        self.write_bytes("docs/specs/bom.md", b"\xef\xbb\xbf# T\n\nScope.\n")
        self.write_bytes("docs/specs/latin.md", b"# T\n\nCaf\xe9.\n")
        errors = self.errors()  # index() must not fail on them either
        self.assertEqual(len(errors), 2, errors)
        self.assertEqual(errors[0], "docs/specs/bom.md: starts with a UTF-8 BOM; save it without one")
        self.assertEqual(errors[1], "docs/specs/latin.md: is not valid UTF-8; save it as UTF-8")

    def test_md_extension_is_matched_in_lower_case_only(self):
        # Windows globs *.md case-insensitively; Linux does not.
        self.write("docs/specs/ok.md", "# T\n\nScope.\n")
        self.write("docs/specs/NO.MD", "no title\n")
        self.assertEqual(self.errors(), [])
        self.assertNotIn("NO", docs.index(self.root))

    def test_code_spans_and_fences_are_not_checked(self):
        self.write(
            "docs/specs/x.md",
            "# X\n\nScope.\n\n`[a](nope.md)` and `tools/x --flag`\n\n"
            "```\n[b](nope.md) `apps/none/x`\n```\n",
        )
        self.assertEqual(self.errors(), [])

    def test_a_fence_closes_only_with_its_own_marker(self):
        self.write(
            "docs/specs/x.md",
            "# X\n\nScope.\n\n"
            "```\n~~~\n```python\n[a](in.md)\n```\n\n"  # neither ~~~ nor an info string closes ```
            "````\n```\n[b](in.md)\n````\n\n"  # a shorter fence does not close a longer one
            "~~~\n```\n~~~~\n\n"  # a longer one does
            "```a``` is code in a line, not a fence.\n\n"
            "[c](out.md)\n",
        )
        errors = self.errors()
        self.assertEqual(errors, ["docs/specs/x.md:22: link out.md does not resolve"])

    def test_an_unclosed_fence_is_reported(self):
        self.write("docs/specs/x.md", "# X\n\nScope.\n\n```\ncode\n```\n\n~~~~\nmore code\n~~~\n\n[a](nope.md)\n")
        errors = self.errors()
        self.assertEqual(errors, ["docs/specs/x.md:9: this code fence is never closed, so the rest of the doc is not checked"])


class Index(DocsTree):
    def test_index_is_generated_and_checked(self):
        self.write("docs/operations/b.md", "# Bee\n\nThe b doc.\n")
        self.write("docs/operations/a.md", "# Ay\n\nThe a doc.\n")
        self.write("docs/specs/s.md", "# Spec\n\nThe spec doc.\n")
        expected = (
            "# Delia docs\n"
            "\n"
            "Every doc in this repository, one line each: its title and what it covers.\n"
            "\n"
            "## specs\n"
            "\n"
            "- [Spec](specs/s.md) — The spec doc.\n"
            "\n"
            "## operations\n"
            "\n"
            "- [Ay](operations/a.md) — The a doc.\n"
            "- [Bee](operations/b.md) — The b doc.\n"
        )
        self.assertEqual(docs.index(self.root), expected)

        self.assertEqual(docs.check(self.root), [STALE])  # no README yet
        self.write("docs/README.md", expected)
        self.assertEqual(docs.check(self.root), [])
        self.write("docs/README.md", expected.replace("The a doc.", "Old."))
        self.assertEqual(docs.check(self.root), [STALE])
        self.write("docs/README.md", expected.replace("\n", "\r\n"))
        self.assertEqual(docs.check(self.root), [STALE])

    def test_write_regenerates_the_index_with_lf(self):
        self.write("docs/specs/s.md", "# Spec\n\nThe spec doc.\n")
        self.assertEqual(self.run_cli("docs")[0], 1)
        code, _, err = self.run_cli("docs", "--write")
        self.assertEqual((code, err), (0, ""))
        data = (self.root / "docs" / "README.md").read_bytes()
        self.assertEqual(data, docs.index(self.root).encode("utf-8"))
        self.assertNotIn(b"\r", data)


class Modules(DocsTree):
    def test_module_without_doc_is_reported(self):
        (self.root / "apps/windows/crates/delia-x").mkdir(parents=True)
        self.write("docs/specs/x.md", "# X\n\nScope.\n")
        errors = self.errors()
        self.assertEqual(len(errors), 1, errors)
        self.assertIn("delia-x", errors[0])

    def test_modules_of_every_kind_are_found_and_named(self):
        for rel in (
            "apps/windows/crates/delia-x",
            "apps/windows/shell",
            "apps/mac/Packages/DeliaCore",
            "apps/mac/App",
        ):
            (self.root / rel).mkdir(parents=True)
        self.write("apps/windows/crates/not-a-module.txt")
        self.write("docs/platforms/p.md", "# P\n\nScope.\n\n`apps/windows/shell`\n")
        errors = self.errors()
        self.assertEqual(len(errors), 4, errors)  # platform docs do not name modules
        for name in ("delia-x", "apps/windows/shell", "DeliaCore", "apps/mac/App"):
            self.assertTrue(any(name in e for e in errors), (name, errors))

        self.write(
            "docs/architecture/a.md",
            "# A\n\nScope.\n\n`apps/windows/crates/delia-x/` and `apps/windows/shell`\n"
            "and `apps/mac/App/Main.swift`; the package is `DeliaCore`.\n",
        )
        self.write(
            "apps/mac/App/Main.swift"
        )
        self.assertEqual(self.errors(), [])

    def test_each_swift_target_is_a_module(self):
        (self.root / "apps/mac/Packages/DeliaKit/Sources/DeliaStore").mkdir(parents=True)
        self.write("docs/architecture/a.md", "# A\n\nScope.\n\nThe package `DeliaKit`.\n")
        errors = self.errors()
        self.assertEqual(len(errors), 1, errors)
        self.assertIn("apps/mac/Packages/DeliaKit/Sources/DeliaStore", errors[0])
        self.write("docs/architecture/a.md", "# A\n\nScope.\n\nThe package `DeliaKit` and its target `DeliaStore`.\n")
        self.assertEqual(self.errors(), [])

    def test_no_modules_passes(self):
        self.assertEqual(self.errors(), [])


class Outline(DocsTree):
    def test_outline_prints_headings(self):
        self.write(
            "docs/specs/x.md",
            "# X\n\nScope.\n\n## One\n\ntext\n\n```\n# not a heading\n```\n\n"
            "### Two\n\n#### Four\n\n## Three\n",
        )
        code, out, err = self.run_cli("outline", str(self.root / "docs/specs/x.md"))
        self.assertEqual((code, err), (0, ""))
        self.assertEqual(out.splitlines(), ["# X", "## One", "### Two", "## Three"])

    def test_outline_of_a_missing_doc_fails(self):
        code, out, err = self.run_cli("outline", str(self.root / "nope.md"))
        self.assertEqual((code, out), (1, ""))
        self.assertIn("nope.md", err)

    def test_outline_of_an_unreadable_doc_fails(self):
        self.write_bytes("docs/bom.md", b"\xef\xbb\xbf# T\n")
        self.write_bytes("docs/latin.md", b"# Caf\xe9\n")
        (self.root / "docs" / "dir").mkdir()
        for name, why in (("bom.md", "BOM"), ("latin.md", "UTF-8"), ("dir", "")):
            code, out, err = self.run_cli("outline", str(self.root / "docs" / name))
            self.assertEqual((code, out), (1, ""), name)
            self.assertEqual(len(err.splitlines()), 1, err)
            self.assertIn(name + ": ", err)
            self.assertIn(why, err)


class Check(DocsTree):
    def test_check_exit_codes_and_one_error_per_line(self):
        self.write("docs/specs/x.md", "# X\n\nScope.\n")
        self.write("docs/README.md", docs.index(self.root))
        self.assertEqual(self.run_cli("check"), (0, "", ""))
        self.write("docs/specs/x.md", "# X\n\n[a](nope.md) and [b](nope2.md)\n")
        self.write("docs/specs/y.md", "# Y\n\n## Z\n")
        code, out, err = self.run_cli("check")
        self.assertEqual((code, out), (1, ""))
        errors = docs.check(self.root)
        self.assertEqual(len(errors), 4, errors)  # two broken links, a missing scope line, a stale index
        self.assertEqual(err.splitlines(), errors)


if __name__ == "__main__":
    unittest.main()
