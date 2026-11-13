#!/usr/bin/env python3
"""Energy and idle measurement of a running delia.exe and the processes it started (its WebView2), on Windows, in a
normal user session: CPU time, processor cycles, context switches per thread and memory, from the system's process
snapshot, plus the machine's package energy from the Energy Meter Interface where Windows offers it.
`compare` applies the 20 % rule to stored results. See docs/platforms/windows.md.

  python tools/windows-energy.py measure --pid <pid> --label <name> --output <json> [--seconds <s>]
      [--until-ready <note.json>]
  python tools/windows-energy.py compare --baseline <json>... --runs <json>...
"""
import argparse
import datetime
import hashlib
import json
import math
import os
from pathlib import Path
import statistics
import struct
import subprocess
import sys
import time

ROOT = Path(__file__).resolve().parents[1]

# SYSTEM_PROCESS_INFORMATION and SYSTEM_THREAD_INFORMATION as the x64 SDK lays them out: (offset, struct format).
PROCESS_SIZE = 0x100
THREAD_SIZE = 0x50
PROCESS = {"next": (0x00, "I"), "threads": (0x04, "I"), "cycles": (0x18, "Q"), "created": (0x20, "q"),
           "user": (0x28, "q"), "kernel": (0x30, "q"), "nameBytes": (0x38, "H"), "nameAt": (0x40, "Q"),
           "pid": (0x50, "Q"), "parent": (0x58, "Q"), "peakWorkingSet": (0x88, "Q"), "private": (0xB8, "Q"),
           "peakPrivate": (0xC0, "Q")}
THREAD = {"kernel": (0x00, "q"), "user": (0x08, "q"), "created": (0x10, "q"), "tid": (0x30, "Q"),
          "switches": (0x40, "I"), "state": (0x44, "I"), "wait": (0x48, "I")}
STATES = ["initialized", "ready", "running", "standby", "terminated", "waiting", "transition", "deferredReady",
          "gateWait", "waitingForProcessInSwap"]
# KWAIT_REASON. Rust's park, Mutex and Condvar wait as WrAlertByThreadId; GetMessage as WrUserRequest; Sleep as
# DelayExecution; WaitForSingleObject as UserRequest; a thread pool's queue as WrQueue.
WAITS = ["Executive", "FreePage", "PageIn", "PoolAllocation", "DelayExecution", "Suspended", "UserRequest",
         "WrExecutive", "WrFreePage", "WrPageIn", "WrPoolAllocation", "WrDelayExecution", "WrSuspended",
         "WrUserRequest", "WrSpare0", "WrQueue", "WrLpcReceive", "WrLpcReply", "WrVirtualMemory", "WrPageOut",
         "WrRendezvous", "WrKeyedEvent", "WrTerminated", "WrProcessInSwap", "WrCpuRateControl", "WrCalloutStack",
         "WrKernel", "WrResource", "WrPushLock", "WrMutex", "WrQuantumEnd", "WrDispatchInt", "WrPreempted",
         "WrYieldExecution", "WrFastMutex", "WrGuardedMutex", "WrRundown", "WrAlertByThreadId", "WrDeferredPreempt",
         "WrPhysicalFault", "WrIoRing", "WrMdlCache", "WrRcu"]
OTHER_WORK = 5  # the busiest processes outside the tree that the result names


def _fields(buf, at, layout):
    return {key: struct.unpack_from("<" + fmt, buf, at + offset)[0] for key, (offset, fmt) in layout.items()}


