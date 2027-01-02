"""Reference runner rules; no wheel or model inference in ordinary checks."""
import hashlib
import importlib.util
import json
import struct
import tempfile
import unittest
import wave
from pathlib import Path
from types import SimpleNamespace

SPEC = importlib.util.spec_from_file_location("gigaam_meetings", Path(__file__).resolve().parents[1] / "gigaam-meetings.py")
runner = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(runner)


def sha(path):
    return hashlib.sha256(path.read_bytes()).hexdigest()


class FakeRecognizer:
    def __init__(self, fail=False, **kwargs):
        self.kwargs, self.fail, self.streams = kwargs, fail, []

    def create_stream(self):
        stream = SimpleNamespace(result=SimpleNamespace(text=""))
        def accept(rate, samples):
            stream.rate, stream.samples = rate, list(samples)
        stream.accept_waveform = accept
        self.streams.append(stream)
        return stream

    def decode_stream(self, stream):
        if self.fail:
            raise RuntimeError("failed decode")
        stream.result.text = f"chunk-{len(self.streams)}"


class GigaamMeetings(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name)
        self.models = self.root / "models"
        config = self.root / "shared/config/speech.json"
        config.parent.mkdir(parents=True)
        config.write_text(json.dumps({"threads": 4, "minDecodeSeconds": 0.25,
            "engines": {"mac": {"gigaam": {"maxChunkSeconds": 20}}}}))
        self.requirements = config.parent / "gigaam-reference-requirements.txt"
        self.requirements.write_text("# pins\nsherpa-onnx==1.13.8 --hash=sha256:00\nsherpa-onnx-core==1.13.8 --hash=sha256:00\n")
        self.manifest = self.root / "manifest.json"
        self.manifest.write_text('{"items": []}')
        source = self.root / "ru.txt"
        source.write_text("reference")
        chunks = []
        for sequence, pcm in enumerate(([1, 2, 3], [4])):
            path = self.root / f"chunk-{sequence}.wav"
            with wave.open(str(path), "wb") as out:
                out.setparams((1, 2, 16000, 0, "NONE", "not compressed"))
                out.writeframes(struct.pack("<" + "h" * len(pcm), *pcm))
            chunks.append({"sequence": sequence, "offset": sequence * 3, "samples": len(pcm),
                           "minDecodeSamples": 4000, "wav": str(path), "sha256": sha(path)})
        self.jobs = {"schema": 1, "testedSHA": "a" * 40, "checkout": str(self.root), "manifest": str(self.manifest),
            "manifestSha256": sha(self.manifest), "speechConfig": str(config), "speechConfigSha256": sha(config),
            "inputHashes": {str(source): sha(source)}, "threads": 4,
            "items": [{"id": "ru-a", "chunks": chunks}, {"id": "ru-silent", "chunks": []}]}
        rows = []
        for name in ("encoder.int8.onnx", "decoder.onnx", "joiner.onnx", "tokens.txt"):
            path = self.models / "gigaam-v3-e2e-rnnt" / name
            path.parent.mkdir(parents=True, exist_ok=True)
            path.write_bytes(b"fake model")
            rows.append({"name": "gigaam-v3-e2e-rnnt/" + name, "size": path.stat().st_size, "sha256": sha(path)})
        (config.parent / "gigaam-reference-models.json").write_text(json.dumps(rows))
        self.jobs_path, self.output = self.root / "jobs.json", self.root / "result.json"

    def run_jobs(self, fake=None):
        self.jobs_path.write_text(json.dumps(self.jobs))
        fake = fake or FakeRecognizer()
        runner.run(self.jobs_path, self.models, "gigaam-v3-e2e-rnnt", self.output,
                   recognizer_factory=lambda **kw: (fake.kwargs.update(kw) or fake),
                   wheel_version="1.13.8", core_version="1.13.8", processors=2)
        return fake, json.loads(self.output.read_text())

    # spec: speech R1
    def test_the_wheel_must_be_the_version_the_requirements_pin(self):
        self.requirements.write_text("sherpa-onnx==2.0.1 --hash=sha256:00\n")
        with self.assertRaisesRegex(ValueError, "sherpa-onnx==2.0.1"):
            self.run_jobs()
        self.assertFalse(self.output.exists())

    # spec: speech R1
    def test_a_different_native_core_is_not_the_pinned_reference(self):
        self.requirements.write_text("sherpa-onnx==1.13.8 --hash=sha256:00\nsherpa-onnx-core==2.0.4 --hash=sha256:00\n")
        with self.assertRaisesRegex(ValueError, "sherpa-onnx-core"):
            self.run_jobs()
        self.assertFalse(self.output.exists())

    # spec: speech R1
    def test_reject_ambiguous_or_malformed_pins_before_decoding(self):
        pins = self.requirements.read_text()
        for bad in (pins + "sherpa-onnx== 2.0.0\n", pins + "sherpa-onnx-core==\n",
                    pins.replace("==1.", "== 1."), pins.replace("1.13.8", "1.13.8rc1")):
            with self.subTest(pins=bad):
                self.output.unlink(missing_ok=True)
                self.requirements.write_text(bad)
                with self.assertRaisesRegex(ValueError, "single sherpa-onnx"):
                    self.run_jobs()
                self.assertFalse(self.output.exists())

    # spec: speech R1 R2 R3 R4
    def test_chunk_order_padding_new_streams_silence_and_provenance(self):
        fake, result = self.run_jobs()
        self.assertEqual(len(fake.streams), 2)
        self.assertEqual(fake.streams[0].samples[:4], [1 / 32768, 2 / 32768, 3 / 32768, 0])
        self.assertEqual(fake.streams[1].samples[0], 4 / 32768)
        self.assertEqual([len(s.samples) for s in fake.streams], [4000, 4000])
        self.assertEqual([s.rate for s in fake.streams], [16000, 16000])
        self.assertEqual(fake.kwargs["num_threads"], 2)
        self.assertEqual(fake.kwargs["model_type"], "nemo_transducer")
        self.assertEqual(fake.kwargs["provider"], "cpu")
        self.assertEqual(fake.kwargs["decoding_method"], "greedy_search")
        self.assertEqual([item["text"] for item in result["items"]], ["chunk-1 chunk-2", ""])
        self.assertEqual(result["inputHashes"], self.jobs["inputHashes"])
        self.assertEqual(result["testedSHA"], self.jobs["testedSHA"])
        self.assertEqual(result["jobsSha256"], sha(self.jobs_path))
        self.assertEqual(result["wheelVersion"], "1.13.8")
        self.assertEqual(result["coreWheelVersion"], "1.13.8")
        self.assertEqual([c["samples"] for c in result["items"][0]["chunks"]], [3, 1])

    # spec: speech R6
    def test_decode_error_leaves_no_artifact_or_temporary_file(self):
        with self.assertRaises(RuntimeError):
            self.run_jobs(FakeRecognizer(fail=True))
        self.assertFalse(self.output.exists())
        self.assertEqual(list(self.root.glob(".result.json.*")), [])

    def test_input_hash_failure_precedes_recognizer_creation(self):
        Path(self.jobs["items"][0]["chunks"][0]["wav"]).write_bytes(b"corrupt")
        with self.assertRaises(ValueError):
            self.run_jobs()
        self.assertFalse(self.output.exists())

    def test_failed_second_chunk_leaves_no_partial_output(self):
        fake = FakeRecognizer()
        decode = fake.decode_stream
        def fail_second(stream):
            if len(fake.streams) == 2:
                raise ValueError("second failed")
            decode(stream)
        fake.decode_stream = fail_second
        with self.assertRaises(ValueError):
            self.run_jobs(fake)
        self.assertFalse(self.output.exists())

    def test_bad_sequence_samples_padding_metadata_and_models_fail(self):
        for key, value in (("sequence", 3), ("offset", -1), ("samples", 42), ("minDecodeSamples", 0)):
            with self.subTest(key=key):
                chunk = self.jobs["items"][0]["chunks"][0]
                original = chunk[key]; chunk[key] = value
                with self.assertRaises(ValueError):
                    self.run_jobs()
                chunk[key] = original
        self.jobs["items"].append(self.jobs["items"][0])
        with self.assertRaises(ValueError):
            self.run_jobs()
        self.jobs["items"].pop()
        (self.models / "gigaam-v3-e2e-rnnt/tokens.txt").write_text("changed")
        with self.assertRaises(ValueError):
            self.run_jobs()
        self.assertFalse(self.output.exists())

    def test_existing_output_is_never_replaced(self):
        self.output.write_text("old")
        with self.assertRaises(FileExistsError):
            self.run_jobs()
        self.assertEqual(self.output.read_text(), "old")


if __name__ == "__main__":
    unittest.main()
