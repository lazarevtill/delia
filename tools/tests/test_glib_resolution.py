"""Exactly one upstream GLib, matching the notices and exercised by the Linux release-mode check."""
import json
from pathlib import Path
import re
import unittest


ROOT = Path(__file__).resolve().parents[2]


class GlibResolution(unittest.TestCase):
    def test_one_registry_release_with_the_upstream_fix(self):
        # RUSTSEC-2024-0429. The upstream fix starts at 0.20.0.
        packages = (ROOT / "apps/windows/Cargo.lock").read_text(encoding="utf-8").split("[[package]]")
        glib = [p for p in packages if re.search(r'^name = "glib"$', p, re.M)]
        self.assertEqual(len(glib), 1)
        libraries = json.loads((ROOT / "shared/config/libraries.json").read_text(encoding="utf-8"))
        version, = [entry["version"] for entry in libraries if entry["name"] == "glib (Rust bindings)"]
        self.assertRegex(version, r"^\d+\.\d+\.\d+$")
        self.assertGreaterEqual(tuple(map(int, version.split("."))), (0, 20, 0))
        self.assertIn('version = "' + version + '"', glib[0])
        self.assertIn('source = "registry+https://github.com/rust-lang/crates.io-index"', glib[0])
        self.assertRegex(glib[0], r'(?m)^checksum = "[0-9a-f]{64}"$')


if __name__ == "__main__":
    unittest.main()