def parse(buf, base):
    """{pid: process} from a SystemProcessInformation buffer that sat at address `base`; times in 100 ns units."""
    procs = {}
    at = 0
    while True:
        if at + PROCESS_SIZE > len(buf):
            raise ValueError(f"a process record at {at} runs past the {len(buf)}-byte snapshot")
        rec = _fields(buf, at, PROCESS)
        if at + PROCESS_SIZE + rec["threads"] * THREAD_SIZE > len(buf):
            raise ValueError(f"the threads of process {rec['pid']} run past the snapshot")
        name = ""
        if rec["nameAt"]:
            start = rec["nameAt"] - base
            if not 0 <= start <= len(buf) - rec["nameBytes"]:
                raise ValueError(f"the image name of process {rec['pid']} points outside the snapshot")
            name = buf[start:start + rec["nameBytes"]].decode("utf-16-le")
        threads = {}
        for i in range(rec["threads"]):
            t = _fields(buf, at + PROCESS_SIZE + i * THREAD_SIZE, THREAD)
            threads[t["tid"]] = {"cpu": t["kernel"] + t["user"], "switches": t["switches"], "created": t["created"],
                                 "state": t["state"], "wait": t["wait"]}
        procs[rec["pid"]] = {"name": name, "parent": rec["parent"], "created": rec["created"],
                             "cpu": rec["kernel"] + rec["user"], "cycles": rec["cycles"], "private": rec["private"],
                             "peakPrivate": rec["peakPrivate"], "peakWorkingSet": rec["peakWorkingSet"],
                             "threads": threads}
        if rec["next"] == 0:
            return procs
        at += rec["next"]


def tree(procs, root):
    """The pids of `root` and every process it started, transitively. A child must start after its parent, since a
    parent id can name a process that has exited and whose id was reused."""
    if root not in procs:
        return set()
    members = {root}
    grew = True
    while grew:
        grew = False
        for pid, p in procs.items():
            parent = procs.get(p["parent"])
            if pid not in members and p["parent"] in members and parent and p["created"] >= parent["created"]:
                members.add(pid)
                grew = True
    return members


def _ms(units):
    return units / 10_000


def _name(names, index):
    return names[index] if 0 <= index < len(names) else str(index)


