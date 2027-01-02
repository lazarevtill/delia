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
import tempfile
import threading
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
SCRIPTS = config("llama-server")["run"]["scripts"]
LOCAL = SUMMARY["onThisPc"]
ENDPOINT = urlsplit(LOCAL["baseUrl"])
TRIAL_ERRORS = (OSError, ValueError, KeyError, IndexError, TypeError, http.client.HTTPException, subprocess.SubprocessError)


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


def writing_requests(case, profile):
    """Match Summary.swift and the Rust app, including the saved summary for follow-ups."""
    prompt, title = SUMMARY["prompt"], SUMMARY["title"]
    labels = prompt["labels"]
    general, = [t["instructions"] for t in prompt["templates"] if t["id"] == "general"]
    actions, = [t for t in prompt["followUps"] if t["id"] == "actions"]
    # Like transcriptLanguage, look at the words alone. This is the only automatic language
    # hint Delia sends for a summary. The title's fallback is the UI language in these scenarios.
    letters = [c for line in case["lines"] for c in line.split("): ", 1)[1].lower() if c.isalpha()]
    russian = (letters and sum("\u0400" <= c <= "\u04ff" for c in letters) >= len(letters) * SUMMARY["cyrillicShare"]
               and sum(c in "ыэё" for c in letters) > sum(c in "іїєґ" for c in letters))
    named = case["language"] if "spoken" in case else "ru" if russian else None
    if named:
        closing = prompt["named"].replace("{0}", title["languages"][named])
    elif case["lines"]:
        closing = prompt["closing"]
    else:
        closing = profile.get("writtenClosing", prompt["writtenClosing"])
    for task, instructions in (("summary", profile.get("general", general)),
                               ("actions", profile.get("actions", actions["instructions"]))):
        role = prompt["system"]
        sections = [labels["title"] + ": " + case["title"]]
        if case["people"]:
            sections.append(labels["attendees"] + ": " + ", ".join(case["people"]))
        if agenda := case.get("agenda", "").strip():
            sections.append(labels["agenda"] + ":\n" + agenda)
        # Keep the first nonblank line's indentation as trimmedNotes does.
        if notes := case.get("myNotes", "").rstrip():
            start = notes.rfind("\n", 0, len(notes) - len(notes.lstrip())) + 1
            sections.append(labels["myNotes"] + ":\n" + notes[start:])
        if task == "actions":
            role = profile.get("actionsSystem", actions.get("system", role))
            if summary := case["summary"].strip():
                sections.append(labels["summary"] + ":\n" + summary)
        if case["lines"]:
            sections.append(labels["transcript"] + ":\n" + "\n".join(case["lines"]))
        system = "\n\n".join((role, instructions, closing))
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


def different_languages():
    """Ask about the very same commitments and cancellations in each other UI language."""
    cancelled = {case["language"]: case for case in STUDY["followups"] if case["scenario"] == "declined"}
    for case in STUDY["followups"]:
        if case["scenario"] not in ("declined", "reassigned"):
            continue
        spoken = case["language"]
        for language, check in STUDY["translations"][spoken].items():
            translated = dict(case, language=language, spoken=spoken)
            if case["scenario"] == "declined":
                translated.update(expect=cancelled[language]["expect"], reject=cancelled[language]["reject"])
            else:
                translated.update(tasks=[dict(case["tasks"][0], words=check["words"])],
                                  reject={"actions": check["reject"] + case["reject"]["actions"]})
            yield translated


def written_cases():
    yield from STUDY["notes"]
    # Keep the same owners, deadlines and cancellations when an unrelated fact is written down.
    for case in STUDY["followups"] + STUDY["scenarios"]:
        note = STUDY["observations"][case["language"]]
        scenario = case.get("scenario", "single")
        yield dict(case, myNotes=note, scenario="aside-" + scenario)
        if scenario == "declined":
            # Keep the same no-task checks with only the title and the observation.
            yield dict(case, myNotes=note, people=[], lines=[], summary="", scenario="observation")


def commitments():
    """Check the final state of a promise and combine sources without giving written tasks a time."""
    none = {c["language"]: c for c in STUDY["followups"] if c["scenario"] == "declined"}
    for c in STUDY["commitments"]:
        header = {key: c[key] for key in ("language", "title", "people")}
        declined = none[c["language"]]
        for name in ("proposal", "completed", "withdrawn"):
            yield dict(header, scenario=name, myNotes=c[name], summary="", lines=[], tasks=[],
                       expect=declined["expect"], reject=declined["reject"])
        # One assignment can occur in several sources. One person can also accept several assignments.
        for name, text, summary, extra in (
            ("repeated", c["repeat"], c["repeat"], []),
            ("same-owner", c["second"], "", [c["secondTask"]]),
            ("complementary", c["repeat"] + "\n" + c["another"], c["repeat"], [c["anotherTask"]]),
        ):
            yield dict(header, scenario=name, myNotes=text, summary=summary, lines=[c["line"]],
                       tasks=[c["spokenTask"], *extra], expect={"actions": []}, reject={})


