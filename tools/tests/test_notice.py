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
from delialib import docs, notice  # noqa: E402

MODEL = {
    "name": "parakeet/encoder.onnx",
    "url": "https://example.org/parakeet.onnx",
    "sha256": "ab" * 32,
    "size": 123456,
    "license": "CC-BY-4.0",
    "origin": "parakeet-tdt-0.6b-v3 by NVIDIA, https://example.org/nvidia/parakeet",
    "allowedRedirectHosts": ["cdn.example.org", "files.example.org"],
}
PORTED = {"path": "apps/windows/crates/core/src/detect.rs", "from": "src/detect.rs", "license": "MIT"}
LIBRARY = {"name": "sherpa-onnx", "version": "2.0.1", "license": "Apache-2.0", "url": "https://github.com/k2-fsa/sherpa-onnx", "shipped": "Linked statically into Delia's binaries"}


class NoticeTree(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name)

    def write(self, rel, text):
        path = self.root / rel
        path.parent.mkdir(parents=True, exist_ok=True)
        with open(path, "w", encoding="utf-8", newline="\n") as f:
            f.write(text)

    def manifests(self, ported=(), libraries=(), models=()):
        self.write(notice.PORTED, json.dumps(list(ported), ensure_ascii=False) + "\n")
        self.write(notice.LIBRARIES, json.dumps(list(libraries), ensure_ascii=False) + "\n")
        self.write(notice.MODELS, json.dumps(list(models), ensure_ascii=False) + "\n")

    def run_cli(self, *argv):
        out, err = io.StringIO(), io.StringIO()
        with contextlib.redirect_stdout(out), contextlib.redirect_stderr(err):
            code = delia.main(list(argv), root=self.root)
        return code, out.getvalue(), err.getvalue()


class Notice(NoticeTree):
    def test_notice_is_generated_and_checked(self):
        self.manifests()
        self.assertEqual(notice.write(self.root), [])
        data = (self.root / notice.NOTICE).read_bytes()
        text = data.decode("utf-8")
        self.assertTrue(data.endswith(b"\n") and not data.endswith(b"\n\n") and b"\r" not in data)
        for part in ("MIT", "LICENSE", "Louis Raillé", "Anatoly Lazarev", "Nothing is ported yet.", "No library is listed yet.", "No model is listed yet."):
            self.assertIn(part, text)
        self.assertLess(text.index("Louis Raillé"), text.index("Anatoly Lazarev"))
        self.assertEqual(notice.check(self.root), [])

        self.manifests([PORTED], [LIBRARY], [MODEL])
        errors = notice.check(self.root)
        self.assertEqual(len(errors), 1, errors)
        self.assertIn("stale", errors[0])
        self.assertEqual(notice.write(self.root), [])
        self.assertEqual(notice.check(self.root), [])
        text = (self.root / notice.NOTICE).read_text(encoding="utf-8")
        for part in (PORTED["path"], PORTED["from"], LIBRARY["name"], LIBRARY["version"], LIBRARY["url"], LIBRARY["license"], "Linked statically", MODEL["name"], MODEL["url"], MODEL["sha256"], "123456", MODEL["license"], "cdn.example.org, files.example.org", "Original model: " + MODEL["origin"]):
            self.assertIn(part, text)
        self.assertNotIn("Nothing is ported yet.", text)
        self.assertNotIn("No library is listed yet.", text)
        self.assertNotIn("No model is listed yet.", text)

    def test_hand_edits_crlf_and_a_missing_file_are_reported(self):
        self.manifests()
        notice.write(self.root)
        path = self.root / notice.NOTICE
        good = path.read_bytes()
        path.write_bytes(good.replace(b"\n", b"\r\n"))
        self.assertEqual(len(notice.check(self.root)), 1)
        path.write_bytes(good + b"x\n")
        self.assertEqual(len(notice.check(self.root)), 1)
        path.unlink()
        errors = notice.check(self.root)
        self.assertEqual(len(errors), 1, errors)
        self.assertIn("missing", errors[0])

    def test_bad_manifests_are_error_lines_and_write_nothing(self):
        bad = {"path": "x"}
        cases = (
            ("{", "[]", "[]"),
            ("{}", "[]", "[]"),
            (json.dumps([bad]), "[]", "[]"),
            ("[]", json.dumps([dict(LIBRARY, version=2)]), "[]"),
            ("[]", json.dumps([{k: v for k, v in LIBRARY.items() if k != "shipped"}]), "[]"),
            ("[]", "[]", json.dumps([dict(MODEL, size="big")])),
            ("[]", "[]", json.dumps([dict(MODEL, allowedRedirectHosts="a")])),
            ("[]", "[]", json.dumps([dict(MODEL, extra=1)])),
            ("[]", "[]", json.dumps([{k: v for k, v in MODEL.items() if k != "origin"}])),
        )
        for ported, libraries, models in cases:
            self.write(notice.PORTED, ported)
            self.write(notice.LIBRARIES, libraries)
            self.write(notice.MODELS, models)
            errors = notice.write(self.root)
            self.assertEqual(len(errors), 1, (ported, libraries, models, errors))
            self.assertEqual(notice.check(self.root), errors)
            self.assertFalse((self.root / notice.NOTICE).exists())

    def test_a_missing_manifest_is_reported_but_a_bare_tree_passes(self):
        self.assertEqual(notice.check(self.root), [])
        self.write(notice.PORTED, "[]\n")
        errors = notice.check(self.root)
        self.assertEqual(len(errors), 2, errors)
        self.assertTrue(errors[0].startswith(notice.LIBRARIES + ": "), errors)
        self.assertTrue(errors[1].startswith(notice.MODELS + ": "), errors)
        self.write(notice.LIBRARIES, "[]\n")
        errors = notice.check(self.root)
        self.assertEqual(len(errors), 1, errors)
        self.assertTrue(errors[0].startswith(notice.MODELS + ": "), errors)
        self.write(notice.MODELS, "[]\n")
        self.write(notice.NOTICE, "x\n")
        (self.root / notice.PORTED).unlink()
        self.assertEqual(len(notice.check(self.root)), 1)

    def test_notice_command_writes_and_check_runs_the_notice_check(self):
        self.manifests([PORTED], [LIBRARY])
        self.write("docs/README.md", docs.index(self.root))
        code, out, err = self.run_cli("notice")
        self.assertEqual((code, out, err), (0, "", ""))
        self.assertEqual(self.run_cli("check"), (0, "", ""))
        self.manifests([PORTED], [LIBRARY], [MODEL])
        code, out, err = self.run_cli("check")
        self.assertEqual((code, out), (1, ""))
        self.assertEqual(err.splitlines(), notice.check(self.root))
        self.assertIn(notice.NOTICE, err)


