import json
import sys
import tempfile
import unittest
from pathlib import Path

TOOLS = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(TOOLS))

from delialib import config  # noqa: E402

APP = {"identifier": "cloud.lazarev.delia", "displayName": "Delia", "repo": "lazarevtill/delia"}
TAURI = "apps/windows/shell/tauri.conf.json"
PROJECT = "apps/mac/project.yml"


class ConfigTree(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name)
        self.write(config.APP, json.dumps(APP))

    def write(self, rel, text):
        path = self.root / rel
        path.parent.mkdir(parents=True, exist_ok=True)
        with open(path, "w", encoding="utf-8", newline="\n") as f:
            f.write(text)

    def tauri(self, **fields):
        self.write(TAURI, json.dumps(dict({"identifier": APP["identifier"], "productName": APP["displayName"]}, **fields)))


class SherpaArchive(ConfigTree):
    WORKFLOW = ".github/workflows/windows.yml"
    CRATE = "apps/windows/crates/delia-speech/Cargo.toml"

    def test_windows_ci_takes_the_archive_of_the_crates_pin(self):
        self.write(self.WORKFLOW, "env:\n  SHERPA_ONNX_VERSION: 2.0.1\n  SHERPA_ONNX_ARCHIVE_SHA256: 00\n")
        self.write(self.CRATE, '[dependencies]\nsherpa-onnx = { version = "=2.0.1", default-features = false }\n')
        self.assertEqual(config.check(self.root), [])
        self.write(self.CRATE, '[dependencies]\nsherpa-onnx = { version = "=2.0.2", default-features = false }\n')
        errors = config.check(self.root)
        self.assertEqual(len(errors), 1, errors)
        self.assertIn("2.0.1", errors[0])
        self.assertIn("=2.0.2", errors[0])

    def test_a_missing_version_line_is_an_error(self):
        self.write(self.WORKFLOW, "env:\n  OTHER: 1\n")
        self.write(self.CRATE, '[dependencies]\nsherpa-onnx = { version = "=2.0.1" }\n')
        self.assertEqual(len(config.check(self.root)), 1)


class Config(ConfigTree):
    def test_identifier_mismatch_is_reported(self):
        self.tauri(identifier="cloud.example")
        errors = config.check(self.root)
        self.assertEqual(len(errors), 1, errors)
        self.assertTrue(errors[0].startswith(TAURI + ": "), errors)
        self.assertIn("cloud.example", errors[0])
        self.assertIn("cloud.lazarev.delia", errors[0])

    def test_matching_files_pass_and_missing_files_are_skipped(self):
        self.assertEqual(config.check(self.root), [])
        self.tauri()
        self.write(PROJECT, "targets:\n  Delia:\n    settings:\n      base:\n        PRODUCT_BUNDLE_IDENTIFIER: cloud.lazarev.delia\n")
        self.assertEqual(config.check(self.root), [])

    def test_product_name_mismatch_is_reported(self):
        self.tauri(productName="Other")
        errors = config.check(self.root)
        self.assertEqual(len(errors), 1, errors)
        self.assertIn("productName", errors[0])

    def test_mac_bundle_identifier_is_checked_in_each_line(self):
        for line, bad in (("PRODUCT_BUNDLE_IDENTIFIER: cloud.example", 1), ('PRODUCT_BUNDLE_IDENTIFIER: "cloud.lazarev.delia"', 0), ("OTHER: x", 1), ("PRODUCT_BUNDLE_IDENTIFIER:\n  cloud.lazarev.delia", 1), ("PRODUCT_BUNDLE_IDENTIFIER:", 1), ("PRODUCT_BUNDLE_IDENTIFIER: cloud.lazarev.delia\r", 0)):
            self.write(PROJECT, f"settings:\n  {line}\n")
            errors = config.check(self.root)
            self.assertEqual(len(errors), bad, (line, errors))
            if bad:
                self.assertTrue(errors[0].startswith(PROJECT + ": "), errors)
        self.write(PROJECT, "a:\n  PRODUCT_BUNDLE_IDENTIFIER: cloud.lazarev.delia\nb:\n  PRODUCT_BUNDLE_IDENTIFIER: cloud.example\n")
        self.assertEqual(len(config.check(self.root)), 1)

    def test_unreadable_files_are_error_lines(self):
        for text in ("{", "[]", '{"identifier": 1, "displayName": "Delia", "repo": "r"}', '{"identifier": "x"}'):
            self.write(config.APP, text)
            self.tauri()
            errors = config.check(self.root)
            self.assertEqual(len(errors), 1, (text, errors))
            self.assertTrue(errors[0].startswith(config.APP + ": "), errors)
        self.write(config.APP, json.dumps(APP))
        for text in ("{", "[]"):
            self.write(TAURI, text)
            errors = config.check(self.root)
            self.assertEqual(len(errors), 1, (text, errors))
            self.assertTrue(errors[0].startswith(TAURI + ": "), errors)

    def test_app_json_may_be_absent_only_while_no_file_needs_it(self):
        (self.root / config.APP).unlink()
        self.assertEqual(config.check(self.root), [])
        self.tauri()
        errors = config.check(self.root)
        self.assertEqual(len(errors), 1, errors)
        self.assertTrue(errors[0].startswith(config.APP + ": "), errors)


if __name__ == "__main__":
    unittest.main()


class PlaybackOrigin(ConfigTree):
    def test_the_csp_lets_media_come_from_the_playback_scheme(self):
        self.write("shared/config/playback.json", json.dumps({"scheme": "delia-audio"}))
        csp = "default-src 'self'; media-src http://delia-audio.localhost"
        self.tauri(app={"security": {"csp": csp}})
        self.assertEqual(config.check(self.root), [])
        self.write("shared/config/playback.json", json.dumps({"scheme": "other-audio"}))
        errors = config.check(self.root)
        self.assertEqual(len(errors), 1, errors)
        self.assertIn("http://other-audio.localhost", errors[0])
