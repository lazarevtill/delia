"""tools/speech-bench.py: the request it hands the test, the executable it finds and the tables it prints. The scoring
itself is Rust, in apps/windows/crates/delia-speech/tests/speech_bench.rs."""
import hashlib
import importlib.util
import json
import tempfile
import unittest
from pathlib import Path
from types import SimpleNamespace

SPEC = importlib.util.spec_from_file_location("speech_bench", Path(__file__).resolve().parents[1] / "speech-bench.py")
bench = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(bench)


def args(**kw):
    return SimpleNamespace(**dict({"engine": "parakeet", "mode": "transcribe", "output": None, "wav": None,
                                   "reference": None, "manifest": None, "set_dir": None, "max_chunk_seconds": None}, **kw))


class Bench(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name)

    def test_the_request_names_absolute_paths_and_the_inputs_hashes(self):
        (self.root / "manifest.json").write_text('{"items": []}', encoding="utf-8")
        (self.root / "SHA256SUMS").write_bytes(b"sums\n")
        body = bench.request(args(output=str(self.root / "out.json"), manifest=str(self.root / "manifest.json"),
                                  set_dir=str(self.root / "candidate")))
        self.assertEqual(set(body), {"engine", "mode", "context", "output", "manifest", "setDir"})
        self.assertTrue(all(Path(body[k]).is_absolute() for k in ("output", "manifest", "setDir")))
        self.assertRegex(body["context"]["testedSHA"], "^[0-9a-f]{40}$")
        inputs = body["context"]["inputs"]
        self.assertEqual(inputs[str((self.root / "SHA256SUMS").resolve())], hashlib.sha256(b"sums\n").hexdigest())
        self.assertEqual(len(inputs), 2)

    def test_a_chunk_length_goes_to_the_test_only_when_given(self):
        (self.root / "a.wav").write_bytes(b"RIFF")
        output = str(self.root / "out.json")
        self.assertNotIn("maxChunkSeconds", bench.request(args(output=output, wav=str(self.root / "a.wav"))))
        body = bench.request(args(output=output, wav=str(self.root / "a.wav"), max_chunk_seconds=14.96))
        self.assertEqual(body["maxChunkSeconds"], 14.96)

    def test_an_existing_result_is_never_replaced(self):
        (self.root / "out.json").write_text("keep", encoding="utf-8")
        with self.assertRaises(SystemExit):
            bench.request(args(output=str(self.root / "out.json"), wav=str(self.root / "a.wav")))
        self.assertEqual((self.root / "out.json").read_text(encoding="utf-8"), "keep")

    def test_the_executable_is_the_bench_tests(self):
        messages = "\n".join([
            "Compiling",
            json.dumps({"reason": "compiler-artifact", "target": {"name": "delia_speech"}, "executable": "C:\\lib.exe"}),
            json.dumps({"reason": "compiler-artifact", "target": {"name": "speech_bench"}, "executable": "C:\\bench.exe"}),
            json.dumps({"reason": "build-finished", "success": True})])
        self.assertEqual(bench.executable(messages), Path("C:\\bench.exe"))
        with self.assertRaises(SystemExit):
            bench.executable(messages.splitlines()[1])

    def test_the_report_has_a_row_per_run_and_each_meeting_runs_languages_and_items(self):
        common = {"engine": "parakeet", "set": "parakeet-tdt-0.6b-v3-int8", "setDir": "C:\\m", "loadSeconds": 1.5,
                  "readySeconds": 1.6, "cpuSeconds": 9.0, "peakPrivateBytes": 1024 * 2 ** 20, "maxChunkSeconds": 14.96}
        timed = {"mode": "transcribe", "audioSeconds": 40.0, "decodeSeconds": 2.0, "realTimeFactor": 20.0,
                 "decodeCpuSeconds": 8.0}
        runs = {"load.json": dict(common, mode="load", set=None, setDir="C:\\candidate"),
                "fixture.json": dict(common, **timed, wordErrors=1, referenceWords=126),
                "meetings.json": dict(common, **timed, threeLanguageMean=0.1, wordWeightedWER=0.125,
                                      languages={"en": {"items": 1, "wordErrors": 1, "referenceWords": 8,
                                                        "insertions": 0, "deletions": 1, "substitutions": 0}},
                                      items=[{"id": "en-a", "language": "en", "wordErrors": 1, "referenceWords": 8}])}
        for name, result in runs.items():
            (self.root / name).write_text(json.dumps(result), encoding="utf-8")
        text = bench.report([str(self.root / name) for name in runs])
        self.assertIn("| load.json | parakeet | C:\\candidate (explicit folder) | load | 14.96 | 1.50 | 1.60 |", text)
        self.assertIn("| 20.0 | 8.00 | 9.00 | 1024 | 0.79 % (1/126) |", text)
        self.assertIn("| en | 1 | 12.50 % (1/8) | 0 | 1 | 0 |", text)
        self.assertIn("Three-language mean: 10.0000 %; word-weighted: 12.50 %", text)
        self.assertIn("| en-a | en | 12.50 % (1/8) |", text)

    def test_a_meeting_result_from_before_the_error_breakdown_still_reports(self):
        # Results written before insertions, deletions and substitutions were counted carry only the error total.
        older = {"engine": "parakeet", "set": "parakeet-tdt-0.6b-v3-int8", "setDir": "C:\\m", "loadSeconds": 1.5,
                 "readySeconds": 1.6, "cpuSeconds": 9.0, "peakPrivateBytes": 1024 * 2 ** 20, "maxChunkSeconds": 28,
                 "mode": "transcribe", "audioSeconds": 40.0, "decodeSeconds": 2.0, "realTimeFactor": 20.0,
                 "decodeCpuSeconds": 8.0, "threeLanguageMean": 0.1, "wordWeightedWER": 0.125,
                 "languages": {"en": {"items": 1, "wordErrors": 1, "referenceWords": 8}},
                 "items": [{"id": "en-a", "language": "en", "wordErrors": 1, "referenceWords": 8}]}
        (self.root / "older.json").write_text(json.dumps(older), encoding="utf-8")
        text = bench.report([str(self.root / "older.json")])
        self.assertIn("| en | 1 | 12.50 % (1/8) | – | – | – |", text)


if __name__ == "__main__":
    unittest.main()
