"""The evidence command: checks the Mac transcription evidence index (docs/platforms/mac.md, "System-stage decision";
docs/development/hardware-tests.md). Every artifact must be a file inside the index's folder with its SHA-256, every
workload's metrics must meet its gate, and the decision must be the ruled engine and the accepted diarizer. The
decision is accepted when every workload passed, provisional while only the owner's workloads are not run, and any
other index is invalid. Each check raises EvidenceError with a fixed code, never an assert, so python -O removes none."""
import hashlib
import json
import math
import re
from datetime import date
from pathlib import Path

from . import energy

CONFIG = Path(__file__).resolve().parents[2] / "shared" / "config"

# The ruled engine and diarizer: Parakeet Ultra for every language, Russian included, and sherpa-onnx pyannote + CAM++.
VARIANT, RUSSIAN, DIARIZER_SET = "ultra", "parakeet", "diarizer-pyannote3-campplus"
EIGHT_GB = 8 * 1024 ** 3
MINIMUM_AGE_DAYS = 14
# The owner's only authorized age exception (docs/architecture/dependencies.md).
AGE_EXCEPTIONS = {"FluidAudio 0.18.2"}
# The only measured miss accepted as a limitation, by ruling: extra persons on the real boundary meeting.
WAIVABLE = {("real-boundary", "speaker-count")}

AGENT = {"two-voices", "ami", "held-out", "real-boundary", "cross-parts", "overlap", "https", "live-file", "live-hidden",
         "live-catch-up", "english-ready", "russian-ready", "scale-2h", "quiet", "memory"}
# Workloads that need the owner's hands, devices or sudo; only these may be not run, and only provisionally.
OWNER = {"live-both", "short-stop", "app-check", "english-energy", "russian-energy", "capture-energy", "hidden-energy",
         "memory-8gb", "macos-26"}
KINDS = AGENT | OWNER
PRIVATE = re.compile(r"/Users/|/home/|://|~/")


class EvidenceError(ValueError):
    pass


def require(value, code):
    if not value:
        raise EvidenceError(code)


def obj(value, keys, optional=()):
    require(type(value) is dict and set(keys) <= value.keys() <= set(keys) | set(optional), "schema")
    return value


def number(value, minimum=0, maximum=None):
    require(type(value) in (int, float) and math.isfinite(value) and value >= minimum and (maximum is None or value <= maximum), "number")
    return value


def integer(value, minimum=0, maximum=None):
    require(type(value) is int and value >= minimum and (maximum is None or value <= maximum), "integer")
    return value


def true(m, *keys, code="gate"):
    require(all(m[k] is True for k in keys), code)


def zero(m, *keys, code="gate"):
    for k in keys:
        require(integer(m[k]) == 0, code)


def text(value, code):
    require(type(value) is str and value.strip(), code)


def digest(value):
    require(type(value) is str and re.fullmatch("[0-9a-f]{64}", value), "digest")


def _unique(pairs):
    out = {}
    for k, v in pairs:
        require(k not in out, "duplicate-key")
        out[k] = v
    return out


def _constant(_):
    raise EvidenceError("nonfinite")


def read(path):
    """The JSON at path, refusing a repeated key, NaN and infinities."""
    return json.loads(Path(path).read_text(encoding="utf-8"), object_pairs_hook=_unique, parse_constant=_constant)


