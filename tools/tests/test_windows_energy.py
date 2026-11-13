"""tools/windows-energy.py: the process snapshot it parses, the process tree and the per-thread deltas it builds from
snapshots, the Energy Meter Interface records it reads, and the 20 % rule of its comparison. The Win32 calls themselves
run only on Windows, against a live delia.exe (docs/platforms/windows.md)."""
import importlib.util
import io
import json
import struct
import tempfile
import unittest
from contextlib import redirect_stderr, redirect_stdout
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
SPEC = importlib.util.spec_from_file_location("windows_energy", ROOT / "tools/windows-energy.py")
tool = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(tool)

BASE = 0x7FF6_0000_0000  # where the snapshot's buffer would sit in memory: ImageName.Buffer points into it


def process(buf, at, *, next_offset, pid, parent, name_at, name, threads, cycles=0, created=0, user=0, kernel=0,
            private=0, peak_private=0, working_set=0, peak_working_set=0):
    """One SYSTEM_PROCESS_INFORMATION record at `at`, laid out as the x64 SDK declares it, then its thread records.
    `threads` are (tid, kernel, user, created, context switches, state, wait reason)."""
    struct.pack_into("<I", buf, at + 0x00, next_offset)
    struct.pack_into("<I", buf, at + 0x04, len(threads))
    struct.pack_into("<Q", buf, at + 0x18, cycles)
    struct.pack_into("<q", buf, at + 0x20, created)
    struct.pack_into("<q", buf, at + 0x28, user)
    struct.pack_into("<q", buf, at + 0x30, kernel)
    encoded = name.encode("utf-16-le")
    struct.pack_into("<HH", buf, at + 0x38, len(encoded), len(encoded) + 2)
    struct.pack_into("<Q", buf, at + 0x40, BASE + name_at if name else 0)
    buf[name_at:name_at + len(encoded)] = encoded
    struct.pack_into("<Q", buf, at + 0x50, pid)
    struct.pack_into("<Q", buf, at + 0x58, parent)
    struct.pack_into("<Q", buf, at + 0x88, peak_working_set)
    struct.pack_into("<Q", buf, at + 0x90, working_set)
    struct.pack_into("<Q", buf, at + 0xB8, private)
    struct.pack_into("<Q", buf, at + 0xC0, peak_private)
    for i, (tid, t_kernel, t_user, t_created, switches, state, wait) in enumerate(threads):
        t = at + 0x100 + i * 0x50
        struct.pack_into("<q", buf, t + 0x00, t_kernel)
        struct.pack_into("<q", buf, t + 0x08, t_user)
        struct.pack_into("<q", buf, t + 0x10, t_created)
        struct.pack_into("<Q", buf, t + 0x28, pid)
        struct.pack_into("<Q", buf, t + 0x30, tid)
        struct.pack_into("<I", buf, t + 0x40, switches)
        struct.pack_into("<I", buf, t + 0x44, state)
        struct.pack_into("<I", buf, t + 0x48, wait)


def snapshot(procs):
    """{pid: process} as parse() returns it, written short: pid -> (name, parent, created, cpu, cycles, private,
    {tid: (cpu, switches)})."""
    out = {}
    for pid, (name, parent, created, cpu, cycles, private, threads) in procs.items():
        out[pid] = {"name": name, "parent": parent, "created": created, "cpu": cpu, "cycles": cycles,
                    "private": private, "peakPrivate": private, "peakWorkingSet": 0,
                    "threads": {tid: {"cpu": t_cpu, "switches": switches, "created": 0, "state": 5, "wait": 13}
                                for tid, (t_cpu, switches) in threads.items()}}
    return out


MS = 10_000  # 100 ns units per millisecond