def additional_summaries():
    # A fresh summary never sees the saved one. A statement of an earlier plan is
    # allowed in meeting notes even when it must be excluded from a list of tasks.
    for case in STUDY["notes"] + STUDY["followups"]:
        if case["scenario"] in ("typed", "mixed", "declined", "reassigned"):
            yield dict(case, summary="", expect={"summary": []}, reject={})
    yield from STUDY["updates"]


def written_summaries():
    """Check the difference between a record of work and an outstanding assignment."""
    for c in STUDY["commitments"]:
        header = {key: c[key] for key in ("language", "title", "people")}
        for name, fields, tasks in (
            ("proposal", ["proposal"], []),
            ("completed", ["completed"], []),
            ("withdrawn", ["withdrawn"], []),
            ("remaining", ["second", "withdrawn"], [c["secondTask"]]),
            ("two-written", ["second", "completed", "another"], [c["secondTask"], c["anotherTask"]]),
        ):
            evidence = c["seedWords"] + (c["cancelWords"] if "withdrawn" in fields else [])
            yield dict(header, scenario=name, myNotes="\n".join(c[field] for field in fields),
                       summary="", lines=[], tasks=tasks, expect={"summary": evidence}, reject={})


def discussions():
    """Keep everything identical except for one explicit acceptance of the suggested work."""
    none = {c["language"]: c for c in STUDY["followups"] if c["scenario"] == "declined"}
    for case in STUDY["discussion"]:
        empty = none[case["language"]]
        common = {key: case[key] for key in ("language", "title", "people")}
        yield dict(common, scenario="discussion", lines=case["lines"], summary="", tasks=[],
                   expect={"summary": case["facts"], "actions": empty["expect"]["actions"]}, reject=empty["reject"])
        yield dict(common, scenario="accepted", lines=[*case["lines"], case["accepted"]], summary="",
                   tasks=[case["task"]], expect={"summary": case["facts"], "actions": []}, reject={})