class Tracker:
    """Deltas of the process tree rooted at `root` over successive snapshots: per process, per thread, and how many
    sample intervals each thread woke in. A process or thread first seen after the first snapshot counts from zero;
    with `from_launch` everything does, so a run is measured from the process's start. `describe(pid, tid)` adds what
    it returns to a thread's row, once, when the thread is first seen. A thread wakes to exit and is gone from the
    next snapshot, so `final(row)` gives an exited thread's last `cpu` and `switches`, or None. A process too:
    `describe_process(pid)` adds to its row when it is first seen, and `final_process(row)` gives an exited
    process's last `cpu` and `cycles`, or None."""

    def __init__(self, root, from_launch=False, describe=lambda pid, tid: {}, final=lambda row: None,
                 describe_process=lambda pid: {}, final_process=lambda row: None):
        self.root, self.from_launch, self.describe, self.final = root, from_launch, describe, final
        self.describe_process, self.final_process = describe_process, final_process
        self.times = []
        self.procs = {}    # (pid, created) -> row state
        self.threads = {}  # (pid, tid, created) -> row state
        self.max_private = 0
        self.others = {}   # (pid, created) -> [name, first cpu, last cpu]

    def add(self, t, procs):
        if self.root not in procs:
            raise ValueError(f"process {self.root} is gone")
        first = not self.times
        zero = self.from_launch or not first
        sample = len(self.times)
        self.times.append(t)
        members = tree(procs, self.root)
        self.max_private = max(self.max_private, sum(procs[pid]["private"] for pid in members))
        for pid, p in procs.items():
            key = (pid, p["created"])
            if pid in members:
                row = self.procs.get(key)
                if row is None:
                    row = self.procs[key] = {"pid": pid, "image": p["name"], "new": not first,
                                             "base": (0, 0) if zero else (p["cpu"], p["cycles"]),
                                             **self.describe_process(pid)}
                row.update(last=p, sample=sample)
                for tid, th in p["threads"].items():
                    t_row = self.threads.get((pid, tid, th["created"]))
                    if t_row is None:
                        t_row = self.threads[pid, tid, th["created"]] = {
                            "pid": pid, "image": p["name"], "tid": tid, "new": not first,
                            "base": (0, 0) if zero else (th["cpu"], th["switches"]),
                            "previous": 0 if zero else th["switches"], "woke": 0, **self.describe(pid, tid)}
                    if th["switches"] > t_row["previous"]:
                        t_row["woke"] += 1
                    t_row.update(previous=th["switches"], last=th, sample=sample)
            elif pid:  # pid 0 is the idle process, whose time is the processors' idle time
                other = self.others.setdefault(key, [p["name"], p["cpu"] if first else 0, 0])
                other[2] = p["cpu"]

    def result(self):
        """The rows and totals; `metrics` are what `compare` holds to the 20 % rule, every one worse when higher:
        per minute over an interval, whole from the launch."""
        seconds = self.times[-1] - self.times[0]
        last = len(self.times) - 1
        processes = []
        for row in self.procs.values():
            p = row["last"]
            gone = self.final_process(row) if row["sample"] < last else None
            if gone:
                p = {**p, **gone}
            processes.append({"pid": row["pid"], "image": row["image"], "new": row["new"],
                              "exited": row["sample"] < last, "cpuMs": _ms(p["cpu"] - row["base"][0]),
                              "cycles": p["cycles"] - row["base"][1], "privateBytes": p["private"],
                              "peakPrivateBytes": p["peakPrivate"], "peakWorkingSetBytes": p["peakWorkingSet"]})
        threads = []
        for row in self.threads.values():
            th, woke = row["last"], row["woke"]
            gone = self.final(row) if row["sample"] < last else None
            if gone:
                woke += gone["switches"] > row["previous"]
                th = {**th, **gone}
            extra = {k: v for k, v in row.items()
                     if k not in ("pid", "image", "tid", "new", "base", "previous", "woke", "last", "sample")}
            threads.append({"pid": row["pid"], "image": row["image"], "tid": row["tid"], **extra,
                            "contextSwitches": th["switches"] - row["base"][1], "wokeInSamples": woke,
                            "cpuMs": _ms(th["cpu"] - row["base"][0]), "state": _name(STATES, th["state"]),
                            "waitReason": _name(WAITS, th["wait"]), "new": row["new"], "exited": row["sample"] < last})
        threads.sort(key=lambda r: (-r["contextSwitches"], r["pid"], r["tid"]))
        cpu = sum(p["cpuMs"] for p in processes)
        cycles = sum(p["cycles"] for p in processes)
        switches = sum(t["contextSwitches"] for t in threads)
        if self.from_launch:
            metrics = {"cpuMs": cpu, "cycles": cycles, "contextSwitches": switches,
                       "maxPrivateBytes": self.max_private}
        else:
            if seconds <= 0:
                raise ValueError("an interval needs two snapshots at different times")
            per_minute = 60 / seconds
            metrics = {"cpuMsPerMinute": cpu * per_minute, "cyclesPerMinute": cycles * per_minute,
                       "contextSwitchesPerMinute": switches * per_minute, "maxPrivateBytes": self.max_private}
        busy = sorted(({"image": name, "pid": key[0], "cpuMs": _ms(end - begin)}
                       for key, (name, begin, end) in self.others.items() if end > begin),
                      key=lambda r: -r["cpuMs"])[:OTHER_WORK]
        return {"seconds": seconds, "samples": len(self.times), "metrics": metrics, "processes": processes,
                "threads": threads, "otherWork": busy}


def emi_channels(metadata):
    """The channel names of an EMI_METADATA_V2: OEM and model (16 WCHARs each), revision and channel count, then each
    EMI_CHANNEL_V2, its unit, its name's size in bytes and the name."""
    if len(metadata) < 68:
        raise ValueError("the energy meter's metadata is shorter than its header")
    count = struct.unpack_from("<H", metadata, 66)[0]
    names = []
    at = 68
    for _ in range(count):
        if at + 6 > len(metadata):
            raise ValueError("the energy meter's metadata ends inside a channel")
        size = struct.unpack_from("<H", metadata, at + 4)[0]
        if at + 6 + size > len(metadata):
            raise ValueError("the energy meter's metadata ends inside a channel name")
        names.append(metadata[at + 6:at + 6 + size].decode("utf-16-le").split("\0")[0])
        at += 6 + size
    return names


