import contextlib
import io
import json
import sys
import tempfile
import unittest
from pathlib import Path
from unittest import mock

TOOLS = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(TOOLS))

import delia  # noqa: E402
from delialib import config, docs, fixtures, notice, rules, strings, version  # noqa: E402


class CheckCommand(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name)

    def write(self, rel, text):
        path = self.root / rel
        path.parent.mkdir(parents=True, exist_ok=True)
        with open(path, "w", encoding="utf-8", newline="\n") as f:
            f.write(text)

    def test_rules_fixtures_and_config_errors_reach_the_check_command(self):
        # one tree with one problem for each of the three checks, and nothing else wrong
        self.write("docs/specs/x.md", "# X\n\nScope.\n\n## Rules\n\n- **R1** A rule no test names.\n")
        self.write("docs/architecture/shell.md", "# Shell\n\nThe Windows module `apps/windows/shell`.\n")
        self.write("docs/README.md", docs.index(self.root))
        self.write("shared/fixtures/note/a.json", "{}\n")
        self.write(config.APP, json.dumps({"identifier": "cloud.lazarev.delia", "displayName": "Delia", "repo": "lazarevtill/delia"}))
        self.write(config.TAURI, json.dumps({"identifier": "cloud.example", "productName": "Delia"}))
        expected = {"rules": rules.check(self.root), "fixtures": fixtures.check(self.root), "config": config.check(self.root)}
        for name, errors in expected.items():
            self.assertTrue(errors, f"the {name} check found nothing; the test tree is wrong")
        self.assertEqual(docs.check(self.root), [])

        out, err = io.StringIO(), io.StringIO()
        with contextlib.redirect_stdout(out), contextlib.redirect_stderr(err):
            code = delia.main(["check"], root=self.root)
        self.assertEqual((code, out.getvalue()), (1, ""))
        lines = err.getvalue().splitlines()
        for name, errors in expected.items():
            for error in errors:
                self.assertIn(error, lines, f"an error of the {name} check is missing from the output of check")

    def run_cli(self, *argv):
        out, err = io.StringIO(), io.StringIO()
        with contextlib.redirect_stdout(out), contextlib.redirect_stderr(err):
            code = delia.main(list(argv), root=self.root)
        return code, err.getvalue().splitlines()

    def test_a_file_that_cannot_be_read_or_written_is_an_error_line_that_names_it(self):
        # a tree that passes every check, so that check reads every kind of file
        self.write("docs/specs/x.md", "# X\n\nScope.\n\n## Rules\n\n- **R1** A rule.\n")
        # The rule the generated strings' own test names.
        self.write("docs/specs/setup.md", "# Setup\n\nScope.\n\n## Rules\n\n- **R24** A rule.\n")
        self.write("docs/architecture/apps.md", "# Apps\n\nThe modules `apps/windows/shell`, `apps/windows/crates/delia-strings` and `apps/mac/App`.\n")
        self.write(strings.CATALOG, json.dumps({"languages": ["en", "ru", "es"], "strings": {"app.name": {"en": "Delia", "ru": "Delia", "es": "Delia"}}}))
        self.write("apps/windows/shell/src/lib.rs", "fn f() { s::app_name(); }\n#[cfg(test)]\n// spec: x R1\n")
        self.write(fixtures.PENDING, "{}\n")
        self.write(notice.PORTED, "[]\n")
        self.write(notice.LIBRARIES, "[]\n")
        self.write(notice.MODELS, "[]\n")
        self.write(config.APP, json.dumps({"identifier": "cloud.lazarev.delia", "displayName": "Delia", "repo": "lazarevtill/delia"}))
        self.write(config.TAURI, json.dumps({"identifier": "cloud.lazarev.delia", "productName": "Delia"}))
        self.write(config.PROJECT, 'PRODUCT_BUNDLE_IDENTIFIER: cloud.lazarev.delia\nCFBundleShortVersionString: "0.1.0"\n')
        self.write(version.CARGO, 'version = "0.2.0"\n')
        self.write(version.PACKAGE, json.dumps({"version": "0.2.0"}))
        self.write(version.LOCK, json.dumps({"version": "0.2.0", "packages": {"": {"version": "0.2.0"}}}))
        self.assertEqual(strings.write(self.root) + notice.write(self.root), [])
        docs.write_index(self.root)

        real = {name: getattr(Path, name) for name in ("read_text", "read_bytes")}
        read, broken = set(), []

        def reader(name):
            def read_file(path, *args, **kwargs):
                if path in broken:
                    raise PermissionError(13, "Permission denied", str(path))
                read.add(path.relative_to(self.root).as_posix())
                return real[name](path, *args, **kwargs)
            return read_file

        with mock.patch.object(Path, "read_text", reader("read_text")), mock.patch.object(Path, "read_bytes", reader("read_bytes")):
            self.assertEqual(self.run_cli("check"), (0, []))
            self.assertTrue({strings.CATALOG, "apps/windows/shell/src/lib.rs", notice.MODELS, config.PROJECT, "docs/README.md"} <= read)
            for rel in sorted(read):
                with self.subTest(read=rel):
                    broken[:] = [self.root / rel]
                    code, lines = self.run_cli("check")
                    self.assertEqual(code, 1)
                    self.assertIn(f"{rel}: Permission denied", lines)
                    self.assertEqual(lines.count(f"{rel}: Permission denied"), 1, "several checks read this file; check must print its error once")

        def no_writing(path, mode="r", *args, **kwargs):
            raise PermissionError(13, "Permission denied", str(path))

        for module, argv, rel in ((strings, ["strings"], strings.TS), (notice, ["notice"], notice.NOTICE), (docs, ["docs", "--write"], "docs/README.md")):
            with self.subTest(write=rel), mock.patch.object(module, "open", no_writing, create=True):
                code, lines = self.run_cli(*argv)
                self.assertEqual(code, 1)
                self.assertIn(f"{rel}: Permission denied", lines)


if __name__ == "__main__":
    unittest.main()
