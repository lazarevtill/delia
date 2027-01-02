"""Exercise the sampler/child handshake without root, models or hardware."""
import json
import os
import signal
from pathlib import Path
import subprocess
import sys
import tempfile
import time
import unittest
from unittest.mock import patch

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
        if mode != "missing-tasks":
            out.write("*** Running tasks ***\nName ID CPU ms/s samp ms/s User%\n")
            name = "other-process" if mode == "missing-bench" else os.environ["TEST_PROCESS"]
            out.write(f"{name} 4242 100 100 95\n")
        out.write("**** Processor usage ****\nCPU Power: 100 mW\n")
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
pathlib.Path(os.environ["TEST_ROOT"], "sampler.pid").write_text(str(os.getpid()))
while True:
    signal.pause()
'''

CHILD = r'''
import os, pathlib, sys, time
mode, capture, events, output = sys.argv[1:5]
pathlib.Path(os.environ["TEST_ROOT"], "worker.pid").write_text(str(os.getpid()))
if mode == "failed-child":
    sys.exit(7)
ready = pathlib.Path(sys.argv[sys.argv.index("--energy-ready") + 1])
print('{"complete": true}', flush=True)
time.sleep(float(os.environ["TEST_CHILD_DELAY"]))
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

# PATH fakes exercise the real sudo command boundary and a separate sudo/child PID.
SUDO = r'''
import os, pathlib, signal, subprocess, sys
if sys.argv[1:] == ["--warm-up"]:
    sys.exit(0)
root = pathlib.Path(os.environ["TEST_ROOT"])
assert sys.argv[1] == "-n", "sudo must never prompt"
args = sys.argv[2:]
if args[0] == "powermetrics":
    root.joinpath("sudo.pid").write_text(str(os.getpid()))
    child = subprocess.Popen([sys.executable, str(root / "sampler.py"), str(root / "capture.txt"),
                              str(root / "events.txt"), os.environ["TEST_MODE"]])
    signal.signal(signal.SIGINT, lambda *_: child.send_signal(signal.SIGINT))
    sys.exit(child.wait())
assert args[0] == "kill"
with root.joinpath("signals.txt").open("a") as stream:
    stream.write(" ".join(args[1:]) + "\n")
if os.environ["TEST_MODE"] == "shutdown-refused" and args[1] in ("-INT", "-KILL"):
    sys.exit(1)
if os.environ["TEST_MODE"] in ("shutdown-stuck", "discovery-stuck") and args[1] == "-INT":
    sys.exit(0)
sig = {"-INFO": signal.SIGUSR1, "-INT": signal.SIGINT, "-KILL": signal.SIGKILL, "-STOP": signal.SIGSTOP}[args[1]]
try:
    os.kill(int(args[2]), sig)
except ProcessLookupError:
    sys.exit(1)
'''

HARNESS = r'''
source "$1"
initialize_capture
kill() {
    if [ "$TEST_MODE" = root-owned ] && [ "$1" = -0 ]; then
        for file in "$TEST_ROOT/sudo.pid" "$TEST_ROOT/sampler.pid"; do
            if [ -f "$file" ] && [ "$2" = "$(cat "$file")" ]; then
                echo "kill: ($2) - Operation not permitted (EPERM)" >&2
                return 1
            fi
        done
    fi
    builtin kill "$@"
}
find_sampler() {
    case $TEST_MODE in discovery-failed | discovery-stuck) return 1 ;; esac
    [ -f "$TEST_ROOT/sampler.pid" ] && cat "$TEST_ROOT/sampler.pid"
}
samplers=cpu_power,gpu_power,ane_power,tasks
sample_interval=0.05
poll_interval=0.02
timeout_seconds=2
sample bench "$TEST_ROOT/capture.txt" "$TEST_PYTHON" "$TEST_ROOT/child.py" "$TEST_MODE" "$TEST_ROOT/capture.txt" "$TEST_ROOT/events.txt" "$TEST_ROOT/result.json"
'''


