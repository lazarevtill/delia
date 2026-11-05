"""Exercise the sampler/child handshake without root, models or hardware."""
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[2]
SCRIPT = ROOT / "apps/mac/scripts/speech-energy.sh"

SAMPLER = r'''
import os, pathlib, signal, sys, time
capture, events, mode = pathlib.Path(sys.argv[1]), pathlib.Path(sys.argv[2]), sys.argv[3]
def sample(*_):
    if mode == "dead":
        sys.exit(7)
    with capture.open("a") as out:
        out.write("*** Sampled system activity (test) (500.00ms elapsed) ***\n")
        out.write("*** Running tasks ***\nName ID CPU ms/s samp ms/s User%\n")
        out.write("delia-speech-bench 4242 100 100 95\n**** Processor usage ****\nCPU Power: 100 mW\n")
        out.flush()
        if mode == "truncated":
            return
        time.sleep(0.2)
        out.write("GPU Power: 0 mW\nANE Power: 50 mW\n")
        with events.open("a") as event:
            event.write("complete\n")
        out.write("Combined Power (CPU + GPU + ANE): 150 mW\n")
        out.flush()
signal.signal(signal.SIGUSR1, sample)
signal.signal(signal.SIGINT, lambda *_: sys.exit(0))
while True:
    signal.pause()
'''

CHILD = r'''
import pathlib, sys
mode, capture, events, output = sys.argv[1:5]
if mode == "failed-child":
    sys.exit(7)
ready = pathlib.Path(sys.argv[sys.argv.index("--energy-ready") + 1])
print('{"complete": true}', flush=True)
ready.write_text("ready\n")
ack = sys.stdin.readline()
with pathlib.Path(events).open("a") as event:
    event.write("ack\n")
assert ack == "sampled\n"
assert pathlib.Path(capture).read_text().rstrip().endswith("Combined Power (CPU + GPU + ANE): 150 mW")
if mode == "failed-after-ready":
    sys.exit(7)
pathlib.Path(output).write_text('{"complete": true}\n')
'''

HARNESS = r'''
source "$1"
initialize_capture
# These replacements never invoke sudo or powermetrics.
sampler_control() {
    if [ "$1" = powermetrics ]; then
        exec "$TEST_PYTHON" "$TEST_ROOT/sampler.py" "$TEST_ROOT/capture.txt" "$TEST_ROOT/events.txt" "$TEST_MODE"
    else
        if [ "$2" = -INFO ]; then builtin kill -USR1 "$3"; else builtin kill "${@:2}"; fi
    fi
}
find_sampler() { echo "$1"; }
samplers=cpu_power,gpu_power,ane_power,tasks
sample bench "$TEST_ROOT/capture.txt" "$TEST_PYTHON" "$TEST_ROOT/child.py" "$TEST_MODE" "$TEST_ROOT/capture.txt" "$TEST_ROOT/events.txt" "$TEST_ROOT/result.json"
'''


class SpeechEnergyCapture(unittest.TestCase):
    def run_capture(self, mode):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        root = Path(tmp.name)
        (root / "sampler.py").write_text(SAMPLER)
        (root / "child.py").write_text(CHILD)
        env = dict(os.environ, TEST_ROOT=str(root), TEST_MODE=mode, TEST_PYTHON=sys.executable)
        result = subprocess.run(["bash", "-c", HARNESS, "test", str(SCRIPT)], cwd=ROOT,
                                env=env, capture_output=True, text=True, timeout=20)
        capture = root / "capture.txt"
        self.assertTrue(capture.exists(), result.stderr)
        return root, result, capture.read_text()

    def test_acknowledgement_waits_for_a_complete_terminal_sample(self):
        root, result, capture = self.run_capture("complete")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual((root / "events.txt").read_text().splitlines(), ["complete", "ack"])
        self.assertTrue((root / "result.json").exists())
        self.assertTrue(capture.rstrip().endswith("DELIA_CAPTURE_OK"))

    def test_a_failed_child_is_rejected_before_and_after_ready(self):
        for mode in ("failed-child", "failed-after-ready"):
            with self.subTest(mode=mode):
                root, result, capture = self.run_capture(mode)
                self.assertNotEqual(result.returncode, 0)
                self.assertIn("DELIA_CAPTURE_FAILED", capture)
                self.assertNotIn("DELIA_CAPTURE_OK", capture)
                self.assertFalse((root / "result.json").exists())

    def test_a_dead_sampler_never_acknowledges_the_child(self):
        self.assert_sampler_failure("dead")

    def test_a_truncated_terminal_sample_never_acknowledges_the_child(self):
        self.assert_sampler_failure("truncated")

    def assert_sampler_failure(self, mode):
        root, result, capture = self.run_capture(mode)
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("DELIA_CAPTURE_FAILED", capture)
        self.assertNotIn("DELIA_CAPTURE_OK", capture)
        self.assertFalse((root / "result.json").exists())
        self.assertFalse((root / "events.txt").exists(), "no acknowledgement before a complete sample")


if __name__ == "__main__":
    unittest.main()
