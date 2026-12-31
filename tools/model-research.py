"""Compare verified local models on synthetic Delia calls. See docs/development/hardware-tests.md.

This is a developer bench. It never loads user settings, scans a library, fetches files or promotes a model.
"""
import argparse
import datetime
import hashlib
import http.client
import json
import os
import platform
import re
import secrets
import socket
import statistics
import subprocess
import sys
import time
from contextlib import contextmanager
from functools import lru_cache
from pathlib import Path
from urllib.parse import urlsplit

ROOT = Path(__file__).resolve().parents[1]
CONFIG = ROOT / "shared/config"


@lru_cache(maxsize=None)
def config(name):
    return json.loads((CONFIG / (name + ".json")).read_text(encoding="utf-8"))


STUDY = config("model-research")
SUMMARY = config("summary")
LOCAL = SUMMARY["onThisPc"]
ENDPOINT = urlsplit(LOCAL["baseUrl"])
TRIAL_ERRORS = (OSError, ValueError, KeyError, IndexError, http.client.HTTPException, subprocess.SubprocessError)


def shipped():
    return config("llama-server")["run"]["model"].split("/")[0]


def candidates():
    filename = config("llama-server")["run"]["model"]
    current, = [row for row in config("models") if row["name"] == filename]
    rows = [current] + config("models-research")
    result = {row["name"].split("/")[0]: row for row in rows}
    if len(result) != len(rows):
        raise ValueError("model sets must be distinct")
    return result


def verify(file, pin):
    if not file.is_file() or file.stat().st_size != pin["size"]:
        raise ValueError(f"{file.name}: missing or wrong size")
    digest = hashlib.sha256()
    with file.open("rb") as source:
        for chunk in iter(lambda: source.read(1024 * 1024), b""):
            digest.update(chunk)
    if digest.hexdigest() != pin["sha256"]:
        raise ValueError(f"{file.name}: checksum mismatch")


def server_files(folder):
    common = config("llama-server")
    if sys.platform == "darwin":
        spec = config("llama-server-mac")
        program, run = "llama-server", spec["run"]
    elif sys.platform == "linux":
        spec = config("llama-server-linux")["architectures"][platform.machine()]
        program, run = "llama-server", common["run"]
    elif sys.platform == "win32":
        spec, run = common, common["run"]
        program = run["program"]
    else:
        raise ValueError("unsupported platform")
    for name, pin in spec["files"].items():
        verify(folder / name, pin)
    return folder / program, run, spec["files"][program]["sha256"]


def threads():
    if sys.platform == "darwin":
        try:
            return max(1, int(subprocess.check_output(["sysctl", "-n", "hw.perflevel0.physicalcpu"])))
        except (ValueError, subprocess.CalledProcessError):
            pass
    return getattr(os, "process_cpu_count", os.cpu_count)() or 1


def writing_requests(case):
    """Match Summary.swift and the Rust app, including the saved summary for follow-ups."""
    prompt, title = SUMMARY["prompt"], SUMMARY["title"]
    labels = prompt["labels"]
    general, = [t["instructions"] for t in prompt["templates"] if t["id"] == "general"]
    actions, = [t["instructions"] for t in prompt["followUps"] if t["id"] == "actions"]
    for task, instructions in (("summary", general), ("actions", actions)):
        sections = [labels["title"] + ": " + case["title"], labels["attendees"] + ": " + ", ".join(case["people"])]
        if task == "actions":
            sections.append(labels["summary"] + ":\n" + case["summary"])
        sections.append(labels["transcript"] + ":\n" + "\n".join(case["lines"]))
        system = "\n\n".join((prompt["system"], instructions, prompt["closing"]))
        yield case, task, system, "\n\n".join(sections)
    yield case, "title", title["system"].replace("{0}", title["languages"][case["language"]]), case["summary"]


def call_block(case, number, names):
    # Across calls, stage a transcript before summarizing or a summary alone for an older call.
    label = names["call"].replace("{0}", str(number))
    lines = [f"{label}: {case['title']} ({case['start']}, {case['minutes']} {names['minutes']})",
             names["people"] + ": " + ", ".join(case["people"])]
    if "lines" in case:
        lines.append(names["transcript"] + ":\n" + "\n".join(case["lines"]))
    else:
        lines.append(names["summary"] + ":\n" + case["summary"])
    return "\n".join(lines)


def requests(profile=None, suite="standard"):
    ask = config("ask")
    names = ask["labels"]
    system = (profile or {}).get("sourcesSystem", ask["sourcesSystem"])
    for case in STUDY["scenarios"] + (STUDY["pairs"] if suite != "standard" else []):
        if suite != "questions" and "other" not in case:
            yield from writing_requests(case)
        calls = [case["other"], case] if "other" in case else [case]
        blocks = "\n\n".join(call_block(call, i, names) for i, call in enumerate(calls, 1))
        for task in ("question", "fromSummary", "unknown"):
            if task in case:
                yield case, task, system, names["question"] + ": " + case[task] + "\n\n" + blocks