class MacManifest(NoticeTree):
    def test_the_mac_manifest_is_validated_and_credited_apart(self):
        self.manifests(models=[MODEL])
        self.write(notice.MODELS_MAC, json.dumps([dict(MODEL, name="a-set/Encoder.mlmodelc/weights/weight.bin"), dict(MODEL, name="C:/x.bin")], ensure_ascii=False) + "\n")
        _, errors = notice.render(self.root)
        self.assertEqual(len(errors), 1, errors)
        self.assertTrue(errors[0].startswith(f"{notice.MODELS_MAC}[1]: name "), errors)
        self.write(notice.MODELS_MAC, json.dumps([dict(MODEL, name="a-set/Encoder.mlmodelc/weights/weight.bin")], ensure_ascii=False) + "\n")
        text, errors = notice.render(self.root)
        self.assertEqual(errors, [])
        self.assertIn("## Models (Mac)", text)
        self.assertLess(text.index("### parakeet/encoder.onnx"), text.index("## Models (Mac)"))
        self.assertIn("### a-set/Encoder.mlmodelc/weights/weight.bin", text)


class ModelNames(NoticeTree):
    # spec: models R3 R4
    def test_both_manifests_reject_a_trailing_dot_or_space_in_any_component(self):
        for manifest in (notice.MODELS, notice.MODELS_MAC):
            for name in ("a/x.", "a/x ", "a./x", "a /x"):
                with self.subTest(manifest=manifest, name=name):
                    self.manifests()
                    self.write(notice.MODELS_MAC, "[]\n")
                    self.write(manifest, json.dumps([dict(MODEL, name=n) for n in ("a/x", name)]))
                    errors = notice.check(self.root)
                    self.assertEqual(len(errors), 1, errors)
                    self.assertIn(f"{manifest}[1]: name {name!r}", errors[0])
                    self.assertIsNotNone(notice.path_error(name), name)
                    self.assertEqual(notice.write(self.root), errors)
                    self.assertFalse((self.root / notice.NOTICE).exists())
        self.assertIsNone(notice.path_error("a.set/my model.bin"))

    # spec: models R3 R4
    def test_both_manifests_reject_destination_and_staging_aliases_before_writing_notice(self):
        pairs = (
            ("a/x.part", "a/x"),
            ("a/X", "a/x"),
            ("a/X.PART", "a/x"),
            ("a/\u00e9", "a/e\u0301"),
            ("a/\u00c9.PART", "a/e\u0301"),
            ("a/STRASSE", "a/stra\u00dfe"),
        )
        for manifest in (notice.MODELS, notice.MODELS_MAC):
            for pair in pairs:
                for names in (pair, pair[::-1]):
                    with self.subTest(manifest=manifest, names=names):
                        self.manifests()
                        self.write(notice.MODELS_MAC, "[]\n")
                        self.write(manifest, json.dumps([dict(MODEL, name=name) for name in names]))
                        errors = notice.check(self.root)
                        self.assertEqual(len(errors), 1, errors)
                        self.assertIn(f"{manifest}[1]: name {names[1]!r}", errors[0])
                        self.assertIn("row 0", errors[0])
                        self.assertEqual(notice.write(self.root), errors)
                        self.assertFalse((self.root / notice.NOTICE).exists())

    def test_a_model_name_is_a_canonical_relative_path_and_names_one_file(self):
        bad = ("a-set/../x.bin", "/a-set/x.bin", "a-set//x.bin", "a-set/./x.bin", "a-set\\x.bin", "x.bin", "C:/escape/x.bin", "c:\\escape\\x.bin", "\\\\server\\x.bin")
        rows = [dict(MODEL, name=name) for name in bad + ("a-set/Encoder.mlmodelc/weights/weight.bin", "a-set/Encoder.mlmodelc/weights/weight.bin")]
        self.manifests(models=rows)
        _, errors = notice.render(self.root)
        self.assertEqual(len(errors), len(bad) + 1, errors)
        for i in range(len(bad)):
            self.assertTrue(errors[i].startswith(f"{notice.MODELS}[{i}]: name "), errors[i])
        self.assertIn("is already row 9", errors[-1])
        for name in bad:
            self.assertIsNotNone(notice.path_error(name), name)
        self.assertEqual(notice.path_error("a-set/Encoder.mlmodelc/weights/weight.bin"), None)


if __name__ == "__main__":
    unittest.main()