def limits(config=CONFIG):
    """The gates' limits from the shared configuration the bench and the app read."""
    try:
        t, b = read(config / "transcription-mac.json"), read(config / "transcription-bench-mac.json")
        s, c, speech = read(config / "sherpa-diarizer-mac.json"), read(config / "mac-capture-checks.json"), read(config / "speech.json")
        # The diarizer's gates, which apps/mac/Packages/DeliaKit/Tests/DeliaSpeechTests/SherpaGateTests.swift reads and
        # checks the same way: each share a number in 0...1, the people a positive whole number an Int holds, 4.0 read as
        # 4 as Swift's JSONDecoder reads it; never a boolean, a string or a fraction.
        g = t["diarizerGates"]
        minimum = number(g["minSoloSeconds"])
        require(minimum > 0, "config")
        people = g["meetingPeople"]
        people = int(people) if type(people) is float and people.is_integer() else people
        return dict(
            variant=t["variant"], diarizerSet=t["diarizerSet"], diarizerAccepted=t["diarizerAccepted"], printFingerprint=t["fingerprint"],
            sherpaVersion=s["version"], partSeconds=t["diarization"]["partSeconds"], linkSimilarity=t["diarization"]["linkSimilarity"],
            minSoloSeconds=minimum, fullSoloSeconds=number(g["fullSoloSeconds"], minimum), maxFalseShare=number(g["maxFalseShare"], 0, 1),
            liveLatency=t["live"]["maximumLatencySeconds"], keepSeconds=t["live"]["keepSeconds"], scaleSeconds=t["measurement"]["scaleSeconds"],
            recordSeconds=b["recordSeconds"], hiddenSeconds=b["hiddenSeconds"], catchUpTrials=2 * len(b["catchUpPositions"]),
            stopLimitMs=b["stopLimitMs"], quietSeconds=b["quietSeconds"], quietWakeups=b["quietMaximumWakeups"],
            quietCpuSeconds=b["quietMaximumCpuSeconds"], openSeconds=b["scaleOpenTargetSeconds"], uncertainty=b["maximumUncertaintyWhPerHour"],
            regression=b["regressionAllowance"], headers=c["scaleNotes"], listSeconds=c["scaleSeconds"], energyRuns=speech["energy"]["runs"],
            twoVoicesCorrect=number(g["twoVoicesCorrect"], 0, 1), meetingCorrect=number(g["meetingCorrect"], 0, 1),
            meetingPeople=integer(people, 1, 2 ** 63 - 1), crossPartsCorrect=number(g["crossPartsCorrect"], 0, 1))
    except (OSError, KeyError, TypeError, ValueError) as e:
        raise EvidenceError("config") from e


def _ticks(value):
    seconds = number(value, 0, (2**53 - 1) / 100)
    count = round(seconds * 100)
    require(count / 100 == seconds, "speaker-grid")
    return count


def _speaker_ticks(row, limits):
    """The Swift gate uses 10 ms ticks. Keep the exact boundaries when testing a share."""
    fields = ("singleSeconds", "detectedSeconds", "rightSeconds")
    obj(row, fields)
    single, detected, right = (_ticks(row[field]) for field in fields)
    require(right <= detected <= single, "speaker-coverage")
    if single / 100 >= limits["minSoloSeconds"]:
        require(right > 0 and detected / single >= limits["meetingCorrect"], "speaker-coverage")
        if single / 100 >= limits["fullSoloSeconds"]:
            require(right / single >= limits["meetingCorrect"], "speaker-coverage")
    return single, right


def _diarized(kind, m, l, waive):
    extra = ["recordSeconds", "partSeconds"] if kind == "real-boundary" else []
    obj(m, ["people", "persons", "correct", "rawPersons", "rawCorrect", "mixed", "overlapSeconds", "overlapFoundSeconds",
            "speakerCoverage", "falseSeconds", "falseOverlapSeconds"] + extra)
    for k in ("people", "persons", "rawPersons", "mixed"):
        integer(m[k])
    for k in ("correct", "rawCorrect"):
        number(m[k], 0, 1)
    number(m["overlapFoundSeconds"], 0, number(m["overlapSeconds"]))
    rows = m["speakerCoverage"]
    require(type(rows) is list and len(rows) == m["people"], "speaker-coverage")
    scores = [_speaker_ticks(row, l) for row in rows]
    single = sum(duration for duration, _ in scores)
    require(single > 0 and sum(correct for _, correct in scores) / single == m["correct"], "speaker-coverage")
    worst = max(_ticks(m["falseSeconds"]), _ticks(m["falseOverlapSeconds"]))
    require(worst / single <= l["maxFalseShare"], "false-speech")
    if kind == "two-voices":
        require(m["people"] == 2 and m["persons"] == 2, "speaker-count")
        number(m["correct"], l["twoVoicesCorrect"], 1)
        return
    require(m["people"] >= l["meetingPeople"], "speaker-count")
    number(m["correct"], l["meetingCorrect"], 1)
    if not m["people"] <= m["persons"] <= m["people"] + 1:
        require(m["persons"] > m["people"] + 1 and waive("speaker-count"), "speaker-count")
    if extra:
        require(m["partSeconds"] == l["partSeconds"] and number(m["recordSeconds"]) > m["partSeconds"], "real-boundary")


