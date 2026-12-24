"""Runs the website's own tests (docs/operations/site.md)."""
import shutil
import subprocess
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
NODE = shutil.which("node")


class Site(unittest.TestCase):
    @unittest.skipUnless(NODE, "needs node")
    def test_site(self):
        done = subprocess.run([NODE, "--test", str(ROOT / "site/site.test.mjs")], capture_output=True, text=True, encoding="utf-8")
        self.assertEqual(done.returncode, 0, done.stdout)


if __name__ == "__main__":
    unittest.main()