def long_call(words, study, suite):
    """Reproduce the Mac long-call sample as text. No devices, personal calls or native app."""
    seed = study["seed"]
    budget = LOCAL["maxRequestChars"] - study["reserveChars"]
    lines, seen = [], set()
    chars = talk = 0

    def pick(n):
        nonlocal seed
        # Match the Swift test's fixed unsigned 64-bit sequence and order of draws.
        seed = (seed * 6364136223846793005 + 1442695040888963407) % (1 << 64)
        return (seed >> 33) % n

    def say(text):
        nonlocal chars
        if text in seen:
            return
        seen.add(text)
        speaker = words["people"][pick(len(words["people"]))]
        hours, rest = divmod(len(lines) * study["gapMs"] // 1000, 3600)
        minutes, seconds = divmod(rest, 60)
        stamp = (f"{hours}:{minutes:02}" if hours else str(minutes)) + f":{seconds:02}"
        lines.append(f"{speaker} ({stamp}): {text}")
        chars += len(speaker) + len(text) + 12

    leads, tails = words["leads"], words["tails"]
    for index, topic in enumerate(words["topics"], 1):
        say(words["intro"].replace("{0}", topic["name"]))
        facts = topic["facts"]
        for _ in range(study["attemptsPerTopic"]):
            if chars >= budget * index // len(words["topics"]):
                break
            if pick(7) == 0 and talk < len(words["smallTalk"]):
                say(words["smallTalk"][talk])
                talk += 1
            else:
                say(leads[pick(len(leads))] + " " + facts[pick(len(facts))] + tails[pick(len(tails))])
    checks = words["topics"]
    if suite == "recall":
        recall = words["recall"]
        checks = recall["checks"]
        # Retain the speakers and times. Replace four lines so the rest of the call stays identical.
        for i, key in ((0, "first"), (len(lines) // 4, "original"), (len(lines) // 2, "middle"), (-1, "last")):
            lines[i] = lines[i].split("): ", 1)[0] + "): " + recall[key]
    anchors = []
    for topic in checks:
        times = [line.split(" (", 1)[1].split(")", 1)[0] for line in lines if re.search(topic["match"], line, re.I)]
        if not times or (suite == "recall" and len(times) != 1):
            raise ValueError("unexpected long-call evidence count")
        anchors.append(dict(name=topic["name"], match=topic["match"], times=times))
    # These calls mix requests, standing duties and opinions. Review the tasks by hand.
    return dict(scenario=suite, language=words["language"], title=words["title"], people=words["people"],
                lines=lines, anchors=anchors, summary="", tasks=None, expect={"summary": []}, reject={})


def requests(profile=None, suite="standard"):
    profile = profile or {}
    ask = config("ask")
    names = ask["labels"]
    system = profile.get("sourcesSystem", ask["sourcesSystem"])
    if suite == "handoff":
        for example in STUDY["handoffs"]:
            case = dict(example, scenario=suite, summary="", expect={"summary": []}, reject={})
            yield next(writing_requests(case, profile))
        return
    if suite in ("long", "recall"):
        study = STUDY["longCalls"]
        for words in study["calls"]:
            case = long_call(words, study, suite)
            row = next(writing_requests(case, profile))
            if row[1] != "summary" or len(row[3]) > LOCAL["maxRequestChars"]:
                raise ValueError("long call does not fit a single summary request")
            yield row
        return
    for case in STUDY["scenarios"] if suite in ("standard", "all", "writing", "questions") else ():
        if suite != "questions":
            yield from writing_requests(case, profile)
        if suite != "writing":
            for task in ("question", "unknown"):
                yield case, task, system, names["question"] + ": " + case[task] + "\n\n" + call_block(case, 1, names)
    if suite in ("questions", "combined", "all"):
        # Vary the result of ranking, so position alone cannot predict the right source.
        for case in STUDY["pairs"]:
            for position, calls in ((2, [case["other"], case]), (1, [case, case["other"]])):
                blocks = "\n\n".join(call_block(call, i, names) for i, call in enumerate(calls, 1))
                questions = {task: case[task] for task in ("question", "fromSummary", "unknown") if suite != "combined"}
                expect = case["expect"].copy()
                if suite != "questions":
                    for task, extra in (("both", "fromSummary"), ("partial", "unknown")):
                        questions[task] = case["question"] + " " + case[extra]
                        expect[task] = expect["question"] + expect[extra]
                for task, question in questions.items():
                    yield (dict(case, transcriptCall=position, expect=expect), task, system,
                           names["question"] + ": " + question + "\n\n" + blocks)
    if suite in ("followups", "all"):
        for case in STUDY["followups"]:
            yield from (row for row in writing_requests(case, profile) if row[1] == "actions")
    if suite in ("notes", "all"):
        for case in written_cases():
            yield from (row for row in writing_requests(case, profile) if row[1] == "actions")
    if suite in ("languages", "all"):
        for case in different_languages():
            yield from (row for row in writing_requests(case, profile) if row[1] == "actions")
    if suite in ("commitments", "all"):
        for case in commitments():
            yield from (row for row in writing_requests(case, profile) if row[1] == "actions")
    if suite in ("summaries", "all"):
        originals = STUDY["scenarios"] if suite == "summaries" else []
        for case in [*originals, *additional_summaries()]:
            yield from (row for row in writing_requests(case, profile) if row[1] == "summary")
    if suite in ("discussion", "all"):
        for case in discussions():
            yield from (row for row in writing_requests(case, profile) if row[1] in ("summary", "actions"))
    if suite in ("written-summaries", "all"):
        if suite == "written-summaries":
            for case in additional_summaries():
                if not case["lines"]:
                    yield next(writing_requests(case, profile))
        for case in written_summaries():
            yield next(writing_requests(case, profile))


STAMP = r"(?:[0-9]+:)?[0-9]{1,3}:[0-9]{2}"


def cited_times(text):
    # Include list entries, ranges and times beside words that a reader can open.
    for group in re.findall(r"\(([^()]*)\)", text):
        yield re.findall(rf"(?<![0-9:]){STAMP}(?![0-9:])", group)


def unsupported_time(case, text):
    supported = set(re.findall(rf"\(({STAMP})\)", "\n".join(case["lines"])))
    return {time for group in cited_times(text) for time in group if time not in supported}


def source_problems(case, task, text):
    position = case.get("transcriptCall", 1)
    wanted = 3 - position if task == "fromSummary" else position
    allowed = {1, 2} if task in ("unknown", "both", "partial") and "other" in case else {wanted}
    citation = r"\[(\d+(?:\s*,\s*\d+)*)\]"
    marks = [int(n) for mark in re.findall(citation, text) for n in mark.split(",")]
    if not set(marks).issubset(allowed):
        yield "citation: unsupported source"
    if task in ("question", "both", "partial"):
        stamp = re.escape(case["supportTime"])
        timed = re.findall(r"\(" + stamp + r"\)\s*" + citation, text)
        if not any(str(wanted) in re.split(r"\s*,\s*", group) for group in timed):
            yield "citation: missing exact time before source"
        if task == "both":
            # Each fact belongs to a different call. Swapping the two sources, or
            # adding an unrelated [2] elsewhere, must not satisfy the check.
            supported = set()
            start = 0
            for match in re.finditer(citation, text):
                fact = text[start:match.start()].strip()
                start = match.end()
                if match[1] == str(position) and fact.endswith("(" + case["supportTime"] + ")"):
                    part = "question"
                elif match[1] == str(3 - position) and not re.search(r"\d+:\d\d", fact):
                    part = "fromSummary"
                else:
                    continue
                if all(re.search(pattern, fact, re.I) for pattern in case["expect"][part]):
                    supported.add(part)
            if len(supported) < 2:
                yield "citation: both facts need their own source"
        if unsupported_time(case, text):
            yield "citation: unsupported time"
    elif task == "fromSummary":
        if wanted not in marks or re.search(r"\d+:\d\d", text):
            yield "citation: summary needs a call number alone"
    if task in ("unknown", "partial"):
        plain = re.sub(citation, "", text)
        if task == "partial":
            plain = plain.replace("(" + case["supportTime"] + ")", "")
        plain = re.sub(r"\b(?:call|llamada|звонок)\s+([12])\b",
                       lambda m: "" if int(m[1]) in allowed else m[0], plain, flags=re.I)
        if re.search(r"\d", plain) or re.search(case["amountWords"], plain, re.I):
            yield "content: amount without support"


def anchor_problems(anchors, lines):
    """Spot-check each fact against its own citation. Flag unclear associations for review."""
    found, cited, wrong = set(), set(), set()
    ambiguous = False
    for line in lines:
        # The summary format places the timestamp after the point. Also accept quoted transcript lines.
        parts = re.split(rf"\(({STAMP})\)", line)
        prefix = len(parts) > 1 and all(part.startswith(":") for part in parts[2::2])
        for i in range(0, len(parts), 2):
            hits = [a for a in anchors if re.search(a["match"], parts[i], re.I)]
            found.update(a["name"] for a in hits)
            j = i - 1 if prefix else i + 1
            if not hits or not 0 <= j < len(parts):
                continue
            cited.update(a["name"] for a in hits)
            if len(hits) > 1:
                ambiguous = True
            elif parts[j] not in hits[0]["times"]:
                wrong.add(hits[0]["name"])
    if ambiguous:
        yield "citation: ambiguous support"
    for anchor in anchors:
        name = anchor["name"]
        if name not in found:
            yield "content: missing " + name
        elif name not in cited or name in wrong:
            yield "citation: wrong source for " + name


def writing_problems(case, task, text):
    lines = [line.strip() for line in text.splitlines() if line.strip()]
    # R16 renders other bullet styles too. Check their content independently of the stricter R2 prompt.
    marks = [line for line in lines if re.match(r"^(?:(?:[-*+•]|\d+[.)])\s*)?\[[ xX]?\]", line)]
    items = [m[1] for line in marks if (m := re.fullmatch(r"(?:[-*+]|[0-9]+[.)])\s+\[ \]\s+(\S.*)", line))]
    if any(not re.match(r"^- \[ \] \S", line) for line in marks) or any(re.search(r"\[[ xX]?\]", body) for body in items):
        yield "format: malformed task"
    if task == "actions" and not case["tasks"]:
        if len(lines) != 1 or re.search(r"^[-*#•]|[.!?…]\s+\S|\d|\[", text):
            yield "format: expected one sentence without a list"
        return
    tasks = case["tasks"]
    if tasks is not None and (len(items) != len(tasks) or (task == "actions" and len(items) != len(lines))):
        yield "format: expected task list"
    foreign = {h for lang, words in STUDY["headings"].items() if lang != case["language"] for h in words}
    # The model can put the first sentence after a short label such as "Recap: …".
    headings = (line.strip("#* :").casefold() for line in lines if line.startswith(("#", "**")))
    labels = (line.partition(":")[0].strip("#* ").casefold() for line in lines if ":" in line)
    if (any(label in foreign for label in labels)
            or any(part.strip() in foreign for heading in headings for part in re.split(r"[()]", heading))):
        yield "format: untranslated heading"
    for action in tasks or ():
        owner, *words = action["words"]
        # The other patterns allow word stems, but "Ana" must not match "Diana".
        matching = [item for item in items if re.search(rf"\b(?:{owner})\b", item, re.I)
                    and all(re.search(word, item, re.I) for word in words)]
        if not matching:
            yield "content: missing task, owner, recipient or deadline for " + owner
        elif action["time"] is None:
            if any(re.search(r"\d+:\d\d", item) for item in matching):
                yield "citation: time for an untimed note"
        elif not any(re.findall(r"\(((?:\d+:)?\d+:\d\d)\)", item) == [action["time"]] for item in matching):
            yield "citation: missing task time for " + action["words"][0]
    if case.get("anchors"):
        yield from anchor_problems(case["anchors"], lines)
        # Calls with these evidence checks contain speech alone. There is no untimed source for an assignment.
        if any(len(re.findall(rf"\({STAMP}\)", item)) != 1 for item in items):
            yield "citation: expected one source per task"
    if task == "summary" and case["lines"]:
        if not re.search(rf"\({STAMP}\)", text):
            yield "citation: missing transcript time"
        if any(len(group) > 1 for group in cited_times(text)) or re.search(rf"\({STAMP}\)\s*,?\s*\({STAMP}\)", text):
            yield "citation: grouped times"
    if case.get("scenario") in ("undated", "aside-undated") and re.search(r"\d", re.sub(r"\((?:\d+:)?\d+:\d\d\)", "", text)):
        yield "content: date without support"
    if unsupported_time(case, text):
        yield "citation: unsupported time"


def misses(case, task, text, finish):
    """Transparent spot checks. Keep every answer for human review, including passing ones."""
    problems = []
    if finish != "stop" or not text.strip():
        problems.append("format: unfinished or empty")
    for pattern in case["expect"][task]:
        if not re.search(pattern, text, re.IGNORECASE):
            problems.append("content: missing " + pattern)
    for pattern in case["reject"].get(task, []):
        if re.search(pattern, text, re.IGNORECASE):
            problems.append("content: unexpected " + pattern)
    if task == "title" and (len(text.split()) > STUDY["titleWords"] or len(text) > SUMMARY["title"]["maxChars"]
                            or "\n" in text or text.endswith(".") or text.startswith(('"', "“", "«"))):
        problems.append("format: title")
    if task in ("question", "fromSummary", "unknown", "both", "partial"):
        problems.extend(source_problems(case, task, text))
    if task in ("summary", "actions"):
        problems.extend(writing_problems(case, task, text))
    return problems


def arguments(run, port, model, cpus, profile):
    layers = 0 if profile.get("processor") else run["gpuLayers"]
    values = {"{model}": str(model), "{port}": str(port), "{gpuLayers}": str(layers), "{threads}": str(cpus)}
    args = [values.get(arg, arg) for arg in run["arguments"]]
    required = {"--offline", "--no-ui", "--no-slots", "--no-ui-mcp-proxy", "--no-mmproj"}
    if (ENDPOINT.scheme != "http" or ENDPOINT.hostname != "127.0.0.1" or args.count("--host") != 1
            or args[args.index("--host") + 1] != ENDPOINT.hostname or not required.issubset(args)):
        raise ValueError("an offline loopback server is required")
    if "cache" in profile:
        args += ["--flash-attn", "on", "--cache-type-k", profile["cache"], "--cache-type-v", profile["cache"]]
    if "lazyMode" in profile:
        mode = profile["lazyMode"]
        if mode not in ("auto", "on"):
            raise ValueError("unknown tensor loading policy")
        if "--lazy-mode" in args:
            args[args.index("--lazy-mode") + 1] = mode
        else:
            args += ["--lazy-mode", mode]
    if profile.get("processor"):
        extra = run["processorArguments"]
        if "repack" in profile:
            extra = [a for a in extra if a not in ("--repack", "--no-repack")]
            extra.append("--repack" if profile["repack"] else "--no-repack")
        args += extra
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
    if process.poll() is not None:
        raise ValueError(f"local server exited at startup with status {process.returncode}")
    raise ValueError("local server did not become ready before the startup limit")


class MemoryStop(ValueError):
    """A whole-study stop, distinct from a model failing its own checks."""


@lru_cache(maxsize=1)
def darwin_reader():
    """Read system counters directly without launching a process at every sample."""
    import ctypes as c

    class Swap(c.Structure):
        # xsw_usage from the macOS SDK's sys/sysctl.h.
        _fields_ = [("total", c.c_uint64), ("available", c.c_uint64), ("used", c.c_uint64),
                    ("page_size", c.c_uint32), ("encrypted", c.c_uint32)]

    sysctl = c.CDLL(None).sysctlbyname
    sysctl.argtypes = (c.c_char_p, c.c_void_p, c.POINTER(c.c_size_t), c.c_void_p, c.c_size_t)
    sysctl.restype = c.c_int

    def read(name, value):
        length = c.c_size_t(c.sizeof(value))
        if sysctl(name, c.byref(value), c.byref(length), None, 0) or length.value != c.sizeof(value):
            raise OSError
        return value

    def sample():
        return (read(b"kern.memorystatus_vm_pressure_level", c.c_int()).value,
                read(b"vm.swapusage", Swap()).used)

    return sample


def memory_sample():
    return darwin_reader()() if sys.platform == "darwin" else None


def checked_swap():
    try:
        sample = memory_sample()
    except (OSError, AttributeError):
        raise MemoryStop("Mac memory readings unavailable") from None
    if sample is None:
        return None
    pressure, used = sample
    if pressure != 1:  # macOS normal is 1, warning 2 and critical 4.
        raise MemoryStop("Mac memory pressure")
    return used


@contextmanager
def memory_guard(process, baseline):
    """Cover startup and blocked requests. Only the research server belongs to this run."""
    if baseline is None:
        yield
        return
    limits = STUDY["macMemory"]
    done = threading.Event()
    stopped = None

    def watch():
        nonlocal stopped
        try:
            while not done.wait(limits["pollSeconds"]):
                if checked_swap() - baseline >= limits["maxSwapGrowthBytes"]:
                    raise MemoryStop("Mac memory limit reached while swapping")
        except MemoryStop as reason:
            stopped = reason
            if process.poll() is None:
                process.kill()

    monitor = threading.Thread(target=watch, daemon=True)
    try:
        try:
            monitor.start()
            yield
        finally:
            done.set()
            if monitor.ident is not None:
                monitor.join()
    except TRIAL_ERRORS:
        # The probe or HTTP request can fail as a result of stopping the server.
        if stopped is None:
            raise
    if stopped is not None:
        raise stopped


@contextmanager
def server(program, run, model, cpus, profile):
    baseline = checked_swap()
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
    process = None
    try:
        process = subprocess.Popen([str(program), *args], cwd=program.parent, env=env,
                                   stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        with memory_guard(process, baseline):
            probe(port, process, run)
            yield port, process, time.monotonic() - started, key
    finally:
        if process is not None and process.poll() is None:
            try:
                process.terminate()
                process.wait(timeout=run.get("stopSeconds", STUDY["stopSeconds"]))
            except subprocess.TimeoutExpired:
                process.kill()
                process.wait()
            except KeyboardInterrupt:
                process.kill()
                process.wait()
                raise


def script_grammar(text, scripts):
    """Apply the local engine's script filter, including punctuation present in the input."""
    def point(code):
        return rf"\u{code:04X}" if code <= 0xFFFF else rf"\U{code:08X}"

    letters = {ord(c) for c in text if c.isalpha()}
    excluded = []
    for name in sorted(scripts):
        ranges = [tuple(int(end, 16) for end in pair.split("-")) for pair in scripts[name]]
        if not any(low <= c <= high for low, high in ranges for c in letters):
            excluded.extend(ranges)
    if not excluded:
        return None
    blocked = "".join(point(low) + "-" + point(high) for low, high in excluded)
    kept = "".join(point(c) for c in sorted(set(map(ord, text))) if any(low <= c <= high for low, high in excluded))
    return f"root ::= ([^{blocked}] | [{kept}])*" if kept else f"root ::= [^{blocked}]*"


def local_answer(data):
    """R6 and R28. Keep cut synthetic answers for inspection without scoring them as finished."""
    if not isinstance(data, dict) or data.get("status") not in ("completed", "incomplete") or not isinstance(data.get("output"), list):
        raise ValueError("invalid local response")
    messages = []
    finish = "stop"
    if data["status"] == "incomplete":
        details = data.get("incomplete_details")
        reason = details.get("reason") if isinstance(details, dict) else None
        finish = reason if reason in ("max_output_tokens", "context_limit", "time_limit", "indentation_limit") else "incomplete"
    for item in data["output"]:
        if not isinstance(item, dict):
            raise ValueError("invalid local output")
        if item.get("type") == "reasoning":
            continue
        if (item.get("type") != "message" or item.get("role") != "assistant"
                or item.get("status") not in ("completed", "incomplete")
                or item.get("phase") not in (None, "commentary", "final_answer") or not isinstance(item.get("content"), list)):
            raise ValueError("invalid local message")
        if item["status"] == "incomplete" and finish == "stop":
            finish = "incomplete"
        if item.get("phase") == "commentary":
            continue
        blocks = []
        for block in item["content"]:
            if not isinstance(block, dict) or block.get("type") != "output_text" or not isinstance(block.get("text"), str):
                raise ValueError("invalid local answer")
            blocks.append(block["text"])
        messages.append("".join(blocks))
    return "\n".join(messages).strip(), finish


def local_usage(data):
    """Use only valid counts from the bundled server for context checks and ranking."""
    usage = data.get("usage")
    if isinstance(usage, dict):
        prompt, output = usage.get("input_tokens"), usage.get("output_tokens")
        details = usage.get("input_tokens_details")
        if details is None or isinstance(details, dict):
            cached = (details or {}).get("cached_tokens")
            if (type(output) is int and output >= 0 and (prompt is None or type(prompt) is int and prompt >= 0)
                    and (cached is None or type(cached) is int and prompt is not None and 0 <= cached <= prompt)):
                return prompt, cached, output
    raise ValueError("invalid local token counts")


def post(port, system, user, profile, key):
    client = http.client.HTTPConnection(ENDPOINT.hostname, port, timeout=LOCAL["requestSeconds"])
    if LOCAL["protocol"] != "responses":
        raise ValueError("the local engine must use Responses")
    request = {"model": LOCAL["model"], "instructions": system, "input": user, "store": False}
    if grammar := script_grammar(system + "\n" + user, SCRIPTS):
        request["extra_params"] = {"grammar": grammar}
    if "temperature" in profile:
        request["temperature"] = profile["temperature"]
    try:
        client.request("POST", ENDPOINT.path + SUMMARY["openai"]["responsesPath"], body=json.dumps(request).encode(),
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
    """A snapshot of resident bytes, excluding some device allocations."""
    if sys.platform == "win32":
        return None
    try:
        value = subprocess.check_output(["ps", "-o", "rss=", "-p", str(pid)], text=True, stderr=subprocess.DEVNULL)
        return int(value) * 1024
    except (OSError, ValueError, subprocess.SubprocessError):
        return None


def failure_reason(error):
    # Never include server logs, headers or command lines.
    return str(error) if type(error) is ValueError else type(error).__name__


def breakdown(answers, field):
    result = {}
    for answer in answers:
        entry = result.setdefault(answer[field], {"passed": 0, "total": 0, "tokens": 0, "seconds": 0})
        entry["total"] += 1
        entry["passed"] += int(not answer["misses"])
        entry["tokens"] += answer["tokens"]
        entry["seconds"] += answer["seconds"]
    return result


def totals(answers):
    return {"passed": sum(not a["misses"] for a in answers), "total": len(answers),
            "tokens": sum(a["tokens"] for a in answers),
            "languages": breakdown(answers, "language"), "tasks": breakdown(answers, "task"),
            "affectedAnswers": {kind: sum(any(m.startswith(kind + ":") for m in a["misses"]) for a in answers)
                                for kind in ("content", "format", "citation")},
            "medianSeconds": statistics.median(a["seconds"] for a in answers) if answers else None,
            "wallSeconds": sum(a["seconds"] for a in answers),
            "sampledRssBytes": max((a["rssBytes"] for a in answers if a["rssBytes"] is not None), default=None)}


def comparison(trials):
    """Pool both running orders. A failed start or interrupted round disqualifies the whole pair."""
    groups = {}
    for trial in trials:
        groups.setdefault((trial["set"], trial["profile"]), []).append(trial)
    rows = []
    for (model, profile), group in groups.items():
        failures = sum("failure" in t for t in group)
        row = {"set": model, "profile": profile, "trials": len(group), "failedTrials": failures}
        if not failures:
            row["medianStartupSeconds"] = statistics.median(t["startupSeconds"] for t in group)
            first = [t["startupSeconds"] + t["answers"][0]["seconds"] for t in group if t["answers"]]
            ready = [t["readyRssBytes"] for t in group if t.get("readyRssBytes") is not None]
            row["medianStartupAndFirstSeconds"] = statistics.median(first) if first else None
            row["medianReadyRssBytes"] = statistics.median(ready) if ready else None
            row.update(totals([a for t in group for a in t["answers"]]))
        rows.append(row)
    return rows


def trial(model, pin, program, run, profile, cpus, rounds, suite):
    answers = []
    failure = {}
    startup = None
    ready_rss = None
    args = run.get("arguments", [])
    context = int(args[args.index("-c") + 1]) if "-c" in args else None
    try:
        with server(program, run, model, cpus, profile) as (port, process, startup, key):
            ready_rss = rss(process.pid)
            for index in range(rounds):
                for case, task, system, user in requests(profile, suite):
                    if process.poll() is not None:
                        raise ValueError("local server exited during trial")
                    start = time.monotonic()
                    data = post(port, system, user, profile, key)
                    seconds = time.monotonic() - start
                    text, finish = local_answer(data)
                    errors = misses(case, task, text, finish)
                    prompt_tokens, cached_tokens, tokens = local_usage(data)
                    if data.get("truncated"):
                        errors.append("format: server reported truncation")
                    if context and prompt_tokens is not None and prompt_tokens + tokens > context:
                        errors.append("format: context exceeded")
                    answers.append({"round": index + 1, "language": case["language"], "spoken": case.get("spoken", case["language"]), "task": task,
                                    "scenario": case.get("scenario", "pair" if "other" in case else "single"),
                                    "calls": 2 if "other" in case else 1, "transcriptCall": case.get("transcriptCall", 1),
                                    "misses": errors, "seconds": seconds, "rssBytes": rss(process.pid),
                                    "userChars": len(user), "promptTokens": prompt_tokens,
                                    "cachedTokens": cached_tokens,
                                    "finishReason": finish, "citedTimes": sum(map(len, cited_times(text))),
                                    "tokens": tokens, "text": text})
                    print(f"Answer {len(answers)} ({case['language']}, {task}, {seconds:.1f}s, {len(errors)} flags)",
                          file=sys.stderr, flush=True)
    except KeyboardInterrupt:
        failure.update(failure="interrupted", interrupted=True)
    except MemoryStop as reason:
        failure.update(failure=str(reason), memoryStopped=True)
    except TRIAL_ERRORS as error:
        failure["failure"] = failure_reason(error)
    return {**failure, "model": pin["name"], "sha256": pin["sha256"], "size": pin["size"], "startupSeconds": startup,
            "readyRssBytes": ready_rss,
            "temperature": profile.get("temperature", "server default"), "seed": "server default",
            **totals(answers), "answers": answers}


def encoded(result):
    return (json.dumps(result, ensure_ascii=False, indent=2) + "\n").encode("utf-8")


def checkpoint(path, result):
    with tempfile.NamedTemporaryFile(dir=path.parent, delete=False) as f:
        temp = Path(f.name)
    try:
        temp.write_bytes(encoded(result))
        temp.replace(path)
    finally:
        temp.unlink(missing_ok=True)


def run_trials(args):
    if args.rounds < 1:
        raise ValueError("at least one round is required")
    output = getattr(args, "output", None)
    if output:
        output = output.resolve()
        if output.suffix != ".json" or (ROOT / "_prive").resolve() not in output.parents:
            raise ValueError("choose a JSON report in _prive")
        output.parent.mkdir(parents=True, exist_ok=True)
    models = candidates()
    program, run, digest = server_files(args.server_dir.resolve())
    cpus = threads()
    sets = args.set or [shipped()]
    for name in sets:
        verify(args.models / models[name]["name"], models[name])
    study = hashlib.sha256(Path(__file__).read_bytes())
    study.update(json.dumps([STUDY, SUMMARY, config("ask"), SCRIPTS, run], sort_keys=True).encode())
    alternate = getattr(args, "alternate", False)
    result = {"date": datetime.datetime.now(datetime.timezone.utc).isoformat(), "platform": sys.platform,
              "architecture": platform.machine(), "threads": cpus, "serverSha256": digest, "rounds": args.rounds,
              "suite": args.suite, "alternate": alternate, "studySha256": study.hexdigest(), "scriptFilter": True,
              "trials": []}
    grid = [(name, profile) for name in sets for profile in args.profile or ["shipped"]]
    starts = args.rounds if alternate else 1
    for index in range(starts):
        order = grid if index % 2 == 0 else reversed(grid)
        for name, profile in order:
            pin = models[name]
            print(f"Testing {name} ({profile})", file=sys.stderr, flush=True)
            try:
                measured = trial((args.models / pin["name"]).resolve(), pin, program, run,
                                 STUDY["profiles"][profile], cpus, 1 if alternate else args.rounds, args.suite)
            except KeyboardInterrupt:
                measured = {"model": pin["name"], "sha256": pin["sha256"], "failure": "interrupted", "interrupted": True}
            except TRIAL_ERRORS as error:
                measured = {"model": pin["name"], "sha256": pin["sha256"], "failure": failure_reason(error)}
            if alternate:
                measured["round"] = index + 1
                for answer in measured.get("answers", []):
                    answer["round"] = index + 1
            measured["set"] = name
            measured["profile"] = profile
            result["trials"].append(measured)
            if measured.get("interrupted"):
                result["interrupted"] = True
            elif measured.get("memoryStopped"):
                result["memoryStopped"] = True
            elif len(result["trials"]) == len(grid) * starts:
                result["comparison"] = comparison(result["trials"])
            if output:
                checkpoint(output, result)
            if result.get("interrupted"):
                print("Interrupted. No further trials will start.", file=sys.stderr)
                return result
            if result.get("memoryStopped"):
                print(f"{measured['failure']}. No further trials will start.", file=sys.stderr)
                return result
            if "failure" in measured:
                print(f"Trial failed: {measured['failure']}", file=sys.stderr)
            else:
                print(f"{measured['passed']}/{measured['total']} checks passed, {measured['wallSeconds']:.1f}s", file=sys.stderr)
    return result


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--server-dir", type=Path, required=True, help="Folder of the pinned server and its libraries")
    parser.add_argument("--models", type=Path, required=True, help="Folder containing the downloaded model sets")
    parser.add_argument("--set", action="append", choices=sorted(candidates()), help="Repeat to compare, default is Delia's current model")
    parser.add_argument("--profile", action="append", choices=sorted(STUDY["profiles"]), help="Repeat to compare, default is shipped")
    parser.add_argument("--rounds", type=int, default=STUDY["rounds"])
    parser.add_argument("--alternate", action="store_true", help="Start fresh each round and reverse trial order every other round")
    parser.add_argument("--suite", choices=("standard", "writing", "questions", "combined", "followups",
                                            "languages", "notes", "commitments", "summaries", "discussion", "all",
                                            "written-summaries", "handoff", "long", "recall"),
                        default="standard", help="All runs the short suites. Select handoff, long or recall separately.")
    parser.add_argument("--output", type=Path, help="Save a UTF-8 JSON report under _prive after each trial")
    args = parser.parse_args()
    try:
        result = run_trials(args)
    except TRIAL_ERRORS as error:
        parser.error(str(error))
    if not args.output:
        sys.stdout.buffer.write(encoded(result))
    if result.get("interrupted"):
        raise SystemExit(130)
    if any("failure" in trial for trial in result["trials"]):
        raise SystemExit(1)


if __name__ == "__main__":
    main()
