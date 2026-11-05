"""The energy command: joules per subsystem from a powermetrics capture of one delia-speech-bench run, with the quiet
baseline captured for that run subtracted, and the median over the runs (Mac design 7,
docs/development/hardware-tests.md)."""
import re
from pathlib import Path

SUBSYSTEMS = ("CPU", "GPU", "ANE")
SAMPLE = re.compile(r"\*\*\* Sampled system activity .*?\((\d+(?:\.\d+)?)ms elapsed\) \*\*\*")
POWER = {part: re.compile(part + r" Power: (\d+(?:\.\d+)?) mW") for part in SUBSYSTEMS}


def parse(text, *, terminal_process=None):
    """({subsystem: joules}, elapsed seconds, {process name: cpu seconds}) from a powermetrics capture with the
    cpu_power, gpu_power, ane_power and tasks samplers. Each sample's power is integrated over the elapsed time
    powermetrics prints for it, the last partial sample included. Every sample needs a complete tasks table and all
    power subsystems. When terminal_process is given, the last sample must attribute that process."""
    if "DELIA_CAPTURE_FAILED" in text:
        raise ValueError("the run failed; not a measurement")
    heads = list(SAMPLE.finditer(text))
    if not heads:
        raise ValueError("no powermetrics sample: the sampler did not start or wrote nothing")
    joules = dict.fromkeys(SUBSYSTEMS, 0.0)
    elapsed = 0.0
    cpu = {}
    for i, head in enumerate(heads):
        sample = text[head.end():heads[i + 1].start() if i + 1 < len(heads) else len(text)]
        seconds = float(head.group(1)) / 1000
        if seconds <= 0:
            raise ValueError(f"sample {i + 1} has no positive elapsed time")
        elapsed += seconds
        for part in SUBSYSTEMS:
            m = POWER[part].search(sample)
            if not m:
                raise ValueError(f"sample {i + 1} has no {part} Power line; the capture needs cpu_power, gpu_power and ane_power")
            joules[part] += float(m.group(1)) / 1000 * seconds
        # With --show-process-samp-norm the columns are CPU ms/s, then samp ms/s.
        # Only samp ms/s is normalized to this sample's actual interval.
        tasks = re.search(r"^\*\*\* Running tasks \*\*\*\s*\n(.*?)^\*\*\*\* Processor usage \*\*\*\*", sample, re.MULTILINE | re.DOTALL)
        if not tasks:
            raise ValueError(f"sample {i + 1} has no complete tasks section")
        header = re.search(r"^Name[^\S\n]+ID[^\S\n]+CPU ms/s[^\S\n]+samp ms/s[^\S\n]+[^\n]*\n", tasks.group(1), re.MULTILINE)
        if not header:
            raise ValueError(f"sample {i + 1} has no sample-normalized tasks header")
        table = tasks.group(1)[header.end():]
        rows = list(re.finditer(r"^(.+?)\s+(-?\d+)\s+\d+(?:\.\d+)?\s+(\d+(?:\.\d+)?)\s+[^\n]+$", table, re.MULTILINE))
        if not rows:
            raise ValueError(f"sample {i + 1} has no tasks rows")
        names = set()
        for row in rows:
            name = row.group(1).strip()
            names.add(name)
            cpu[name] = cpu.get(name, 0.0) + float(row.group(3)) / 1000 * seconds
        if i == len(heads) - 1 and terminal_process is not None and terminal_process not in names:
            raise ValueError(f"terminal sample has no tasks row for {terminal_process}")
    return joules, elapsed, cpu


def report(run_path, baseline_path, process="delia-speech-bench"):
    """(lines, error lines) for one run: raw, baseline and baseline-subtracted joules per subsystem and in total,
    plus the bench process's CPU time from the tasks sampler. The baseline's power per second is scaled to the run's
    elapsed time."""
    try:
        texts = [Path(path).read_text(encoding="utf-8") for path in (run_path, baseline_path)]
        for text in texts:
            if not text.rstrip().endswith("DELIA_CAPTURE_OK"):
                raise ValueError("capture has no successful completion handshake; not a measurement")
        run, run_seconds, cpu = parse(texts[0], terminal_process=process)
        baseline, baseline_seconds, _ = parse(texts[1])
    except OSError as e:
        return [], [f"{e.filename}: {e.strerror}"]
    except ValueError as e:
        return [], [str(e)]
    if process not in cpu:
        return [], [f"{run_path}: no tasks row for {process}; the capture needs the tasks sampler, and the bench must have run"]
    lines = [f"run {run_seconds:.1f} s, baseline {Path(baseline_path).name} {baseline_seconds:.1f} s, {process} CPU time {cpu[process]:.1f} s"]
    totals = {"raw": 0.0, "baseline": 0.0, "net": 0.0}
    for part in SUBSYSTEMS:
        scaled = baseline[part] / baseline_seconds * run_seconds
        net = run[part] - scaled
        totals["raw"] += run[part]
        totals["baseline"] += scaled
        totals["net"] += net
        lines.append(f"{part}: raw {run[part]:.1f} J, baseline {scaled:.1f} J, net {net:.1f} J")
    lines.append(f"total: raw {totals['raw']:.1f} J, baseline {totals['baseline']:.1f} J, net {totals['net']:.1f} J")
    return lines, []


def median(values):
    values = sorted(values)
    n = len(values)
    return values[n // 2] if n % 2 else (values[n // 2 - 1] + values[n // 2]) / 2


def medians(pairs, process="delia-speech-bench"):
    """(lines, error lines) for [(run capture, its baseline capture), ...]: the per-run reports, each against its own
    baseline, then the median of the net totals."""
    lines, nets = [], []
    for path, baseline_path in pairs:
        run_lines, errors = report(path, baseline_path, process)
        if errors:
            return [], errors
        lines += [f"{path}:"] + ["  " + line for line in run_lines]
        nets.append(float(re.search(r"net (-?\d+\.\d+) J$", run_lines[-1]).group(1)))
    lines.append(f"median of {len(nets)} net totals: {median(nets):.1f} J")
    return lines, []