def _live(m, l):
    obj(m, ["recordSeconds", "droppedSamples", "unrecoveredBlankSamples", "sources"])
    number(m["recordSeconds"], 1)
    zero(m, "droppedSamples", code="dropped")
    integer(m["unrecoveredBlankSamples"])
    sources = m["sources"]
    require(type(sources) is list and all(type(s) is dict for s in sources), "sources")
    require(sorted(str(s.get("source")) for s in sources) == ["microphone", "system"], "sources")
    for s in m["sources"]:
        obj(s, ["source", "referenceWords", "matched", "p95WithOmissions", "maximumSeconds"])
        integer(s["matched"], 0, integer(s["referenceWords"], 1))
        number(s["maximumSeconds"])
        number(s["p95WithOmissions"], 0, l["liveLatency"])


def _energy(m, l):
    obj(m, ["runs", "regressionRatio", "regressionReason"])
    require(type(m["runs"]) is list and len(m["runs"]) == l["energyRuns"], "energy-runs")
    for r in m["runs"]:
        obj(r, ["number", "power", "recordSeconds", "sampleSeconds", "baselineSeconds", "terminalSample", "processSamples", "exitCode",
                "cpuJ", "gpuJ", "aneJ", "baselineCpuJ", "baselineGpuJ", "baselineAneJ"])
        require(r["power"] == "battery" and r["terminalSample"] is True and r["exitCode"] == 0 and type(r["exitCode"]) is int, "energy-capture")
        number(r["recordSeconds"], l["recordSeconds"])
        for k in ("sampleSeconds", "baselineSeconds", "processSamples"):
            number(r[k], 1)
        for k in ("cpuJ", "gpuJ", "aneJ", "baselineCpuJ", "baselineGpuJ", "baselineAneJ"):
            number(r[k], -math.inf)
    require(sorted(r["number"] for r in m["runs"]) == list(range(1, l["energyRuns"] + 1)), "energy-run-ids")
    require(type(m["regressionReason"]) is str, "schema")
    require(number(m["regressionRatio"]) <= 1 + l["regression"] or m["regressionReason"].strip(), "energy-regression")


