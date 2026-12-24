import json
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from delialib import version


class VersionTest(unittest.TestCase):
    def setUp(self):
        folder = tempfile.TemporaryDirectory(ignore_cleanup_errors=True) if sys.version_info >= (3, 10) else tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.root = Path(folder.name)
        self.windows("0.2.0")
        self.write("apps/mac/project.yml", 'info:\n  CFBundleShortVersionString: "0.1.0"\n')
        self.write("shared/strings/catalog.json", "{}\n")
        self.git("init", "-q")
        self.commit()

    def write(self, name, text):
        (self.root / name).parent.mkdir(parents=True, exist_ok=True)
        (self.root / name).write_text(text, encoding="utf-8")

    def windows(self, number):
        self.write("apps/windows/Cargo.toml", f'[workspace.package]\nversion = "{number}"\n')
        self.write("apps/windows/package.json", json.dumps({"version": number}))
        self.write("apps/windows/package-lock.json", json.dumps({"version": number, "packages": {"": {"version": number}}}))

    def git(self, *args):
        subprocess.run(["git", "-C", str(self.root), "-c", "user.name=t", "-c", "user.email=t@example.com", "-c", "commit.gpgsign=false", "-c", "tag.gpgsign=false", *args], check=True, capture_output=True)

    def commit(self):
        self.git("add", "-A")
        self.git("commit", "-q", "-m", "x")

    def test_a_version_not_given_out_may_change_freely(self):
        self.write("apps/windows/a.rs", "x\n")
        self.commit()
        self.assertEqual(version.check(self.root), [])

    def test_a_version_given_out_is_not_the_version_of_a_changed_app(self):
        self.git("tag", "v0.2.0")
        self.assertEqual(version.check(self.root), [])
        for name in ("docs/a.md", "apps/windows/README.md", "shared/fixtures/a.json", "tools/a.py", "apps/mac/A.swift", "shared/config/speech-mac.json"):
            self.write(name, "x\n")
        self.commit()
        self.assertEqual(version.check(self.root), [], "nothing Windows or Linux is built from")
        self.write("shared/strings/catalog.json", '{"a": 1}\n')
        [error] = version.check(self.root)
        self.assertIn("0.2.0 was given out (tag v0.2.0) and Windows and Linux changed since", error)
        self.windows("0.3.0")
        self.assertEqual(version.check(self.root), [])

    def test_the_mac_has_its_own_number_and_tag(self):
        self.git("tag", "mac-v0.1.0")
        self.write("apps/mac/A.swift", "x\n")
        self.commit()
        [error] = version.check(self.root)
        self.assertIn("tag mac-v0.1.0", error)

    def test_every_file_names_the_same_version(self):
        self.write("apps/windows/package.json", json.dumps({"version": "0.1.0"}))
        self.write("apps/windows/package-lock.json", json.dumps({"version": "0.2.0", "packages": {"": {"version": "0.1.0"}}}))
        self.assertEqual(len(version.check(self.root)), 2)

    def test_no_apps_and_no_git_is_no_error(self):
        with tempfile.TemporaryDirectory() as folder:
            self.assertEqual(version.check(Path(folder)), [])


if __name__ == "__main__":
    unittest.main()