def emi_joules(names, before, after):
    """{channel: joules} between two EMI_MEASUREMENT_DATA_V2 readings: per channel the absolute energy in picowatt
    hours, then its time. One picowatt hour is 3.6e-9 J."""
    return {name: (struct.unpack_from("<Q", after, 16 * i)[0] - struct.unpack_from("<Q", before, 16 * i)[0]) * 36 / 1e10
            for i, name in enumerate(names)}


def compare(baseline, runs, limit):
    """(lines, error lines): each metric's median over the runs against its median over the baseline's results. A
    median more than `limit` above the baseline's is an error; over a baseline of zero, any increase is one."""
    labels = sorted({str(r.get("label")) for r in baseline + runs})
    if len(labels) != 1:
        return [], [f"the results measure different things: {', '.join(labels)}"]
    lines, errors = [], []
    for key in sorted(baseline[0].get("metrics", {})):
        try:
            then = statistics.median(r["metrics"][key] for r in baseline)
            now = statistics.median(r["metrics"][key] for r in runs)
        except KeyError:
            errors.append(f"{key}: a result has no such metric")
            continue
        change = f"{(now - then) / then * 100:+.0f} %" if then else ("0 %" if now == then else "up from 0")
        lines.append(f"{key}: baseline {then:g}, now {now:g} ({change})")
        if now > then * (1 + limit):
            worse = f"{(now - then) / then * 100:.0f} %" if then else "more than any share"
            errors.append(f"{key}: {now:g} is {worse} worse than the baseline's {then:g}, beyond the {limit * 100:g} % "
                          "limit; record the reason with the new baseline")
    return lines, errors


def settings(root):
    """The measurement settings from `energy` in shared/config/speech.json."""
    energy = json.loads((Path(root) / "shared/config/speech.json").read_text(encoding="utf-8"))["energy"]
    found = {key: energy[key] for key in ("sampleIntervalSeconds", "quietSeconds", "worseLimit")}
    if any(type(v) not in (int, float) or not math.isfinite(v) or v <= 0 for v in found.values()):
        raise ValueError("energy settings must be finite positive numbers")
    return found


