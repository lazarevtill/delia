"""The transcription bench's energy script: the speech script's sampler and child handshake, run with this script and
the delia-transcription-bench process, and its own refusals before anything is built or measured. No root, models or
hardware: sudo and pmset are fakes on PATH."""
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import unittest

import test_speech_energy_capture as speech

ROOT = Path(__file__).resolve().parents[2]
SCRIPT = ROOT / "apps/mac/scripts/transcription-energy.sh"
sys.path.insert(0, str(ROOT / "tools"))
from delialib.energy import hidden_arm_errors, hidden_verdict  # noqa: E402


# spec: speech R1; hardware-tests.md: no failed, truncated or unattributed bench capture becomes energy evidence.
class TranscriptionEnergyCapture(speech.SpeechEnergyCapture):
    script, process = SCRIPT, "delia-transcription-bench"


@unittest.skipIf(os.name == "nt", "apps/mac/scripts/transcription-energy.sh is a Mac script")
class TranscriptionEnergyRefusals(unittest.TestCase):
    """transcription_main in a clean copy of the repository's scripts and config, so the tree check passes."""

    def run_main(self, *args, hardware=True, sudo_status=0, power="Battery Power"):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        root = Path(tmp.name)
        for rel in ("apps/mac/scripts/speech-energy.sh", "apps/mac/scripts/transcription-energy.sh",
                    "shared/config/app.json", "shared/config/speech.json", "shared/config/transcription-bench-mac.json",
                    "shared/config/transcription-mac.json"):
            (root / rel).parent.mkdir(parents=True, exist_ok=True)
            shutil.copy(ROOT / rel, root / rel)
        (root / "hour.wav").write_bytes(b"RIFF")
        bin_dir = root / "bin"
        bin_dir.mkdir()
        for name, body in (("sudo", f"exit {sudo_status}"), ("pmset", f"echo \"Now drawing from '{power}'\""),
                           ("swift", "echo swift-was-run >&2; exit 9")):
            (bin_dir / name).write_text(f"#!/bin/bash\n{body}\n")
            (bin_dir / name).chmod(0o755)
        git = ["git", "-C", str(root), "-c", "user.name=t", "-c", "user.email=t@example.invalid"]
        subprocess.run(git[:3] + ["init", "-q"], check=True)
        (root / ".gitignore").write_text("bin/\nhour.wav\n")
        subprocess.run(git + ["add", "-A"], check=True)
        subprocess.run(git + ["commit", "-qm", "fixture"], check=True)
        env = dict(os.environ, PATH=str(bin_dir) + os.pathsep + os.environ["PATH"])
        env.pop("DELIA_HW_TESTS", None)
        if hardware:
            env["DELIA_HW_TESTS"] = "1"
        return subprocess.run(["bash", str(root / "apps/mac/scripts/transcription-energy.sh"), *args],
                              env=env, capture_output=True, text=True, timeout=30)

    def assert_refused(self, result, code):
        self.assertNotEqual(result.returncode, 0)
        self.assertIn(code, result.stderr)
        self.assertNotIn("swift-was-run", result.stderr, "nothing is built before every refusal check")

    def test_hardware_opt_in_is_required(self):
        self.assert_refused(self.run_main("english", "hour.wav", hardware=False), "hardware-opt-in-required")

    def test_an_unknown_workload_is_refused(self):
        self.assert_refused(self.run_main("dictation", "hour.wav"), "invalid-workload")

    def test_unavailable_owner_authorization_stops_without_asking(self):
        result = self.run_main("english", "hour.wav", sudo_status=1)
        self.assert_refused(result, "owner-authorization-unavailable")
        self.assertNotIn("sudo -v", result.stderr)

    def test_a_run_on_ac_power_is_refused(self):
        self.assert_refused(self.run_main("russian", "hour.wav", power="AC Power"), "battery-required")


if __name__ == "__main__":
    unittest.main()


ARM = dict(modelReady=True, realtime=True, recordSeconds=3600, completeWAVs=True, liveLoads=0, liveDecodes=0, liveReads=0,
           liveTimerWakes=0, publications=0, samples={"microphone": 57600000, "system": 57600000},
           wavSHA256={"microphone": "a" * 64, "system": "b" * 64})


# spec: recording R34; the hidden hour matches recording alone only with valid pairs and a tight enough interval.
class HiddenEnergyValidator(unittest.TestCase):
    def test_valid_arms_have_no_errors_and_each_defect_is_named(self):
        control, hidden = dict(ARM, arm="recording-alone"), dict(ARM, arm="hidden-recording")
        self.assertEqual(hidden_arm_errors(control, hidden, 3600), [])
        for arm, key, value in (("hidden", "liveDecodes", 1), ("hidden", "liveTimerWakes", 3), ("control", "liveReads", 2),
                                ("hidden", "realtime", False), ("control", "recordSeconds", 60), ("hidden", "completeWAVs", False),
                                ("hidden", "modelReady", False), ("hidden", "arm", "recording-alone"),
                                ("hidden", "wavSHA256", {"microphone": "c" * 64, "system": "b" * 64})):
            with self.subTest(arm=arm, key=key):
                pair = {"control": dict(control), "hidden": dict(hidden)}
                pair[arm][key] = value
                self.assertTrue(hidden_arm_errors(pair["control"], pair["hidden"], 3600))

    def test_the_verdict_needs_three_pairs_and_the_precision_budget(self):
        self.assertEqual(hidden_verdict([0.01, -0.01, 0.0], 0.05)[0], "matches-recording-alone")
        self.assertEqual(hidden_verdict([0.5, -0.5, 0.4], 0.05)[0], "inconclusive")
        self.assertEqual(hidden_verdict([1.0, 1.01, 0.99], 0.05)[0], "differs")
        self.assertEqual(hidden_verdict([0.0, 0.0], 0.05)[0], "invalid")
        self.assertEqual(hidden_verdict([0.0, float("nan"), 0.0], 0.05)[0], "invalid")
        verdict, mean, half = hidden_verdict([0.01, 0.02, 0.03], 0.05)
        self.assertAlmostEqual(mean, 0.02)
        self.assertAlmostEqual(half, 4.303 * 0.01 / 3 ** 0.5, places=6)