class Snapshot(unittest.TestCase):
    def test_the_records_parse_at_their_documented_offsets(self):
        buf = bytearray(0x400)
        process(buf, 0, next_offset=0x180, pid=0, parent=0, name_at=0x3F0, name="", threads=[(0, 0, 0, 0, 7, 2, 0)])
        process(buf, 0x180, next_offset=0, pid=4242, parent=100, name_at=0x380, name="delia.exe",
                cycles=123_456_789, created=133_000_000_000_000_000, user=20 * MS, kernel=5 * MS,
                private=9 << 20, peak_private=12 << 20, working_set=30 << 20, peak_working_set=40 << 20,
                threads=[(11, 1 * MS, 2 * MS, 133_000_000_000_000_001, 1000, 5, 13),
                         (12, 0, 0, 133_000_000_000_000_002, 3, 5, 37)])
        procs = tool.parse(bytes(buf), BASE)
        self.assertEqual(sorted(procs), [0, 4242])
        delia = procs[4242]
        self.assertEqual(delia["name"], "delia.exe")
        self.assertEqual(delia["parent"], 100)
        self.assertEqual(delia["created"], 133_000_000_000_000_000)
        self.assertEqual(delia["cpu"], 25 * MS)
        self.assertEqual(delia["cycles"], 123_456_789)
        self.assertEqual(delia["private"], 9 << 20)
        self.assertEqual(delia["peakPrivate"], 12 << 20)
        self.assertEqual(delia["peakWorkingSet"], 40 << 20)
        self.assertEqual(delia["threads"][11], {"cpu": 3 * MS, "switches": 1000, "created": 133_000_000_000_000_001,
                                                "state": 5, "wait": 13})
        self.assertEqual(delia["threads"][12]["wait"], 37)
        self.assertEqual(procs[0]["name"], "")  # the idle process has no image name

    def test_a_record_running_past_the_buffer_is_an_error(self):
        buf = bytearray(0x150)
        process(buf, 0, next_offset=0, pid=8, parent=0, name_at=0x140, name="", threads=[])
        struct.pack_into("<I", buf, 0x04, 3)  # three threads claimed, room for none
        with self.assertRaises(ValueError):
            tool.parse(bytes(buf), BASE)

    def test_the_tree_holds_children_and_grandchildren_but_not_a_reused_parent_id(self):
        procs = snapshot({
            10: ("delia.exe", 1, 500, 0, 0, 0, {}),
            20: ("msedgewebview2.exe", 10, 600, 0, 0, 0, {}),
            30: ("msedgewebview2.exe", 20, 700, 0, 0, 0, {}),
            40: ("old.exe", 10, 400, 0, 0, 0, {}),  # started before delia.exe: its parent id was another process's
            50: ("other.exe", 1, 800, 0, 0, 0, {}),
        })
        self.assertEqual(tool.tree(procs, 10), {10, 20, 30})
        self.assertEqual(tool.tree(procs, 99), set())


