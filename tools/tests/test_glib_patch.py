"""Pin the provenance, complete source tree and resolution of the GLib security backport."""
import hashlib
import json
from pathlib import Path
import re
import unittest


ROOT = Path(__file__).resolve().parents[2]


class GlibPatch(unittest.TestCase):
    def setUp(self):
        self.config = json.loads((ROOT / "shared/config/vendor-glib.json").read_text(encoding="utf-8"))
        self.vendor = ROOT / self.config["path"]

    def test_every_upstream_file_is_retained_and_only_the_declared_fix_differs(self):
        upstream = self.config["upstreamFiles"]
        patched = self.config["patchedFiles"]
        self.assertEqual(set(patched), {"src/variant_iter.rs"})
        expected = dict(upstream, **patched)
        actual = {
            p.relative_to(self.vendor).as_posix(): hashlib.sha256(p.read_bytes()).hexdigest()
            for p in self.vendor.rglob("*") if p.is_file() and p.relative_to(self.vendor).as_posix() != "PATCH.md"
        }
        self.assertEqual(actual, expected)
        self.assertIn("LICENSE", upstream)
        self.assertIn("COPYRIGHT", upstream)
        # Reverse only upstream PR 1343's two edits: the result must be the exact published source.
        source = (self.vendor / "src/variant_iter.rs").read_bytes()
        original = source.replace(b"let mut p: *mut libc::c_char = std::ptr::null_mut();", b"let p: *mut libc::c_char = std::ptr::null_mut();", 1)
        original = original.replace(b"                &mut p,", b"                &p,", 1)
        self.assertNotEqual(source, original)
        self.assertEqual(hashlib.sha256(original).hexdigest(), upstream["src/variant_iter.rs"])

    def test_workspace_replaces_the_registry_copy_without_renaming_its_version(self):
        manifest = (ROOT / "apps/windows/Cargo.toml").read_text(encoding="utf-8")
        patch = re.search(r"(?ms)^\[patch\.crates-io\]\n(.*?)(?=^\[|\Z)", manifest).group(1)
        path = re.search(r'^glib = \{ path = "([^"]+)" \}$', patch, re.M).group(1)
        self.assertEqual((ROOT / "apps/windows" / path).resolve(), self.vendor.resolve())
        packages = (ROOT / "apps/windows/Cargo.lock").read_text(encoding="utf-8").split("[[package]]")
        glib = [p for p in packages if re.search(r'^name = "glib"$', p, re.M)]
        self.assertEqual(len(glib), 1, "no second vulnerable copy may remain")
        self.assertIn('version = "' + self.config["version"] + '"', glib[0])
        self.assertNotRegex(glib[0], r"(?m)^(source|checksum) =", "GLib must resolve to the local patch, not crates.io")


if __name__ == "__main__":
    unittest.main()