def metrics(kind, m, l, waive):
    """Raise unless one workload's metrics meet its gate; waive(code) accepts a ruled limitation."""
    if kind in {"two-voices", "ami", "held-out", "real-boundary"}:
        _diarized(kind, m, l, waive)
    elif kind == "cross-parts":
        obj(m, ["englishCorrect", "readersOnePersonEach", "russianInEnglishSeconds", "fingerprint", "linkSimilarity", "passingFrom", "passingTo"])
        number(m["englishCorrect"], l["crossPartsCorrect"], 1)
        true(m, "readersOnePersonEach")
        require(number(m["russianInEnglishSeconds"]) == 0, "gate")
        digest(m["fingerprint"])
        require(m["fingerprint"] == l["printFingerprint"], "print-fingerprint")
        # calibrated: the configured link similarity lies strictly inside a range of link similarities that all passed
        require(number(m["passingFrom"], 0, 1) < m["linkSimilarity"] == l["linkSimilarity"] < number(m["passingTo"], 0, 1), "link-calibration")
    elif kind == "overlap":
        obj(m, ["untrimmed", "temporalFallback", "emptyPart", "inferenceFailureFatal"])
        true(m, *m)
    elif kind == "https":
        obj(m, ["bytes", "sha256Verified"])
        integer(m["bytes"], 1)
        true(m, "sha256Verified")
    elif kind in {"live-file", "live-both"}:
        _live(m, l)
    elif kind == "live-hidden":
        obj(m, ["recordSeconds", "sources", "liveLoads", "liveDecodes", "liveReads", "liveTimerWakes", "publications", "completeWAVs",
                "identicalWAVs", "tailSeconds"])
        number(m["recordSeconds"], l["recordSeconds"])
        require(integer(m["sources"]) == 2, "sources")
        zero(m, "liveLoads", "liveDecodes", "liveReads", "liveTimerWakes", "publications", code="hidden-work")
        true(m, "completeWAVs", "identicalWAVs", code="hidden-wavs")
        number(m["tailSeconds"], l["keepSeconds"], l["keepSeconds"])
    elif kind == "live-catch-up":
        obj(m, ["trials", "firstLineP95Seconds", "bothSourcesP95Seconds", "firstSuccessfulDecodePublishes", "waitedForPause", "reloaded",
                "resident", "latePublications", "hiddenSeconds", "cases", "casesPassed"])
        integer(m["trials"], l["catchUpTrials"])
        number(m["bothSourcesP95Seconds"], number(m["firstLineP95Seconds"]))
        require(m["firstSuccessfulDecodePublishes"] is True and m["waitedForPause"] is False, "catch-up-delay")
        true(m, "reloaded", "resident", code="catch-up-load-state")
        zero(m, "latePublications", code="late-publication")
        number(m["hiddenSeconds"], l["hiddenSeconds"])
        integer(m["cases"], 1)
        true(m, "casesPassed")
    elif kind in {"english-ready", "russian-ready"}:
        obj(m, ["recordSeconds", "sources", "admissionToReadySeconds", "ready", "audioKept", "people", "engineReleasedBeforeDiarizer", "utilityOnly"])
        number(m["recordSeconds"], l["recordSeconds"])
        number(m["admissionToReadySeconds"])
        require(integer(m["sources"]) == 2 and integer(m["people"]) >= 1, "ready")
        true(m, "ready", "audioKept", "engineReleasedBeforeDiarizer", "utilityOnly", code="ready")
    elif kind == "scale-2h":
        obj(m, ["recordSeconds", "ready", "audioKept", "engineReleasedBeforeDiarizer", "coldOpenSeconds", "warmOpenSeconds", "headers", "listSeconds"])
        number(m["recordSeconds"], l["scaleSeconds"])
        true(m, "ready", "audioKept", "engineReleasedBeforeDiarizer", code="scale")
        number(m["coldOpenSeconds"], 0, l["openSeconds"])
        number(m["warmOpenSeconds"], 0, l["openSeconds"])
        integer(m["headers"], l["headers"])
        number(m["listSeconds"], 0, l["listSeconds"])
    elif kind == "quiet":
        obj(m, ["seconds", "wakeups", "cpuSeconds", "modelsHeld"])
        number(m["seconds"], l["quietSeconds"])
        integer(m["wakeups"], 0, l["quietWakeups"])
        number(m["cpuSeconds"], 0, l["quietCpuSeconds"])
        zero(m, "modelsHeld", code="idle")
    elif kind in {"memory", "memory-8gb"}:
        obj(m, ["ramBytes", "peakBytes", "swapDeltaBytes", "exclusiveResidency", "ready"])
        integer(m["ramBytes"], 1, EIGHT_GB if kind == "memory-8gb" else None)
        integer(m["peakBytes"], 1)
        zero(m, "swapDeltaBytes", code="swap")
        true(m, "exclusiveResidency", "ready", code="residency")
    elif kind == "short-stop":
        obj(m, ["cutoffErrorMs", "sources", "latePublications", "ready", "wavsAtCutoff"])
        number(m["cutoffErrorMs"], 0, l["stopLimitMs"])
        require(integer(m["sources"]) == 2, "stop")
        zero(m, "latePublications", code="stop")
        true(m, "ready", "wavsAtCutoff", code="stop")
    elif kind == "app-check":
        obj(m, ["clickToReadySeconds", "noteEndErrorMs", "quietSeconds", "wakeups", "cpuSeconds"])
        number(m["clickToReadySeconds"])
        number(m["noteEndErrorMs"], 0, l["stopLimitMs"])
        number(m["quietSeconds"], l["quietSeconds"])
        integer(m["wakeups"], 0, l["quietWakeups"])
        number(m["cpuSeconds"], 0, l["quietCpuSeconds"])
    elif kind in {"english-energy", "russian-energy", "capture-energy"}:
        _energy(m, l)
    elif kind == "hidden-energy":
        obj(m, ["differencesWhPerHour"])
        d = m["differencesWhPerHour"]
        require(type(d) is list and all(type(x) in (int, float) for x in d), "number")
        require(energy.hidden_verdict(d, l["uncertainty"])[0] == "matches-recording-alone", "hidden-energy")
    elif kind == "macos-26":
        obj(m, ["os", "checkAll", "systemGates"])
        require(type(m["os"]) is str and re.fullmatch(r"26(\.\d+)*", m["os"]), "os")
        true(m, "checkAll", "systemGates")
    else:
        raise EvidenceError("unknown-kind")


