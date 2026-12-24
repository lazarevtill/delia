"""tools/release.py and the update server (docs/operations/updates.md): no network, no key store."""
import importlib.util
import json
from pathlib import Path
import shutil
import subprocess
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[2]
spec = importlib.util.spec_from_file_location("release", ROOT / "tools" / "release.py")
release = importlib.util.module_from_spec(spec)
spec.loader.exec_module(release)
NODE = shutil.which("node")


class Refusals(unittest.TestCase):
    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.root = Path(folder.name)
        self.git("init", "-q", "-b", "main")
        self.commit("one")
        self.git("update-ref", "refs/remotes/origin/main", "HEAD")

    def git(self, *args):
        subprocess.run(["git", "-C", str(self.root), "-c", "user.name=t", "-c", "user.email=t@example.com", *args],
                       check=True, capture_output=True)

    def commit(self, text):
        (self.root / "a").write_text(text)
        self.git("add", "a")
        self.git("commit", "-qm", text)

    def refused(self, why, version="0.4.0", live="0.3.0"):
        with self.assertRaisesRegex(release.Stop, why):
            release.ready(self.root, version, live)

    def test_a_clean_new_version_on_main_goes_out(self):
        release.ready(self.root, "0.4.0", "0.3.0")
        release.ready(self.root, "0.10.0", "0.9.0")
        release.ready(self.root, "0.4.0", None)

    def test_a_version_the_server_has_is_never_replaced(self):
        self.refused("never replaced", live="0.4.0")
        self.refused("never replaced", live="0.10.0")

    def test_a_tag_on_another_commit_refuses_the_version(self):
        self.git("tag", "v0.4.0")
        release.ready(self.root, "0.4.0", "0.3.0")
        self.commit("two")
        self.git("update-ref", "refs/remotes/origin/main", "HEAD")
        self.refused("another commit")

    def test_work_not_on_main_never_goes_out(self):
        (self.root / "a").write_text("changed")
        self.refused("commit or drop")
        self.commit("two")
        self.refused("not on origin/main")

    def test_only_the_installer_built_from_this_commit_goes_out(self):
        with tempfile.TemporaryDirectory() as folder:
            file = Path(folder) / "Delia_0.4.0_x64-setup.exe"
            file.write_bytes(b"an installer")
            with self.assertRaisesRegex(release.Stop, "no installer of its own"):
                release.built_here(self.root, file)
            file.with_suffix(".json").write_text(json.dumps(release.record(self.root, file)))
            release.built_here(self.root, file)
            self.commit("two")
            with self.assertRaisesRegex(release.Stop, "no installer of its own"):
                release.built_here(self.root, file)
            file.with_suffix(".json").write_text(json.dumps(release.record(self.root, file)))
            file.write_bytes(b"another one!")
            with self.assertRaisesRegex(release.Stop, "no installer of its own"):
                release.built_here(self.root, file)

    def test_the_server_is_named_and_https(self):
        for env in ({}, {"DELIA_UPDATE_URL": "http://updates.example"}):
            with self.assertRaises(release.Stop):
                release.server(env)
        self.assertEqual(release.server({"DELIA_UPDATE_URL": "https://updates.example/"}), "https://updates.example")


@unittest.skipUnless(NODE, "needs Node")
class Signing(unittest.TestCase):
    def test_the_list_is_signed_as_it_is_written(self):
        key = release.node(release.KEYGEN)
        with tempfile.TemporaryDirectory() as folder:
            file = Path(folder) / "Delia_0.4.0_x64-setup.exe"
            file.write_bytes(b"an installer")
            listed, public = release.signed(key["secret"], "0.4.0", file)
        self.assertEqual(public, key["public"])
        self.assertEqual(json.loads(listed["release"])["windows-x86_64"]["size"], 12)
        check = """const c = require("crypto"), { list, key } = JSON.parse(require("fs").readFileSync(0, "utf8"));
const der = Buffer.concat([Buffer.from("302a300506032b6570032100", "hex"), Buffer.from(key, "hex")]);
const pub = c.createPublicKey({ key: der, type: "spki", format: "der" });
console.log(c.verify(null, Buffer.from(list.release), pub, Buffer.from(list.signature, "hex")));"""
        self.assertIs(release.node(check, json.dumps({"list": listed, "key": public})), True)

    def test_the_update_server(self):
        done = subprocess.run([NODE, "--test", str(ROOT / "tools/updates/worker.test.mjs")], capture_output=True, text=True, encoding="utf-8")
        self.assertEqual(done.returncode, 0, done.stdout)


if __name__ == "__main__":
    unittest.main()