class Win32:
    """The calls a normal user session may make: the process snapshot, thread names, start addresses and cycle
    counts of the user's own processes, the power source, and the Energy Meter Interface's devices."""

    def __init__(self):
        import ctypes
        from ctypes import wintypes
        self.c, self.w = ctypes, wintypes
        self.ntdll = ctypes.WinDLL("ntdll")
        self.k32 = ctypes.WinDLL("kernel32", use_last_error=True)
        self.setupapi = ctypes.WinDLL("setupapi", use_last_error=True)
        H, DW, BOOL = wintypes.HANDLE, wintypes.DWORD, wintypes.BOOL
        self.ntdll.NtQuerySystemInformation.restype = ctypes.c_int32
        self.ntdll.NtQuerySystemInformation.argtypes = [ctypes.c_uint32, ctypes.c_void_p, ctypes.c_uint32,
                                                        ctypes.POINTER(ctypes.c_uint32)]
        self.ntdll.NtQueryInformationThread.restype = ctypes.c_int32
        self.ntdll.NtQueryInformationThread.argtypes = [H, ctypes.c_uint32, ctypes.c_void_p, ctypes.c_uint32,
                                                        ctypes.c_void_p]
        k = self.k32
        k.OpenThread.restype = H
        k.OpenThread.argtypes = [DW, BOOL, DW]
        k.OpenProcess.restype = H
        k.OpenProcess.argtypes = [DW, BOOL, DW]
        k.CloseHandle.argtypes = [H]
        k.GetThreadDescription.restype = ctypes.c_int32
        k.GetThreadDescription.argtypes = [H, ctypes.POINTER(ctypes.c_wchar_p)]
        k.LocalFree.argtypes = [ctypes.c_void_p]
        k.QueryThreadCycleTime.argtypes = [H, ctypes.POINTER(ctypes.c_uint64)]
        k.QueryProcessCycleTime.argtypes = [H, ctypes.POINTER(ctypes.c_uint64)]
        k.GetProcessTimes.argtypes = [H] + [ctypes.POINTER(ctypes.c_uint64)] * 4
        k.K32EnumProcessModulesEx.argtypes = [H, ctypes.c_void_p, DW, ctypes.POINTER(DW), DW]
        k.K32GetModuleBaseNameW.argtypes = [H, ctypes.c_void_p, wintypes.LPWSTR, DW]
        k.K32GetModuleInformation.argtypes = [H, ctypes.c_void_p, ctypes.c_void_p, DW]
        k.QueryFullProcessImageNameW.argtypes = [H, DW, wintypes.LPWSTR, ctypes.POINTER(DW)]
        k.CreateFileW.restype = H
        k.CreateFileW.argtypes = [wintypes.LPCWSTR, DW, DW, ctypes.c_void_p, DW, DW, H]
        k.DeviceIoControl.argtypes = [H, DW, ctypes.c_void_p, DW, ctypes.c_void_p, DW, ctypes.POINTER(DW),
                                      ctypes.c_void_p]
        s = self.setupapi
        s.SetupDiGetClassDevsW.restype = H
        s.SetupDiGetClassDevsW.argtypes = [ctypes.c_void_p, wintypes.LPCWSTR, wintypes.HWND, DW]
        s.SetupDiEnumDeviceInterfaces.argtypes = [H, ctypes.c_void_p, ctypes.c_void_p, DW, ctypes.c_void_p]
        s.SetupDiGetDeviceInterfaceDetailW.argtypes = [H, ctypes.c_void_p, ctypes.c_void_p, DW, ctypes.POINTER(DW),
                                                       ctypes.c_void_p]
        s.SetupDiDestroyDeviceInfoList.argtypes = [H]
        self.modules = {}  # pid -> [(base, size, name)]
        self.handles = []

    def snapshot(self):
        size = 1 << 20
        while True:
            buf = self.c.create_string_buffer(size)
            needed = self.c.c_uint32()
            status = self.ntdll.NtQuerySystemInformation(5, buf, size, self.c.byref(needed))
            if status == -0x3FFFFFFC:  # STATUS_INFO_LENGTH_MISMATCH: processes started since the size was asked
                size = max(size * 2, needed.value + (1 << 16))
                continue
            if status:
                raise OSError(f"NtQuerySystemInformation failed with NTSTATUS {status & 0xFFFFFFFF:#010x}")
            return parse(buf.raw[:needed.value], self.c.addressof(buf))

    def _module_at(self, pid, address):
        for attempt in range(2):
            for base, size, name in self.modules.get(pid, []):
                if base <= address < base + size:
                    return f"{name}+{address - base:#x}"
            if attempt == 0:
                self.modules[pid] = self._modules(pid)
        return f"{address:#x}"

    def _modules(self, pid):
        c, w = self.c, self.w
        process = self.k32.OpenProcess(0x0410, False, pid)  # PROCESS_QUERY_INFORMATION | PROCESS_VM_READ
        if not process:
            return []
        try:
            handles = (c.c_void_p * 2048)()
            needed = w.DWORD()
            if not self.k32.K32EnumProcessModulesEx(process, handles, c.sizeof(handles), c.byref(needed), 3):
                return []
            found = []
            for module in handles[:min(needed.value // c.sizeof(c.c_void_p), len(handles))]:
                info = (c.c_void_p * 3)()  # MODULEINFO: base, size (a DWORD, padded), entry point
                name = c.create_unicode_buffer(260)
                if self.k32.K32GetModuleInformation(process, module, info, c.sizeof(info)) and \
                        self.k32.K32GetModuleBaseNameW(process, module, name, 260):
                    found.append((info[0] or 0, (info[1] or 0) & 0xFFFFFFFF, name.value))
            return found
        finally:
            self.k32.CloseHandle(process)

    def describe(self, pid, tid):
        """A thread's name (SetThreadDescription's), the module its start address is in, and a handle kept open
        for its cycle count at the end."""
        c = self.c
        handle = self.k32.OpenThread(0x0840, False, tid)  # THREAD_QUERY_INFORMATION | THREAD_QUERY_LIMITED_INFORMATION
        if not handle:
            return {"name": None, "start": None}
        self.handles.append(handle)
        name = c.c_wchar_p()
        text = None
        if self.k32.GetThreadDescription(handle, c.byref(name)) >= 0:
            text = name.value
            self.k32.LocalFree(c.cast(name, c.c_void_p))
        start = c.c_uint64()
        located = None
        if self.ntdll.NtQueryInformationThread(handle, 9, c.byref(start), 8, None) == 0:  # Win32StartAddress
            located = self._module_at(pid, start.value)
        return {"name": text or None, "start": located, "handle": handle, "cyclesAtStart": self.cycles(handle)}

    def final(self, row):
        """An exited thread's last counts, through the handle `describe` kept: ThreadSystemThreadInformation."""
        if not row.get("handle"):
            return None
        record = self.c.create_string_buffer(THREAD_SIZE)
        if self.ntdll.NtQueryInformationThread(row["handle"], 40, record, THREAD_SIZE, None):
            return None
        t = _fields(record.raw, 0, THREAD)
        return {"cpu": t["kernel"] + t["user"], "switches": t["switches"]}

    def describe_process(self, pid):
        """A handle kept open for a process's last counts, should it exit during the measurement."""
        handle = self.k32.OpenProcess(0x1000, False, pid)  # PROCESS_QUERY_LIMITED_INFORMATION
        if not handle:
            return {}
        self.handles.append(handle)
        return {"handle": handle}

    def final_process(self, row):
        """An exited process's last CPU time and cycles, through the handle `describe_process` kept, if that handle
        names the process the row is (its creation time)."""
        if not row.get("handle"):
            return None
        c = self.c
        created, exited, kernel, user, cycles = (c.c_uint64() for _ in range(5))
        if not self.k32.GetProcessTimes(row["handle"], *(c.byref(v) for v in (created, exited, kernel, user))) or                 created.value != row["last"]["created"] or                 not self.k32.QueryProcessCycleTime(row["handle"], c.byref(cycles)):
            return None
        return {"cpu": kernel.value + user.value, "cycles": cycles.value}

    def cycles(self, handle):
        count = self.c.c_uint64()
        return count.value if self.k32.QueryThreadCycleTime(handle, self.c.byref(count)) else None

    def image(self, pid):
        process = self.k32.OpenProcess(0x1000, False, pid)  # PROCESS_QUERY_LIMITED_INFORMATION
        if not process:
            return None
        try:
            path = self.c.create_unicode_buffer(32768)
            size = self.w.DWORD(32768)
            return path.value if self.k32.QueryFullProcessImageNameW(process, 0, path, self.c.byref(size)) else None
        finally:
            self.k32.CloseHandle(process)

    def ac_power(self):
        status = (self.c.c_ubyte * 12)()  # SYSTEM_POWER_STATUS; ACLineStatus is its first byte
        if not self.k32.GetSystemPowerStatus(status) or status[0] == 255:
            return None
        return status[0] == 1

    def meters(self):
        """[(handle, channel names)] of every Energy Meter Interface device that opens and speaks version 2."""
        c, w = self.c, self.w
        guid = (c.c_ubyte * 16)(*bytes.fromhex("4483bd45d67ecf49a440c276c933b053"))  # GUID_DEVICE_ENERGY_METER
        devices = self.setupapi.SetupDiGetClassDevsW(guid, None, None, 0x12)  # DIGCF_PRESENT | DIGCF_DEVICEINTERFACE
        if devices in (None, w.HANDLE(-1).value):
            raise OSError("no energy meter device list")
        found = []
        try:
            for index in range(64):
                data = (c.c_ubyte * 32)()  # SP_DEVICE_INTERFACE_DATA
                struct.pack_into("<I", data, 0, 32)
                if not self.setupapi.SetupDiEnumDeviceInterfaces(devices, None, guid, index, data):
                    break
                needed = w.DWORD()
                self.setupapi.SetupDiGetDeviceInterfaceDetailW(devices, data, None, 0, c.byref(needed), None)
                detail = c.create_string_buffer(needed.value)
                struct.pack_into("<I", detail, 0, 8)  # cbSize of SP_DEVICE_INTERFACE_DETAIL_DATA_W on x64
                if not self.setupapi.SetupDiGetDeviceInterfaceDetailW(devices, data, detail, needed, None, None):
                    continue
                path = c.wstring_at(c.addressof(detail) + 4)
                handle = self.k32.CreateFileW(path, 0x80000000, 3, None, 3, 0, None)  # GENERIC_READ, OPEN_EXISTING
                if handle in (None, w.HANDLE(-1).value):
                    raise OSError(f"the energy meter does not open: Windows error {c.get_last_error()}")
                self.handles.append(handle)
                version = self._ioctl(handle, 0x224000, 2)
                if struct.unpack("<H", version)[0] != 2:
                    raise OSError(f"the energy meter speaks EMI version {struct.unpack('<H', version)[0]}, not 2")
                size = struct.unpack("<I", self._ioctl(handle, 0x224004, 4))[0]
                found.append((handle, emi_channels(self._ioctl(handle, 0x224008, size))))
        finally:
            self.setupapi.SetupDiDestroyDeviceInfoList(devices)
        if not found:
            raise OSError("this PC has no energy meter device")
        return found

    def _ioctl(self, handle, code, size):
        out = self.c.create_string_buffer(size)
        got = self.w.DWORD()
        if not self.k32.DeviceIoControl(handle, code, None, 0, out, size, self.c.byref(got), None):
            raise OSError(f"energy meter request {code:#x} failed: Windows error {self.c.get_last_error()}")
        return out.raw[:got.value]

    def read(self, meters):
        return [self._ioctl(handle, 0x22400C, 16 * len(names)) for handle, names in meters]

    def close(self):
        for handle in self.handles:
            self.k32.CloseHandle(handle)


def _git(*args):
    return subprocess.run(["git", "-C", str(ROOT), *args], capture_output=True, text=True, check=True).stdout.strip()


def _sha256(path):
    digest = hashlib.sha256()
    with open(path, "rb") as source:
        for block in iter(lambda: source.read(1 << 20), b""):
            digest.update(block)
    return digest.hexdigest()


def _note_status(path):
    try:
        return json.loads(Path(path).read_text(encoding="utf-8")).get("status")
    except (OSError, ValueError):  # not there yet, or replaced while read
        return None


def wall_seconds(ready, created):
    """Seconds from the process's launch, `created` as a FILETIME, to the note's ready save, `ready` in Unix time. A note
    saved ready at or before the launch is another run's: no measurement."""
    launched = created / 1e7 - 11_644_473_600
    if ready <= launched:
        raise SystemExit("the note was ready before this launch: not a measurement")
    return ready - launched


def measure(args):
    config = settings(ROOT)
    limit = args.seconds or config["quietSeconds"]
    step = config["sampleIntervalSeconds"]
    win = Win32()
    try:
        tracker = Tracker(args.pid, from_launch=bool(args.until_ready), describe=win.describe, final=win.final,
                          describe_process=win.describe_process, final_process=win.final_process)
        try:
            meters = win.meters()
            readings = win.read(meters)
            energy = None
        except OSError as e:
            meters, energy = [], {"error": str(e)}
        began = time.monotonic()
        ready = None
        while True:
            now = time.monotonic() - began
            procs = win.snapshot()
            tracker.add(now, procs)
            if args.until_ready:
                status = _note_status(args.until_ready)
                if status == "failed":
                    raise SystemExit("the note failed: not a measurement")
                if status == "ready":
                    ready = os.stat(args.until_ready).st_mtime
                    break
                if now >= limit:
                    raise SystemExit(f"the note was not ready within {limit} s")
            elif now >= limit:
                break
            time.sleep(max(0.0, began + (math.floor(now / step) + 1) * step - time.monotonic()))
        if meters:
            joules = {}
            for (handle, names), before, after in zip(meters, readings, win.read(meters)):
                joules.update(emi_joules(names, before, after))
            energy = {"seconds": now, "joules": joules}
        result = tracker.result()
        for row in result["threads"]:
            handle, at_start = row.pop("handle", None), row.pop("cyclesAtStart", None)
            end = win.cycles(handle) if handle else None
            row["cycles"] = None if end is None or at_start is None else \
                end - (0 if row["new"] or tracker.from_launch else at_start)
        root = procs[args.pid]
        exe = win.image(args.pid)
        if args.until_ready:
            result["metrics"].update(wallSeconds=wall_seconds(ready, root["created"]), peakPrivateBytes=root["peakPrivate"])
        body = {"schema": 1, "label": args.label, "pid": args.pid, "image": root["name"], "exe": exe,
                "exeSha256": _sha256(exe) if exe else None,
                "mode": "untilReady" if args.until_ready else "interval", **result,
                "machine": {"logicalProcessors": os.cpu_count(), "acPower": win.ac_power(), "energy": energy},
                "context": {"date": datetime.datetime.now(datetime.timezone.utc).isoformat(timespec="seconds"),
                            "toolCommit": _git("rev-parse", "HEAD"), "toolTreeClean": not _git("status", "--porcelain")}}
    finally:
        win.close()
    with open(args.output, "x", encoding="utf-8", newline="\n") as out:
        json.dump(body, out, indent=1)
        out.write("\n")
    m = body["metrics"]
    print(f"{args.label}: {body['seconds']:.1f} s, " + ", ".join(f"{k} {v:g}" for k, v in m.items()))
    for row in body["threads"]:
        if row["contextSwitches"]:
            print(f"  {row['image']} {row['tid']} {row['name'] or '-'} [{row['start'] or '?'}]: "
                  f"{row['contextSwitches']} switches in {row['wokeInSamples']} samples, {row['cpuMs']:g} ms, "
                  + ("exited" if row["exited"] else f"now {row['state']} {row['waitReason']}"))
    return 0


def main(argv=None):
    parser = argparse.ArgumentParser(prog="windows-energy.py", description=__doc__,
                                     formatter_class=argparse.RawDescriptionHelpFormatter)
    commands = parser.add_subparsers(dest="command", required=True)
    cmd = commands.add_parser("measure", help="measure a running delia.exe and the processes it started")
    cmd.add_argument("--pid", type=int, required=True)
    cmd.add_argument("--label", required=True, help="what is measured: quiet, window, recording, english, ...")
    cmd.add_argument("--output", required=True, help="the result JSON; an existing one is never replaced")
    cmd.add_argument("--seconds", type=float, help="the interval, or the limit with --until-ready; default: "
                                                   "energy.quietSeconds in shared/config/speech.json")
    cmd.add_argument("--until-ready", help="measure from the process's launch until this note.json says ready")
    cmd = commands.add_parser("compare", help="the 20 %% rule: the runs' medians against the baseline's")
    cmd.add_argument("--baseline", nargs="+", required=True)
    cmd.add_argument("--runs", nargs="+", required=True)
    args = parser.parse_args(argv)
    if args.command == "measure":
        if Path(args.output).exists():
            print(f"{args.output} exists: a result is never replaced", file=sys.stderr)
            return 1
        if sys.platform != "win32":
            print("measure runs on Windows", file=sys.stderr)
            return 1
        try:
            return measure(args)
        except (OSError, ValueError) as e:  # the process gone, a snapshot refused, the output taken meanwhile
            print(f"not a measurement: {e}", file=sys.stderr)
            return 1
    try:
        loaded = [[json.loads(Path(p).read_text(encoding="utf-8")) for p in paths]
                  for paths in (args.baseline, args.runs)]
    except (OSError, ValueError) as e:
        print(f"{getattr(e, 'filename', None) or ''} {getattr(e, 'strerror', None) or e}".strip(), file=sys.stderr)
        return 1
    lines, errors = compare(*loaded, settings(ROOT)["worseLimit"])
    print("\n".join(lines))
    for error in errors:
        print(error, file=sys.stderr)
    return 1 if errors else 0


if __name__ == "__main__":
    for stream in (sys.stdout, sys.stderr):
        stream.reconfigure(encoding="utf-8")
    sys.exit(main())
