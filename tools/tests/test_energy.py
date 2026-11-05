import io
import re
import sys
import tempfile
import unittest
from pathlib import Path
from unittest import mock

TOOLS = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(TOOLS))

import delia  # noqa: E402
from delialib import energy  # noqa: E402

# Two samples as powermetrics prints them on Apple Silicon with the cpu_power, gpu_power, ane_power and tasks
# samplers: the elapsed time in the header, a tasks table, then the power lines. The second sample is a partial one.
RUN = """*** Sampled system activity (Tue Nov  4 21:00:00 2026 +0100) (1003.12ms elapsed) ***

*** Running tasks ***

Name                               ID     CPU ms/s  samp ms/s  User%  Deadlines (<2 ms, 2-5 ms)  Wakeups (Intr, Pkg idle)  GPU ms/s
delia-speech-bench                 4242   980.50    800.00       95.10  0.00    0.00               12.00    3.00              0.00
WindowServer                       150    20.10     0.00       40.00  0.00    0.00               100.00   50.00             5.00
ALL_TASKS                          -2     1100.00   0.00       90.00  0.00    0.00               200.00   60.00             5.00

**** Processor usage ****

CPU Power: 4000 mW
GPU Power: 100 mW
ANE Power: 1000 mW
Combined Power (CPU + GPU + ANE): 5100 mW

*** Sampled system activity (Tue Nov  4 21:00:01 2026 +0100) (500.00ms elapsed) ***

*** Running tasks ***

Name                               ID     CPU ms/s  samp ms/s  User%  Deadlines (<2 ms, 2-5 ms)  Wakeups (Intr, Pkg idle)  GPU ms/s
delia-speech-bench                 4242   1000.00   300.00       95.10  0.00    0.00               12.00    3.00              0.00
ALL_TASKS                          -2     1100.00   0.00       90.00  0.00    0.00               200.00   60.00             5.00

**** Processor usage ****

CPU Power: 2000 mW
GPU Power: 0 mW
ANE Power: 500 mW
Combined Power (CPU + GPU + ANE): 2500 mW
DELIA_CAPTURE_OK
"""

BASELINE = """*** Sampled system activity (Tue Nov  4 20:58:00 2026 +0100) (1000.00ms elapsed) ***

*** Running tasks ***

Name                               ID     CPU ms/s  samp ms/s  User%  Deadlines (<2 ms, 2-5 ms)  Wakeups (Intr, Pkg idle)  GPU ms/s
WindowServer                       150    20.10     0.00       40.00  0.00    0.00               100.00   50.00             5.00

**** Processor usage ****

CPU Power: 300 mW
GPU Power: 10 mW
ANE Power: 0 mW
Combined Power (CPU + GPU + ANE): 310 mW

*** Sampled system activity (Tue Nov  4 20:58:01 2026 +0100) (1000.00ms elapsed) ***

*** Running tasks ***

Name                               ID     CPU ms/s  samp ms/s  User%
kernel_task                        0      10.00     0.00       0.00

**** Processor usage ****

CPU Power: 100 mW
GPU Power: 10 mW
ANE Power: 0 mW
Combined Power (CPU + GPU + ANE): 110 mW
DELIA_CAPTURE_OK
"""