# The script is the Mac's (sudo powermetrics); its harness needs POSIX process groups and executable #! fakes, so it runs
# on the Mac and on the Linux CI, not on Windows.
@unittest.skipIf(os.name == "nt", "apps/mac/scripts/speech-energy.sh is a Mac script that needs POSIX process groups")
class SpeechEnergyCapture(unittest.TestCase):
    # The transcription bench's script sources this one and runs the same tests with its own script and process.
    script, process = SCRIPT, "delia-speech-bench"

    @classmethod
    def setUpClass(cls):
        # One fake sudo for the class, started once here: a Mac that scans each new executable can hold its first start
        # for seconds, past the harness's 2-second waits.
        bin_dir = tempfile.TemporaryDirectory()
        cls.addClassCleanup(bin_dir.cleanup)
        cls.bin = Path(bin_dir.name)
        sudo = cls.bin / "sudo"
        sudo.write_text(f"#!{sys.executable}\n" + SUDO)
        sudo.chmod(0o755)
        subprocess.run([str(sudo), "--warm-up"], check=True, timeout=60)

    def run_capture(self, mode, child_delay=0):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        root = Path(tmp.name)
        (root / "sampler.py").write_text(SAMPLER)
        (root / "child.py").write_text(CHILD)
        env = dict(os.environ, TEST_ROOT=str(root), TEST_MODE=mode, TEST_PYTHON=sys.executable, TEST_PROCESS=self.process,
                   TEST_CHILD_DELAY=str(child_delay), PATH=str(self.bin) + os.pathsep + os.environ["PATH"])
        # A deliberately unterminated child must not keep communicate()'s pipes open after the script exits.
        with (root / "stdout.txt").open("w") as out, (root / "stderr.txt").open("w") as err:
            process = subprocess.Popen(["bash", "-c", HARNESS, "test", str(self.script)], cwd=ROOT,
                                       env=env, stdout=out, stderr=err, start_new_session=True)
            cleanup_needed = True
            try:
                process.wait(timeout=15)
                if mode != "shutdown-refused":
                    for pid_file in (root / "sudo.pid", root / "sampler.pid", root / "worker.pid"):
                        if pid_file.exists():
                            with self.assertRaises(ProcessLookupError, msg=f"live process: {pid_file.name}"):
                                os.kill(int(pid_file.read_text()), 0)
                    # The group is gone. Its numeric ID can now be reused.
                    cleanup_needed = False
                result = subprocess.CompletedProcess(process.args, process.returncode,
                    (root / "stdout.txt").read_text(), (root / "stderr.txt").read_text())
            except subprocess.TimeoutExpired:
                self.fail("capture/cleanup did not finish within 15 seconds")
            finally:
                if cleanup_needed:
                    try:
                        os.killpg(process.pid, signal.SIGKILL)
                    except ProcessLookupError:
                        pass
                    process.wait(timeout=5)
        capture = root / "capture.txt"
        self.assertTrue(capture.exists(), result.stderr)
        return root, result, capture.read_text()

    # spec: speech R1; hardware-tests.md bounded sampler shutdown contract.
    def test_root_owned_sampler_is_stopped_when_kill_zero_returns_eperm(self):
        root, result, capture = self.run_capture("root-owned")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("DELIA_CAPTURE_OK", capture)
        self.assertIn("-INT " + (root / "sampler.pid").read_text(), (root / "signals.txt").read_text())

    def test_discovery_failure_stops_sudo_without_a_sampler_pid(self):
        root, result, capture = self.run_capture("discovery-failed")
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("DELIA_CAPTURE_FAILED", capture)
        self.assertIn("-INT " + (root / "sudo.pid").read_text(), (root / "signals.txt").read_text())

    def test_shutdown_timeout_escalates_to_kill_and_rejects_the_capture(self):
        root, result, capture = self.run_capture("shutdown-stuck")
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("DELIA_CAPTURE_FAILED", capture)
        self.assertNotIn("DELIA_CAPTURE_OK", capture)
        self.assertIn("-KILL " + (root / "sampler.pid").read_text(), (root / "signals.txt").read_text())
        self.assertIn("did not terminate", result.stderr)

    # A sudo that never relays SIGINT, as a starved one does, must not be killed out from under its sampler.
    def test_sigkill_takes_an_undiscovered_sampler_with_sudo(self):
        root, result, capture = self.run_capture("discovery-stuck")
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("DELIA_CAPTURE_FAILED", capture)
        self.assertIn("did not terminate", result.stderr)
        self.assertIn("-KILL " + (root / "sampler.pid").read_text(), (root / "signals.txt").read_text())

    def test_shutdown_signal_failure_is_reported_and_cannot_wait_forever(self):
        _, result, capture = self.run_capture("shutdown-refused")
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("DELIA_CAPTURE_FAILED", capture)
        self.assertIn("termination failed", result.stderr)

    def test_complete_power_without_tasks_or_terminal_bench_never_acknowledges(self):
        for mode in ("missing-tasks", "missing-bench"):
            with self.subTest(mode=mode):
                root, result, capture = self.run_capture(mode)
                self.assertNotEqual(result.returncode, 0)
                self.assertIn("DELIA_CAPTURE_FAILED", capture)
                self.assertFalse((root / "result.json").exists())
                self.assertNotIn("ack", (root / "events.txt").read_text())

    # spec: speech R1; hardware-tests.md: each bounded wait lasts at least its configured time.
    def test_a_bounded_wait_lasts_at_least_its_configured_time(self):
        time.sleep((0.5 - time.time()) % 1)  # Start mid-second: bash's SECONDS counts whole seconds.
        start = time.monotonic()
        result = subprocess.run(["bash", "-c", 'source "$1"; timeout_seconds=1 poll_interval=0.02; sleep 5 & '
            'status=0; await_exit $! || status=$?; kill $!; exit "$status"', "test", str(self.script)],
            capture_output=True, text=True, timeout=10)
        self.assertEqual(result.returncode, 1, result.stderr)
        self.assertGreaterEqual(time.monotonic() - start, 1)

    def test_measurement_settings_and_identity_come_from_config(self):
        with tempfile.TemporaryDirectory() as folder:
            root = Path(folder)
            config = root / "shared/config"
            config.mkdir(parents=True)
            (config / "app.json").write_text(json.dumps({"identifier": "example.energy-test"}))
            (config / "speech.json").write_text(json.dumps({"energy": {
                "runs": 5, "baselineSeconds": 7, "sampleIntervalSeconds": 0.4,
                "pollIntervalSeconds": 0.03, "timeoutSeconds": 2}}))
            result = subprocess.run(["bash", "-c",
                'source "$1"; load_settings "$2"; printf "%s\\n" "$identifier" "$runs" "$seconds_baseline" '
                '"$sample_interval" "$poll_interval" "$timeout_seconds"', "test", str(self.script), str(root)],
                capture_output=True, text=True, timeout=5)
            self.assertEqual(result.returncode, 0, result.stderr)
            self.assertEqual(result.stdout.splitlines(), ["example.energy-test", "5", "7", "0.4", "0.03", "2"])

    def test_acknowledgement_waits_for_a_complete_terminal_sample(self):
        for delay in (0, 0.2):  # Include readiness later than the 50 ms sampling interval.
            with self.subTest(child_delay=delay):
                root, result, capture = self.run_capture("complete", child_delay=delay)
                self.assertEqual(result.returncode, 0, result.stderr)
                events = (root / "events.txt").read_text().splitlines()
                self.assertEqual(events[-2:], ["complete", "ack"])
                self.assertTrue(all(event == "complete" for event in events[:-2]), events)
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
        # spec: speech R1. Once the test processes exited, their group needs no signal.
        with patch.object(os, "killpg", wraps=os.killpg) as signal_group:
            self.assert_sampler_failure("truncated")
            signal_group.assert_not_called()

    def assert_sampler_failure(self, mode):
        root, result, capture = self.run_capture(mode)
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("DELIA_CAPTURE_FAILED", capture)
        self.assertNotIn("DELIA_CAPTURE_OK", capture)
        self.assertFalse((root / "result.json").exists())
        self.assertFalse((root / "events.txt").exists(), "no acknowledgement before a complete sample")


if __name__ == "__main__":
    unittest.main()