def misses(case, task, text, finish):
    """Transparent spot checks. Keep every answer for human review, including passing ones."""
    problems = []
    if finish != "stop" or not text.strip():
        problems.append("unfinished or empty")
    for pattern in case["expect"][task]:
        if not re.search(pattern, text, re.IGNORECASE):
            problems.append("missing " + pattern)
    for pattern in case["reject"].get(task, []):
        if re.search(pattern, text, re.IGNORECASE):
            problems.append("unexpected " + pattern)
    if task == "title" and (len(text.split()) > STUDY["titleWords"] or len(text) > SUMMARY["title"]["maxChars"]
                            or "\n" in text or text.endswith(".") or text.startswith(('"', "“", "«"))):
        problems.append("title format")
    if task in ("question", "fromSummary", "unknown"):
        wanted = "2" if task == "question" and "other" in case else "1"
        allowed = {"1", "2"} if task == "unknown" and "other" in case else {wanted}
        marks = re.findall(r"\[([0-9, ]+)\]", text)
        if any(mark not in allowed for mark in marks):
            problems.append("unsupported source")
        if task == "question" and not re.search(r"\(\d+:\d\d\)\s*\[" + wanted + r"\]", text):
            problems.append("missing time before source")
        if task == "fromSummary" and (wanted not in marks or re.search(r"\d+:\d\d", text)):
            problems.append("summary needs a call number alone")
        if task == "unknown" and re.search(r"\d", re.sub(r"\[[12]\]", "", text)):
            problems.append("number in an answer with no supporting amount")
    if task in ("summary", "actions"):
        if not re.search(r"^\s*- \[ \] \S", text, re.MULTILINE):
            problems.append("missing task list")
        times = set(re.findall(r"\(\d+:\d\d\)", text))
        if not times or not times.issubset(re.findall(r"\(\d+:\d\d\)", "\n".join(case["lines"]))):
            problems.append("missing or unsupported time")
    return problems


def arguments(run, port, model, cpus, profile):
    values = {"{model}": str(model), "{port}": str(port), "{gpuLayers}": str(run["gpuLayers"]), "{threads}": str(cpus)}
    args = [values.get(arg, arg) for arg in run["arguments"]]
    if (ENDPOINT.scheme != "http" or ENDPOINT.hostname != "127.0.0.1" or args.count("--host") != 1
            or args[args.index("--host") + 1] != ENDPOINT.hostname or not {"--offline", "--no-ui"}.issubset(args)):
        raise ValueError("an offline loopback server is required")
    if "cache" in profile:
        args += ["--flash-attn", "on", "--cache-type-k", profile["cache"], "--cache-type-v", profile["cache"]]
    return args


def probe(port, process, run):
    deadline = time.monotonic() + run["startSeconds"]
    while process.poll() is None and time.monotonic() < deadline:
        client = http.client.HTTPConnection(ENDPOINT.hostname, port, timeout=STUDY["probeSeconds"])
        try:
            client.request("GET", "/health")
            if client.getresponse().status == 200 and process.poll() is None:
                return
        except (OSError, http.client.HTTPException):
            pass
        finally:
            client.close()
        time.sleep(run["pollMs"] / 1000)
    raise ValueError("local server exited or did not become ready")