class Tracking(unittest.TestCase):
    def three_snapshots(self):
        s0 = snapshot({
            10: ("delia.exe", 1, 500, 100 * MS, 1_000, 8 << 20, {1: (10 * MS, 50), 2: (0, 7), 4: (0, 1)}),
            70: ("busy.exe", 1, 100, 0, 0, 0, {}),
        })
        s1 = snapshot({
            10: ("delia.exe", 1, 500, 100 * MS, 1_500, 9 << 20, {1: (10 * MS, 52), 2: (0, 7), 3: (0, 2), 4: (0, 1)}),
            70: ("busy.exe", 1, 100, 300 * MS, 0, 0, {}),
        })
        s2 = snapshot({
            10: ("delia.exe", 1, 500, 116 * MS, 4_000, 8 << 20, {1: (26 * MS, 55), 2: (0, 7), 3: (0, 2)}),
            20: ("msedgewebview2.exe", 10, 600, 31 * MS, 900, 50 << 20, {9: (31 * MS, 40)}),
            70: ("busy.exe", 1, 100, 900 * MS, 0, 0, {}),
        })
        return s0, s1, s2

    def test_each_thread_counts_its_context_switches_and_the_samples_it_woke_in(self):
        tracker = tool.Tracker(10)
        for t, snap in zip((0.0, 1.0, 2.0), self.three_snapshots()):
            tracker.add(t, snap)
        result = tracker.result()
        rows = {(row["pid"], row["tid"]): row for row in result["threads"]}
        self.assertEqual(rows[10, 1]["contextSwitches"], 5)
        self.assertEqual(rows[10, 1]["wokeInSamples"], 2)
        self.assertEqual(rows[10, 1]["cpuMs"], 16.0)
        self.assertEqual(rows[10, 2]["contextSwitches"], 0)
        self.assertEqual(rows[10, 2]["wokeInSamples"], 0)
        self.assertTrue(rows[10, 3]["new"])  # first seen after the first sample: all of it counts
        self.assertEqual(rows[10, 3]["contextSwitches"], 2)
        self.assertTrue(rows[10, 4]["exited"])
        self.assertTrue(rows[20, 9]["new"])
        self.assertEqual(rows[20, 9]["image"], "msedgewebview2.exe")
        self.assertEqual(result["seconds"], 2.0)
        self.assertEqual(result["samples"], 3)

    def test_the_process_totals_cover_the_tree_and_name_the_other_work(self):
        tracker = tool.Tracker(10)
        for t, snap in zip((0.0, 30.0, 60.0), self.three_snapshots()):
            tracker.add(t, snap)
        result = tracker.result()
        procs = {p["pid"]: p for p in result["processes"]}
        self.assertEqual(procs[10]["cpuMs"], 16.0)
        self.assertEqual(procs[10]["cycles"], 3_000)
        self.assertEqual(procs[20]["cpuMs"], 31.0)  # a child that started during the interval counts whole
        self.assertEqual(procs[20]["cycles"], 900)
        self.assertEqual(result["metrics"], {
            "cpuMsPerMinute": 47.0,
            "cyclesPerMinute": 3_900,
            "contextSwitchesPerMinute": 5 + 2 + 40,
            "maxPrivateBytes": (8 << 20) + (50 << 20),
        })
        self.assertEqual(result["otherWork"], [{"image": "busy.exe", "pid": 70, "cpuMs": 900.0}])

    def test_a_run_from_the_launch_counts_from_zero(self):
        tracker = tool.Tracker(10, from_launch=True)
        s0, s1, s2 = self.three_snapshots()
        tracker.add(0.0, s0)
        tracker.add(1.0, s2)
        result = tracker.result()
        procs = {p["pid"]: p for p in result["processes"]}
        self.assertEqual(procs[10]["cpuMs"], 116.0)
        self.assertEqual(procs[10]["cycles"], 4_000)
        rows = {(row["pid"], row["tid"]): row for row in result["threads"]}
        self.assertEqual(rows[10, 1]["contextSwitches"], 55)

    def test_a_thread_that_exited_counts_the_switches_it_made_after_its_last_snapshot(self):
        # A thread pool's worker wakes to exit and is gone by the next snapshot: only its handle still has its counts.
        final = {4: {"cpu": 16 * MS, "switches": 3}}
        tracker = tool.Tracker(10, final=lambda row: final.get(row["tid"]))
        for t, snap in zip((0.0, 1.0, 2.0), self.three_snapshots()):
            tracker.add(t, snap)
        rows = {(row["pid"], row["tid"]): row for row in tracker.result()["threads"]}
        self.assertTrue(rows[10, 4]["exited"])
        self.assertEqual(rows[10, 4]["contextSwitches"], 2)
        self.assertEqual(rows[10, 4]["wokeInSamples"], 1)
        self.assertEqual(rows[10, 4]["cpuMs"], 16.0)
        self.assertEqual(rows[10, 1]["contextSwitches"], 5)  # a thread still there keeps its snapshot's counts

    def test_a_child_that_exited_counts_the_work_it_did_after_its_last_snapshot(self):
        # A WebView2 process works as it shuts down and is gone by the next snapshot: only its handle has its totals.
        s0 = snapshot({10: ("delia.exe", 1, 500, 100 * MS, 1_000, 8 << 20, {1: (10 * MS, 50)}),
                       20: ("msedgewebview2.exe", 10, 600, 31 * MS, 900, 50 << 20, {9: (31 * MS, 40)})})
        s1 = snapshot({10: ("delia.exe", 1, 500, 100 * MS, 1_000, 8 << 20, {1: (10 * MS, 50)})})
        final = {(20, 600): {"cpu": 131 * MS, "cycles": 5_900}}
        tracker = tool.Tracker(10, final_process=lambda row: final.get((row["pid"], row["last"]["created"])))
        tracker.add(0.0, s0)
        tracker.add(60.0, s1)
        result = tracker.result()
        procs = {p["pid"]: p for p in result["processes"]}
        self.assertTrue(procs[20]["exited"])
        self.assertEqual(procs[20]["cpuMs"], 100.0)
        self.assertEqual(procs[20]["cycles"], 5_000)
        self.assertEqual(result["metrics"]["cpuMsPerMinute"], 100.0)
        self.assertEqual(result["metrics"]["cyclesPerMinute"], 5_000)
        self.assertEqual(procs[10]["cpuMs"], 0.0)  # a process still there keeps its snapshot's counts

    def test_the_root_gone_is_an_error(self):
        tracker = tool.Tracker(10)
        tracker.add(0.0, self.three_snapshots()[0])
        with self.assertRaises(ValueError):
            tracker.add(1.0, snapshot({70: ("busy.exe", 1, 100, 0, 0, 0, {})}))


def emi_metadata(names):
    """EMI_METADATA_V2: OEM and model as 16 WCHARs each, revision, channel count, then each EMI_CHANNEL_V2: its unit,
    its name's size in bytes and the name, padded with NULs to that size."""
    out = "Microsoft".encode("utf-16-le").ljust(32, b"\0") + "PPM".encode("utf-16-le").ljust(32, b"\0")
    out += struct.pack("<HH", 1, len(names))
    for name in names:
        out += struct.pack("<IH", 0, 100) + name.encode("utf-16-le").ljust(100, b"\0")
    return out