def _artifact(root, a):
    obj(a, ["path", "sha256"])
    digest(a["sha256"])
    require(type(a["path"]) is str and a["path"], "path")
    relative = Path(a["path"])
    # The anchor, not is_absolute: on Windows "/etc/hosts" and "C:x" are not absolute, yet leave the root.
    require(not relative.anchor and ".." not in relative.parts, "path")
    path = root / relative
    require(not path.is_symlink(), "path")
    try:
        resolved = path.resolve(strict=True)
        require(resolved.is_relative_to(root.resolve()) and resolved.is_file(), "path")
        require(hashlib.sha256(resolved.read_bytes()).hexdigest() == a["sha256"], "artifact-digest")
    except OSError as e:
        raise EvidenceError("artifact-missing") from e


def _decision(d, l):
    obj(d, ["variant", "russian", "diarizerSet", "diarizerVersion", "diarizerAccepted", "printFingerprint"])
    require(d == dict(variant=VARIANT, russian=RUSSIAN, diarizerSet=DIARIZER_SET, diarizerVersion=l["sherpaVersion"], diarizerAccepted=True,
                      printFingerprint=l["printFingerprint"]), "decision")
    require(l["variant"] == VARIANT and l["diarizerSet"] == DIARIZER_SET and l["diarizerAccepted"] is True, "decision")


def _eligibility(e):
    obj(e, ["checked", "artifacts"])
    try:
        checked = date.fromisoformat(e["checked"])
        require(type(e["artifacts"]) is list and e["artifacts"], "no-models")
        for a in e["artifacts"]:
            obj(a, ["name", "published", "stable"], ["exception"])
            text(a["name"], "schema")
            require(a["stable"] is True, "beta")
            if "exception" in a:
                text(a["exception"], "exception")
                require(a["name"] in AGE_EXCEPTIONS, "exception")
            else:
                require((checked - date.fromisoformat(a["published"])).days >= MINIMUM_AGE_DAYS, "model-age")
    except (TypeError, ValueError) as error:
        if isinstance(error, EvidenceError):
            raise
        raise EvidenceError("date") from error