@contextmanager
def server(program, run, model, cpus, profile):
    with socket.socket() as reserve:
        reserve.bind((ENDPOINT.hostname, 0))
        port = reserve.getsockname()[1]
    args = arguments(run, port, model, cpus, profile)
    # A user's llama.cpp defaults must not override the tested profile.
    allowed = {
        "darwin": ("TMPDIR",),
        "win32": ("SystemRoot", "TEMP"),
        "linux": ("HOME", "TMPDIR", "XDG_RUNTIME_DIR", "XDG_CACHE_HOME", "VK_ICD_FILENAMES", "VK_DRIVER_FILES"),
    }
    env = {name: os.environ[name] for name in allowed[sys.platform] if name in os.environ}
    # Like Delia, use a new in-memory key for each launch, outside the arguments and report.
    key = secrets.token_hex(32)
    env["LLAMA_API_KEY"] = key
    started = time.monotonic()
    process = subprocess.Popen([str(program), *args], cwd=program.parent, env=env,
                               stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    try:
        probe(port, process, run)
        yield port, process, time.monotonic() - started, key
    finally:
        if process.poll() is None:
            process.terminate()
            try:
                process.wait(timeout=run.get("stopSeconds", STUDY["stopSeconds"]))
            except subprocess.TimeoutExpired:
                process.kill()
                process.wait()


def post(port, system, user, profile, key):
    client = http.client.HTTPConnection(ENDPOINT.hostname, port, timeout=LOCAL["requestSeconds"])
    request = {"model": LOCAL["model"], "messages": [{"role": "system", "content": system}, {"role": "user", "content": user}]}
    if "temperature" in profile:
        request["temperature"] = profile["temperature"]
    try:
        client.request("POST", ENDPOINT.path + SUMMARY["openai"]["path"], body=json.dumps(request).encode(),
                       headers={"Content-Type": "application/json", "Authorization": "Bearer " + key})
        reply = client.getresponse()
        if reply.status != 200:
            raise ValueError(f"local inference returned HTTP {reply.status}")
        data = reply.read(SUMMARY["maxAnswerBytes"] + 1)
        if len(data) > SUMMARY["maxAnswerBytes"]:
            raise ValueError("oversized response")
        return json.loads(data)
    finally:
        client.close()


def rss(pid):
    """Resident bytes at the end of a request, excluding some device allocations. Not a peak measurement."""
    if sys.platform == "win32":
        return None
    value = subprocess.check_output(["ps", "-o", "rss=", "-p", str(pid)], text=True)
    return int(value) * 1024


def trial(model, pin, program, run, profile, cpus, rounds, suite):
    answers = []
    with server(program, run, model, cpus, profile) as (port, process, startup, key):
        for index in range(rounds):
            for case, task, system, user in requests(profile, suite):
                if process.poll() is not None:
                    raise ValueError("local server exited during trial")
                start = time.monotonic()
                data = post(port, system, user, profile, key)
                seconds = time.monotonic() - start
                response = data["choices"][0]
                text = (response["message"]["content"] or "").strip()
                errors = misses(case, task, text, response["finish_reason"])
                answers.append({"round": index + 1, "language": case["language"], "task": task,
                                "calls": 2 if "other" in case else 1,
                                "misses": errors, "seconds": seconds, "rssBytes": rss(process.pid),
                                "tokens": data["usage"]["completion_tokens"], "text": text})
    def breakdown(field):
        result = {}
        for answer in answers:
            entry = result.setdefault(answer[field], {"passed": 0, "total": 0})
            entry["total"] += 1
            entry["passed"] += int(not answer["misses"])
        return result

    return {"model": pin["name"], "sha256": pin["sha256"], "size": pin["size"], "startupSeconds": startup,
            "passed": sum(not a["misses"] for a in answers), "total": len(answers),
            "languages": breakdown("language"), "tasks": breakdown("task"),
            "medianSeconds": statistics.median(a["seconds"] for a in answers),
            "wallSeconds": sum(a["seconds"] for a in answers),
            "sampledRssBytes": max((a["rssBytes"] for a in answers if a["rssBytes"] is not None), default=None),
            "answers": answers}


def run_trials(args):
    if args.rounds < 1:
        raise ValueError("at least one round is required")
    models = candidates()
    program, run, digest = server_files(args.server_dir.resolve())
    cpus = threads()
    sets = args.set or [shipped()]
    for name in sets:
        verify(args.models / models[name]["name"], models[name])
    result = {"date": datetime.datetime.now(datetime.timezone.utc).isoformat(), "platform": sys.platform,
              "architecture": platform.machine(), "threads": cpus, "serverSha256": digest, "rounds": args.rounds,
              "suite": args.suite,
              "studySha256": hashlib.sha256(json.dumps([STUDY, SUMMARY, config("ask"), run], sort_keys=True).encode()).hexdigest(),
              "trials": []}
    for name in sets:
        pin = models[name]
        for profile in args.profile or ["shipped"]:
            print(f"Testing {name} ({profile})", file=sys.stderr, flush=True)
            try:
                measured = trial((args.models / pin["name"]).resolve(), pin, program, run,
                                 STUDY["profiles"][profile], cpus, args.rounds, args.suite)
            except TRIAL_ERRORS as error:
                reason = str(error) if type(error) is ValueError else type(error).__name__
                result["trials"].append({"model": pin["name"], "sha256": pin["sha256"],
                                         "profile": profile, "failure": reason})
                print(f"Trial failed: {reason}", file=sys.stderr)
                continue
            measured["profile"] = profile
            result["trials"].append(measured)
            print(f"{measured['passed']}/{measured['total']} checks passed, {measured['wallSeconds']:.1f}s", file=sys.stderr)
    return result


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--server-dir", type=Path, required=True, help="Folder of the pinned server and its libraries")
    parser.add_argument("--models", type=Path, required=True, help="Folder containing the downloaded model sets")
    parser.add_argument("--set", action="append", choices=sorted(candidates()), help="Repeat to compare, default is Delia's current model")
    parser.add_argument("--profile", action="append", choices=sorted(STUDY["profiles"]), help="Repeat to compare, default is shipped")
    parser.add_argument("--rounds", type=int, default=STUDY["rounds"])
    parser.add_argument("--suite", choices=("standard", "questions", "all"), default="standard",
                        help="Run the single-call tasks, compare citations across calls, or run both")
    try:
        result = run_trials(parser.parse_args())
    except TRIAL_ERRORS as error:
        parser.error(str(error))
    sys.stdout.buffer.write((json.dumps(result, ensure_ascii=False, indent=2) + "\n").encode("utf-8"))
    if any("failure" in trial for trial in result["trials"]):
        raise SystemExit(1)


if __name__ == "__main__":
    main()
