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

    def refused(self, why, version="0.4.0", live="0.3.0", tag="v"):
        with self.assertRaisesRegex(release.Stop, why):
            release.ready(self.root, version, live, tag)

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
        release.ready(self.root, "0.4.0", "0.3.0", "mac-v")
        self.git("tag", "mac-v0.4.0", "HEAD~1")
        self.refused("mac-v0.4.0 names another commit", tag="mac-v")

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
            with self.assertRaisesRegex(release.Stop, "no installer of its own"):
                release.built_here(self.root, file, server="https://updates.example")
            file.write_bytes(b"another one!")
            with self.assertRaisesRegex(release.Stop, "no installer of its own"):
                release.built_here(self.root, file)

    def test_the_server_is_named_and_https(self):
        for env in ({}, {"DELIA_UPDATE_URL": "http://updates.example"}):
            with self.assertRaises(release.Stop):
                release.server(env)
        self.assertEqual(release.server({"DELIA_UPDATE_URL": "https://updates.example/"}), "https://updates.example")


class Mac(unittest.TestCase):
    def test_exactly_one_developer_id_signs(self):
        def listing(*names):
            return "".join(f'  {i}) {i:040X} "{name}"\n' for i, name in enumerate(names, 1)) + f"     {len(names)} valid identities found\n"
        mine = "Developer ID Application: A Person (TEAM000000)"
        self.assertEqual(release.developer_id(listing("Apple Development: a@example.com (X)", mine)), f"{2:040X}")
        for names in ((), ("Apple Development: a@example.com (X)",), (mine, mine + "2")):
            with self.assertRaisesRegex(release.Stop, "not one"):
                release.developer_id(listing(*names))

    def test_the_list_names_the_image_as_the_app_reads_it(self):
        self.assertRegex(release.mac_image(ROOT).name, r"^Delia_\d+\.\d+\.\d+_arm64\.dmg$")
        with tempfile.TemporaryDirectory() as folder:
            file = Path(folder) / "Delia_0.4.0_arm64.dmg"
            file.write_bytes(b"an image")
            listed = release.listed_as("0.4.0", "macos-arm64", file)
        fixture = json.loads((ROOT / "shared/fixtures/updates/lists.json").read_text(encoding="utf-8"))["macLists"][0]["list"]
        self.assertEqual({key: value.keys() if isinstance(value, dict) else value for key, value in listed.items()},
                         {key: value.keys() if isinstance(value, dict) else value for key, value in fixture.items()})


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