class Energy(unittest.TestCase):
    # spec: speech R1; hardware-tests.md energy capture contract.
    def test_every_sample_requires_a_complete_tasks_section(self):
        for source in (RUN, BASELINE):
            heads = list(energy.SAMPLE.finditer(source))
            for index, head in enumerate(heads):
                end = heads[index + 1].start() if index + 1 < len(heads) else len(source)
                sample = source[head.start():end]
                mutations = [
                    re.sub(r"\*\*\* Running tasks \*\*\*.*?(?=\*\*\*\* Processor usage)", "", sample, flags=re.S),
                    sample.replace("*** Running tasks ***", ""),
                    re.sub(r"^Name.*\n", "", sample, flags=re.M),
                    sample.replace("**** Processor usage ****", ""),
                    re.sub(r"^\S+\s+-?\d+.*\n", "", sample, flags=re.M),
                ]
                for mutation in mutations:
                    with self.subTest(source=source[:85], sample=index + 1, mutation=mutation):
                        with self.assertRaisesRegex(ValueError, f"sample {index + 1}.*tasks"):
                            energy.parse(source[:head.start()] + mutation + source[end:])

    def test_terminal_sample_must_attribute_the_bench_even_if_an_earlier_one_did(self):
        start = list(energy.SAMPLE.finditer(RUN))[-1].start()
        run = RUN[:start] + RUN[start:].replace("delia-speech-bench", "other-process")
        lines, errors = energy.report(self.write("run.txt", run), self.write("baseline.txt", BASELINE))
        self.assertEqual(lines, [])
        self.assertIn("terminal sample", errors[0])
        self.assertIn("no tasks row for delia-speech-bench", errors[0])

    def test_sanitized_real_samples_keep_elapsed_power_and_normalized_cpu(self):
        fixtures = TOOLS.parent / "shared/fixtures/speech"
        text = (fixtures / "energy-run.txt").read_text()
        joules, seconds, cpu = energy.parse(text)
        self.assertAlmostEqual(seconds, 1.80548 + 0.15537)
        self.assertAlmostEqual(joules["CPU"], 5.533 * 1.80548 + 4.834 * 0.15537)
        self.assertAlmostEqual(joules["GPU"], 0.331 * 1.80548)
        self.assertAlmostEqual(joules["ANE"], 0.097 * 1.80548 + 1.204 * 0.15537)
        self.assertAlmostEqual(cpu["delia-speech-bench"], 0.25487 * 1.80548 + 0.85784 * 0.15537)
        baseline = fixtures / "energy-baseline.txt"
        self.assertAlmostEqual(energy.parse(baseline.read_text())[0]["CPU"], 2.510 * 1.84631)
        lines, errors = energy.report(fixtures / "energy-run.txt", baseline)
        self.assertEqual(errors, [])
        self.assertEqual(lines[-1], "total: raw 11.7 J, baseline 5.4 J, net 6.3 J")
        with self.assertRaises(ValueError):
            energy.parse(text.replace("DELIA_CAPTURE_OK", "DELIA_CAPTURE_FAILED"))
        for fixture in (text, baseline.read_text()):
            names = re.findall(r"^(\S+)\s+-?\d+\s+\d", fixture, re.M)
            self.assertTrue(all(name in ("delia-speech-bench", "kernel_task") or re.fullmatch(r"process-\d+", name)
                                for name in names))

    def test_real_terminal_sample_without_bench_invalidates_the_recorded_success_marker(self):
        fixtures = TOOLS.parent / "shared/fixtures/speech"
        lines, errors = energy.report(fixtures / "energy-terminal-unattributed.txt", fixtures / "energy-baseline.txt")
        self.assertEqual(lines, [])
        self.assertEqual(errors, ["terminal sample has no tasks row for delia-speech-bench"])

    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name)

    def write(self, name, text):
        path = self.root / name
        path.write_text(text, encoding="utf-8")
        return path

    def test_power_is_integrated_over_each_samples_elapsed_time_with_the_last_partial_one(self):
        joules, elapsed, cpu = energy.parse(RUN)
        self.assertAlmostEqual(elapsed, 1.50312)
        self.assertAlmostEqual(joules["CPU"], 4.0 * 1.00312 + 2.0 * 0.5)
        self.assertAlmostEqual(joules["GPU"], 0.1 * 1.00312)
        self.assertAlmostEqual(joules["ANE"], 1.0 * 1.00312 + 0.5 * 0.5)
        self.assertAlmostEqual(cpu["delia-speech-bench"], 0.8 * 1.00312 + 0.3 * 0.5)

    def test_a_capture_without_samples_or_without_a_subsystem_is_an_error(self):
        with self.assertRaises(ValueError) as e:
            energy.parse("")
        self.assertIn("did not start", str(e.exception))
        with self.assertRaises(ValueError) as e:
            energy.parse(RUN.replace("ANE Power: 500 mW\n", ""))
        self.assertIn("sample 2 has no ANE Power line", str(e.exception))

    def test_the_report_subtracts_the_baseline_scaled_to_the_runs_length(self):
        run, baseline = self.write("run.txt", RUN), self.write("baseline.txt", BASELINE)
        lines, errors = energy.report(run, baseline)
        self.assertEqual(errors, [])
        self.assertEqual(lines[0], "run 1.5 s, baseline baseline.txt 2.0 s, delia-speech-bench CPU time 1.0 s")
        # Baseline CPU: 0.4 J over 2 s, scaled to 1.50312 s = 0.30062 J.
        self.assertEqual(lines[1], "CPU: raw 5.0 J, baseline 0.3 J, net 4.7 J")
        self.assertEqual(lines[-1], "total: raw 6.4 J, baseline 0.3 J, net 6.1 J")

    def test_a_run_without_the_bench_in_the_tasks_sampler_is_an_error(self):
        run = self.write("run.txt", RUN.replace("delia-speech-bench", "other-process"))
        baseline = self.write("baseline.txt", BASELINE)
        lines, errors = energy.report(run, baseline)
        self.assertEqual(lines, [])
        self.assertIn("no tasks row for delia-speech-bench", errors[0])

    def test_zero_sample_normalized_cpu_is_zero_even_when_ordinary_cpu_is_nonzero(self):
        zero = RUN.replace("800.00", "0.00").replace("300.00", "0.00")
        self.assertEqual(energy.parse(zero)[2]["delia-speech-bench"], 0)

    def test_a_failed_run_with_a_bench_row_is_not_a_measurement(self):
        failed = RUN.replace("DELIA_CAPTURE_OK", "DELIA_CAPTURE_FAILED")
        with self.assertRaises(ValueError):
            energy.parse(failed)
        run, baseline = self.write("failed.txt", failed), self.write("baseline.txt", BASELINE)
        self.assertTrue(energy.medians([(run, baseline)])[1])

    def test_a_truncated_terminal_sample_and_a_missing_handshake_fail(self):
        partial = RUN[:RUN.rindex("ANE Power:")]
        with self.assertRaises(ValueError):
            energy.parse(partial)
        for capture in (partial, RUN.replace("DELIA_CAPTURE_OK", "")):
            run = self.write("partial.txt", capture)
            self.assertTrue(energy.report(run, self.write("baseline.txt", BASELINE))[1])

    def test_the_command_prints_the_median_of_three_runs_each_against_its_own_baseline(self):
        pairs = []
        for i in range(3):
            run = self.write(f"run{i}.txt", RUN.replace("CPU Power: 4000 mW", f"CPU Power: {4000 + i * 1000} mW"))
            pairs += [str(run), str(self.write(f"baseline{i}.txt", BASELINE))]
        out, err = io.StringIO(), io.StringIO()
        with mock.patch("sys.stdout", out), mock.patch("sys.stderr", err):
            code = delia.main(["energy", *pairs], root=self.root)
        self.assertEqual((code, err.getvalue()), (0, ""))
        self.assertIn("baseline baseline1.txt", out.getvalue())
        self.assertTrue(out.getvalue().rstrip().endswith("median of 3 net totals: 7.1 J"), out.getvalue())
        with mock.patch("sys.stdout", io.StringIO()), mock.patch("sys.stderr", err):
            self.assertEqual(delia.main(["energy", pairs[0]], root=self.root), 1)
            self.assertEqual(delia.main(["energy", pairs[0], str(self.root / "missing.txt")], root=self.root), 1)
        self.assertIn("pairs", err.getvalue())
        self.assertIn("missing.txt", err.getvalue())


if __name__ == "__main__":
    unittest.main()
