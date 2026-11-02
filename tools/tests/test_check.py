import contextlib
import io
import json
import sys
import tempfile
import unittest
from pathlib import Path

TOOLS = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(TOOLS))

import delia  # noqa: E402
from delialib import config, docs, fixtures, rules  # noqa: E402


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


if __name__ == "__main__":
    unittest.main()