def assess(root, index, l):
    """{decision: accepted or provisional, pending: owner workloads not run, limitations: ruled misses accepted}; raises on
    anything else."""
    root = Path(root)
    require(not PRIVATE.search(json.dumps(index)), "private-text")
    obj(index, ["schema", "implementationSHA", "codeFingerprint", "configFingerprint", "modelFingerprint", "decision", "eligibility",
                "hardware", "measurements"], ["equivalentSHAs", "limitations"])
    require(index["schema"] == 3 and type(index["schema"]) is int, "schema-version")
    require(type(index["implementationSHA"]) is str and re.fullmatch("[0-9a-f]{40}", index["implementationSHA"]), "sha")
    for k in ("codeFingerprint", "configFingerprint", "modelFingerprint"):
        digest(index[k])
    _decision(index["decision"], l)
    _eligibility(index["eligibility"])
    obj(index["hardware"], ["chip", "os", "ramBytes"])
    text(index["hardware"]["chip"], "hardware")
    text(index["hardware"]["os"], "hardware")
    integer(index["hardware"]["ramBytes"], 1)
    equivalent = index.get("equivalentSHAs", {})
    require(type(equivalent) is dict and all(type(v) is str and v.strip() for v in equivalent.values()), "stale-sha")
    waivers = index.get("limitations", {})
    require(type(waivers) is dict and all(type(v) is dict for v in waivers.values()), "limitation")
    for kind, codes in waivers.items():
        for code, reason in codes.items():
            require((kind, code) in WAIVABLE, "limitation")
            text(reason, "limitation")

    rows = index["measurements"]
    require(type(rows) is list and all(type(r) is dict for r in rows), "workloads")
    kinds = [r.get("kind") for r in rows]
    require(all(type(k) is str for k in kinds), "workloads")
    require(len(kinds) == len(set(kinds)) and set(kinds) == KINDS, "workloads")
    pending, used, cited = [], set(), set()
    for row in rows:
        kind = row["kind"]
        if row.get("status") == "not-run":
            obj(row, ["kind", "status", "reason"])
            require(kind in OWNER, "agent-gate-not-run")
            text(row["reason"], "reason")
            pending.append(kind)
            continue
        require(row.get("status") != "fail", "failed")
        obj(row, ["kind", "status", "testedSHA", "codeFingerprint", "configFingerprint", "modelFingerprint", "artifacts", "metrics"])
        require(row["status"] == "pass", "status")
        require(type(row["testedSHA"]) is str and re.fullmatch("[0-9a-f]{40}", row["testedSHA"]), "sha")
        for k in ("codeFingerprint", "configFingerprint", "modelFingerprint"):
            digest(row[k])
        require(row["modelFingerprint"] == index["modelFingerprint"], "model-fingerprint")
        if row["testedSHA"] == index["implementationSHA"]:
            require(row["codeFingerprint"] == index["codeFingerprint"] and row["configFingerprint"] == index["configFingerprint"], "fingerprint")
        else:
            # an older measured SHA counts only with the documented reason it is equivalent for this workload
            require(row["testedSHA"] in equivalent, "stale-sha")
            cited.add(row["testedSHA"])
        require(type(row["artifacts"]) is list and row["artifacts"], "artifacts")
        for a in row["artifacts"]:
            _artifact(root, a)

        def waive(code, kind=kind):
            if code in waivers.get(kind, {}):
                used.add((kind, code))
                return True
            return False

        require(type(row["metrics"]) is dict, "schema")
        metrics(kind, row["metrics"], l, waive)
    require(cited == set(equivalent), "unused-equivalence")
    limitations = sorted(f"{kind} {code}" for kind, codes in waivers.items() for code in codes)
    require(used == {(kind, code) for kind, codes in waivers.items() for code in codes}, "unused-limitation")
    return dict(decision="provisional" if pending else "accepted", pending=sorted(pending), limitations=limitations)


def validate(root, index, l):
    """Raise unless the evidence accepts the system stage: a provisional decision is not an acceptance."""
    require(assess(root, index, l)["decision"] == "accepted", "incomplete")


def command(index_path, config):
    """(stdout lines, error lines) of the evidence command, which fails on any error line; the artifacts are relative to
    the index's folder. Only fixed codes are printed, never a path or raw error."""
    try:
        result = assess(Path(index_path).parent, read(index_path), limits(config))
    except EvidenceError as e:
        return [], [f"transcription evidence invalid: {e.args[0]}"]
    except ValueError:
        return [], ["transcription evidence invalid: json"]
    except OSError:
        return [], ["transcription evidence invalid: index-unreadable"]
    out = [f"transcription evidence: {result['decision']}"] + [f"accepted limitation: {x}" for x in result["limitations"]]
    if result["pending"]:
        return out + ["owner-pending: " + ", ".join(result["pending"])], ["transcription evidence is not accepted: owner runs are pending"]
    return out, []