class EnergyMeter(unittest.TestCase):
    def test_the_channel_names_come_from_variable_length_records(self):
        self.assertEqual(tool.emi_channels(emi_metadata(["RAPL_Package0_PKG", "RAPL_Package0_PP0"])),
                         ["RAPL_Package0_PKG", "RAPL_Package0_PP0"])

    def test_metadata_shorter_than_its_channels_is_an_error(self):
        with self.assertRaises(ValueError):
            tool.emi_channels(emi_metadata(["RAPL_Package0_PKG", "RAPL_Package0_PP0"])[:-10])

    def test_joules_are_the_picowatt_hours_between_two_readings(self):
        before = struct.pack("<QQQQ", 1_000_000_000_000, 5, 2_000_000_000, 5)
        after = struct.pack("<QQQQ", 1_000_000_000_000 + 1_000_000_000, 6, 2_000_000_000 + 500_000, 6)
        self.assertEqual(tool.emi_joules(["PKG", "PP0"], before, after), {"PKG": 3.6, "PP0": 0.0018})


def result(label, **metrics):
    return {"schema": 1, "label": label, "metrics": metrics}


class Compare(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name)

    def write(self, name, body):
        path = self.root / name
        path.write_text(json.dumps(body), encoding="utf-8")
        return str(path)

    def test_the_medians_pass_up_to_the_limit_and_fail_beyond_it(self):
        base = [result("quiet", cpuMsPerMinute=v, maxPrivateBytes=100) for v in (9.0, 10.0, 50.0)]
        level = [result("quiet", cpuMsPerMinute=v, maxPrivateBytes=120) for v in (12.0, 1.0, 99.0)]
        lines, errors = tool.compare(base, level, 0.2)
        self.assertEqual(errors, [])
        self.assertEqual(len(lines), 2)
        worse = [result("quiet", cpuMsPerMinute=12.5, maxPrivateBytes=100)]
        lines, errors = tool.compare(base, worse, 0.2)
        self.assertEqual(len(errors), 1)
        self.assertIn("cpuMsPerMinute", errors[0])
        self.assertIn("25 %", errors[0])

    def test_a_baseline_of_zero_fails_on_any_increase_and_passes_at_zero(self):
        base = [result("quiet", cpuMsPerMinute=0.0)]
        self.assertEqual(tool.compare(base, [result("quiet", cpuMsPerMinute=0.0)], 0.2)[1], [])
        self.assertEqual(len(tool.compare(base, [result("quiet", cpuMsPerMinute=1.6)], 0.2)[1]), 1)

    def test_results_of_another_label_or_without_a_metric_are_refused(self):
        base = [result("quiet", cpuMsPerMinute=1.0)]
        self.assertTrue(tool.compare(base, [result("recording", cpuMsPerMinute=1.0)], 0.2)[1])
        self.assertTrue(tool.compare(base, [result("quiet")], 0.2)[1])

    def test_the_command_exits_1_when_a_metric_is_worse(self):
        base = self.write("base.json", result("quiet", cpuMsPerMinute=10.0))
        fine = self.write("fine.json", result("quiet", cpuMsPerMinute=11.0))
        worse = self.write("worse.json", result("quiet", cpuMsPerMinute=13.0))
        with redirect_stdout(io.StringIO()), redirect_stderr(io.StringIO()):
            self.assertEqual(tool.main(["compare", "--baseline", base, "--runs", fine]), 0)
            self.assertEqual(tool.main(["compare", "--baseline", base, "--runs", fine, worse, worse]), 1)
            self.assertEqual(tool.main(["compare", "--baseline", base, "--runs", str(self.root / "missing.json")]), 1)

    def test_the_wall_time_runs_from_the_launch_to_a_ready_saved_after_it(self):
        created = (1_800_000_000 + 11_644_473_600) * 10_000_000  # FILETIME of Unix time 1,800,000,000
        self.assertEqual(tool.wall_seconds(1_800_000_028.5, created), 28.5)
        for ready in (1_800_000_000, 1_799_999_000):  # saved at or before the launch: another run's note
            with self.assertRaises(SystemExit):
                tool.wall_seconds(ready, created)

    def test_measure_never_replaces_a_result(self):
        existing = self.write("quiet.json", result("quiet"))
        err = io.StringIO()
        with redirect_stderr(err):
            self.assertEqual(tool.main(["measure", "--pid", "1", "--label", "quiet", "--output", existing]), 1)
        self.assertIn("exists", err.getvalue())


class Settings(unittest.TestCase):
    def test_the_settings_come_from_speech_json(self):
        settings = tool.settings(ROOT)
        self.assertEqual(settings["quietSeconds"], 600)
        self.assertEqual(settings["worseLimit"], 0.2)
        self.assertGreater(settings["sampleIntervalSeconds"], 0)


if __name__ == "__main__":
    unittest.main()
