"""apps/mac/scripts/fetch-llama-server.py over a tiny synthetic tarball in a temporary checkout, already in the cache so
nothing is downloaded: it stages exactly the pinned files under their published names, the pinned licence beside them,
and a receipt, reuses them only while they match the pins, and refuses a tarball from other than https, a tarball or a file of another
hash, a licence of another hash and a member or a link leaving the extraction folder, staging nothing then (docs/operations/build.md#mac)."""
import hashlib
import io
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tarfile
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[2]
SCRIPT = ROOT / "apps/mac/scripts/fetch-llama-server.py"
PROGRAM, LIBRARY, OTHER = b"#!/bin/sh\necho program\n", b"library bytes", b"a tool the app does not ship"
LICENSE = b"MIT License\n\nCopyright (c) the test's authors\n"


def tarball(path, members):
    """A gzip tarball at `path` of (name, bytes) files and (name, None, target) links."""
    with tarfile.open(path, "w:gz") as tar:
        for name, data, *link in members:
            info = tarfile.TarInfo(name)
            if link:
                info.type, info.linkname = tarfile.SYMTYPE, link[0]
                tar.addfile(info)
            else:
                info.size, info.mode = len(data), 0o755
                tar.addfile(info, io.BytesIO(data))


def pin(source, data):
    return {"from": source, "size": len(data), "sha256": hashlib.sha256(data).hexdigest()}


@unittest.skipIf(os.name == "nt", "apps/mac/scripts/fetch-llama-server.py is a Mac script")
@unittest.skipUnless(hasattr(tarfile, "data_filter"), "this python3's tarfile has no extraction filters, which the script needs")
class FetchLlamaServer(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.tmp = Path(tmp.name)
        self.root, self.cache = self.tmp / "checkout", self.tmp / "cache"
        (self.root / "shared/config").mkdir(parents=True)
        self.cache.mkdir()
        self.out = self.root / "apps/mac/Vendor/llama"
        self.receipt = self.root / "apps/mac/Vendor/llama-server-build.json"
        self.license = self.root / "apps/mac/Vendor/llama.cpp-LICENSE.txt"
        self.write([("llama-test/llama-server", PROGRAM), ("llama-test/libx.1.0.0.dylib", LIBRARY),
                    ("llama-test/libx.1.dylib", None, "libx.1.0.0.dylib"), ("llama-test/other-tool", OTHER)])

    def write(self, members, license=LICENSE):
        """The tarball in the cache from `members` and `license` as its LICENSE, and the config pinning it, the two files the
        app ships and LICENSE."""
        archive = self.cache / "llama-test.tar.gz"
        tarball(archive, members + [("llama-test/LICENSE", license)])
        data = archive.read_bytes()
        config = {"version": "b1", "folder": "llama-test",
                  "archive": {"name": archive.name, "url": "https://example.invalid/llama-test.tar.gz", "size": len(data),
                              "sha256": hashlib.sha256(data).hexdigest()},
                  "files": {"llama-server": pin("llama-server", PROGRAM), "libx.1.dylib": pin("libx.1.0.0.dylib", LIBRARY)},
                  "license": pin("LICENSE", LICENSE)}
        (self.root / "shared/config/llama-server-mac.json").write_text(json.dumps(config))

    def fetch(self):
        return subprocess.run([sys.executable, "-I", str(SCRIPT), str(self.root), str(self.cache)], capture_output=True,
                              text=True, timeout=60)

    def assert_refused(self, run, code):
        self.assertNotEqual(run.returncode, 0, run.stdout)
        self.assertIn(code, run.stderr)
        self.assertFalse(self.out.exists() or self.receipt.exists() or self.license.exists(), "nothing is staged")
        self.assertEqual([p.name for p in self.out.parent.iterdir()] if self.out.parent.exists() else [], [], "no staging folder is left")

    def test_it_stages_exactly_the_pinned_files_with_a_receipt_and_reuses_them(self):
        run = self.fetch()
        self.assertEqual(run.returncode, 0, run.stderr)
        self.assertEqual(sorted(p.name for p in self.out.iterdir()), ["libx.1.dylib", "llama-server"])
        self.assertEqual((self.out / "libx.1.dylib").read_bytes(), LIBRARY)
        self.assertFalse((self.out / "libx.1.dylib").is_symlink())
        self.assertEqual((self.out / "llama-server").read_bytes(), PROGRAM)
        self.assertTrue((self.out / "llama-server").stat().st_mode & 0o100)
        self.assertEqual(self.license.read_bytes(), LICENSE)
        self.assertEqual(json.loads(self.receipt.read_text()), {"version": "b1", "files": {
            "llama-server": hashlib.sha256(PROGRAM).hexdigest(), "libx.1.dylib": hashlib.sha256(LIBRARY).hexdigest()},
            "license": hashlib.sha256(LICENSE).hexdigest()})
        before = {p.name: p.stat().st_ino for p in self.out.iterdir()}
        (self.cache / "llama-test.tar.gz").unlink()  # a reuse reads no tarball
        run = self.fetch()
        self.assertEqual(run.returncode, 0, run.stderr)
        self.assertEqual({p.name: p.stat().st_ino for p in self.out.iterdir()}, before, "a matching folder is never staged again")

    def test_a_folder_licence_or_receipt_that_does_not_match_the_pins_fails_until_removed(self):
        self.assertEqual(self.fetch().returncode, 0)
        for change in (lambda: (self.out / "libx.1.dylib").write_bytes(b"changed"),
                       lambda: (self.out / "extra").write_bytes(b"x"),
                       lambda: (self.out / "link").symlink_to("libx.1.dylib"),
                       lambda: self.receipt.write_text('{"version": "b0", "files": {}}\n'),
                       lambda: shutil.rmtree(self.out),
                       lambda: self.receipt.unlink(),
                       lambda: self.license.write_bytes(b"changed"),
                       lambda: self.license.unlink()):
            with self.subTest(change=change):
                shutil.rmtree(self.out.parent, ignore_errors=True)
                self.assertEqual(self.fetch().returncode, 0)
                change()
                run = self.fetch()
                self.assertNotEqual(run.returncode, 0)
                self.assertIn("staged-mismatch", run.stderr)

    def test_a_tarball_of_another_hash_is_refused(self):
        archive = self.cache / "llama-test.tar.gz"
        data = bytearray(archive.read_bytes())
        data[-1] ^= 1  # the same size, another sha256
        archive.write_bytes(bytes(data))
        self.assert_refused(self.fetch(), "archive-mismatch")

    def test_a_tarball_from_other_than_https_is_refused(self):
        path = self.root / "shared/config/llama-server-mac.json"
        config = json.loads(path.read_text())
        config["archive"]["url"] = "http://example.invalid/llama-test.tar.gz"
        path.write_text(json.dumps(config))
        self.assert_refused(self.fetch(), "archive-url")

    def test_a_file_of_another_hash_is_refused(self):
        self.write([("llama-test/llama-server", PROGRAM), ("llama-test/libx.1.0.0.dylib", b"other library bytes")])
        self.assert_refused(self.fetch(), "file-mismatch")

    def test_a_licence_of_another_hash_is_refused(self):
        self.write([("llama-test/llama-server", PROGRAM), ("llama-test/libx.1.0.0.dylib", LIBRARY)], license=b"MIT License\n")
        self.assert_refused(self.fetch(), "file-mismatch")

    def test_nothing_lands_outside_the_extraction_folder(self):
        # A member or a link leaving the folder is refused; an absolute name loses its slash and stays inside.
        for member, refused in ((("../escape", b"outside"), True), (("llama-test/out", None, "../../escape"), True),
                                (("/escape", b"absolute"), False)):
            with self.subTest(member=member[0]):
                shutil.rmtree(self.out.parent, ignore_errors=True)
                self.write([("llama-test/llama-server", PROGRAM), member, ("llama-test/libx.1.0.0.dylib", LIBRARY)])
                run = self.fetch()
                if refused:
                    self.assert_refused(run, "OutsideDestinationError")
                else:
                    self.assertEqual(run.returncode, 0, run.stderr)
                    self.assertEqual(sorted(p.name for p in self.out.iterdir()), ["libx.1.dylib", "llama-server"])
                self.assertFalse(any(p.name == "escape" for p in self.tmp.rglob("*")),
                                 "nothing is left outside the extraction folder")


if __name__ == "__main__":
    unittest.main()
