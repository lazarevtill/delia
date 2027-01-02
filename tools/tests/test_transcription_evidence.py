import copy
import hashlib
import io
import json
import sys
import tempfile
import unittest
from contextlib import redirect_stderr, redirect_stdout
from pathlib import Path

TOOLS = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(TOOLS))

import delia  # noqa: E402
from delialib import transcription_evidence as evidence  # noqa: E402
from delialib.transcription_evidence import EvidenceError  # noqa: E402

SHA, OLD = "b" * 40, "c" * 40
FP = "a" * 64


def passing_metrics(kind, limits):
    """Each workload's metrics exactly at its gate: the scores the evidence must still accept."""
    l = limits
    def coverage(people, correct):
        return [dict(singleSeconds=100, detectedSeconds=100, rightSeconds=100 * correct) for _ in range(people)]

    meeting = dict(people=l["meetingPeople"], persons=l["meetingPeople"] + 1, correct=l["meetingCorrect"], rawPersons=7, rawCorrect=0.8, mixed=1,
                   overlapSeconds=2, overlapFoundSeconds=2, falseSeconds=0, falseOverlapSeconds=0, speakerCoverage=coverage(l["meetingPeople"], l["meetingCorrect"]))
    live = dict(recordSeconds=47, droppedSamples=0, unrecoveredBlankSamples=0, sources=[
        dict(source=s, referenceWords=126, matched=120, p95WithOmissions=l["liveLatency"], maximumSeconds=7) for s in ("microphone", "system")])
    ready = dict(recordSeconds=l["recordSeconds"], sources=2, admissionToReadySeconds=1200, ready=True, audioKept=True, people=9,
                 engineReleasedBeforeDiarizer=True, utilityOnly=True)
    memory = dict(ramBytes=16 * 1024 ** 3, peakBytes=600 * 1024 ** 2, swapDeltaBytes=0, exclusiveResidency=True, ready=True)
    run = dict(power="battery", recordSeconds=l["recordSeconds"], sampleSeconds=90, baselineSeconds=60, terminalSample=True, processSamples=90,
               exitCode=0, cpuJ=100, gpuJ=50, aneJ=50, baselineCpuJ=10, baselineGpuJ=1, baselineAneJ=0)
    return {
        "two-voices": dict(meeting, people=2, persons=2, correct=l["twoVoicesCorrect"], speakerCoverage=coverage(2, l["twoVoicesCorrect"])),
        "ami": meeting,
        "held-out": meeting,
        "real-boundary": dict(meeting, recordSeconds=l["partSeconds"] + 0.01, partSeconds=l["partSeconds"]),
        "cross-parts": dict(englishCorrect=l["crossPartsCorrect"], readersOnePersonEach=True, russianInEnglishSeconds=0, fingerprint=l["printFingerprint"],
                            linkSimilarity=l["linkSimilarity"], passingFrom=0.2, passingTo=0.7),
        "overlap": dict(untrimmed=True, temporalFallback=True, emptyPart=True, inferenceFailureFatal=True),
        "https": dict(bytes=243, sha256Verified=True),
        "live-file": live,
        "live-both": live,
        "live-hidden": dict(recordSeconds=l["recordSeconds"], sources=2, liveLoads=0, liveDecodes=0, liveReads=0, liveTimerWakes=0,
                            publications=0, completeWAVs=True, identicalWAVs=True, tailSeconds=l["keepSeconds"]),
        "live-catch-up": dict(trials=l["catchUpTrials"], firstLineP95Seconds=0.3, bothSourcesP95Seconds=0.3, firstSuccessfulDecodePublishes=True,
                              waitedForPause=False, reloaded=True, resident=True, latePublications=0, hiddenSeconds=l["hiddenSeconds"],
                              cases=6, casesPassed=True),
        "english-ready": ready,
        "russian-ready": ready,
        "scale-2h": dict(recordSeconds=l["scaleSeconds"], ready=True, audioKept=True, engineReleasedBeforeDiarizer=True,
                         coldOpenSeconds=l["openSeconds"], warmOpenSeconds=l["openSeconds"], headers=l["headers"], listSeconds=l["listSeconds"]),
        "quiet": dict(seconds=l["quietSeconds"], wakeups=l["quietWakeups"], cpuSeconds=l["quietCpuSeconds"], modelsHeld=0),
        "memory": memory,
        "memory-8gb": dict(memory, ramBytes=8 * 1024 ** 3),
        "short-stop": dict(cutoffErrorMs=l["stopLimitMs"], sources=2, latePublications=0, ready=True, wavsAtCutoff=True),
        "app-check": dict(clickToReadySeconds=12, noteEndErrorMs=l["stopLimitMs"], quietSeconds=l["quietSeconds"], wakeups=l["quietWakeups"],
                          cpuSeconds=l["quietCpuSeconds"]),
        "english-energy": dict(runs=[dict(run, number=n) for n in range(1, l["energyRuns"] + 1)], regressionRatio=1 + l["regression"], regressionReason=""),
        "hidden-energy": dict(differencesWhPerHour=[0.01, -0.01, 0.0]),
        "macos-26": dict(os="26.0", checkAll=True, systemGates=True),
    }


class TranscriptionEvidence(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.root = Path(temp.name)
        (self.root / "result.json").write_text("observed")
        self.artifact = {"path": "result.json", "sha256": hashlib.sha256(b"observed").hexdigest()}
        self.limits = evidence.limits()
        metrics = passing_metrics("", self.limits)
        metrics["russian-energy"] = metrics["capture-energy"] = metrics["english-energy"]
        self.assertEqual(set(metrics), evidence.KINDS)
        self.index = dict(
            schema=3, implementationSHA=SHA, codeFingerprint=FP, configFingerprint=FP, modelFingerprint=FP,
            decision=dict(variant="ultra", russian="parakeet", diarizerSet="diarizer-pyannote3-campplus",
                          diarizerVersion=self.limits["sherpaVersion"], diarizerAccepted=True, printFingerprint=self.limits["printFingerprint"]),
            eligibility=dict(checked="2026-11-08", artifacts=[dict(name="sherpa-onnx 2.0.0", published="2026-10-23", stable=True),
                                                              dict(name="FluidAudio 0.18.2", published="2026-11-01", stable=True,
                                                                   exception="owner-authorized")]),
            hardware=dict(chip="Apple M3", os="27.0.1", ramBytes=16 * 1024 ** 3),
            measurements=[self.row(kind, m) for kind, m in sorted(metrics.items())])

    def row(self, kind, metrics, sha=SHA):
        return dict(kind=kind, status="pass", testedSHA=sha, codeFingerprint=FP, configFingerprint=FP, modelFingerprint=FP,
                    artifacts=[dict(self.artifact)], metrics=copy.deepcopy(metrics))

    def at(self, index, kind):
        return next(r for r in index["measurements"] if r["kind"] == kind)

    def rejects(self, index, code=None):
        with self.assertRaises(EvidenceError) as caught:
            evidence.validate(self.root, index, self.limits)
        if code:
            self.assertEqual(caught.exception.args[0], code)

    def mutated(self, kind, **changes):
        bad = copy.deepcopy(self.index)
        self.at(bad, kind)["metrics"].update(changes)
        return bad

    def owner_pending(self):
        index = copy.deepcopy(self.index)
        index["measurements"] = [r if r["kind"] not in evidence.OWNER else dict(kind=r["kind"], status="not-run", reason="owner-pending: needs a microphone")
                                 for r in index["measurements"]]
        return index

    def test_every_workload_exactly_at_its_gate_is_accepted(self):
        self.assertEqual(evidence.assess(self.root, self.index, self.limits), dict(decision="accepted", pending=[], limitations=[]))
        evidence.validate(self.root, self.index, self.limits)

    def test_every_missing_or_repeated_workload_rejects(self):
        for i in range(len(self.index["measurements"])):
            bad = copy.deepcopy(self.index)
            del bad["measurements"][i]
            self.rejects(bad, "workloads")
        bad = copy.deepcopy(self.index)
        bad["measurements"].append(copy.deepcopy(bad["measurements"][0]))
        self.rejects(bad, "workloads")
        bad["measurements"] = []
        self.rejects(bad, "workloads")

    def test_owner_runs_not_run_make_the_decision_provisional_never_passing(self):
        index = self.owner_pending()
        result = evidence.assess(self.root, index, self.limits)
        self.assertEqual(result["decision"], "provisional")
        self.assertEqual(result["pending"], sorted(evidence.OWNER))
        self.rejects(index, "incomplete")
        # a skipped agent-run gate is no pending owner run
        bad = copy.deepcopy(index)
        quiet = self.at(bad, "quiet")
        quiet.clear()
        quiet.update(kind="quiet", status="not-run", reason="skipped")
        self.rejects(bad, "agent-gate-not-run")
        for row in ({"kind": "live-both", "status": "not-run", "reason": " "}, {"kind": "live-both", "status": "not-run"},
                    {"kind": "live-both", "status": "not-run", "reason": "x", "metrics": {}}):
            bad = copy.deepcopy(index)
            bad["measurements"] = [r for r in bad["measurements"] if r["kind"] != "live-both"] + [row]
            with self.assertRaises(EvidenceError):
                evidence.assess(self.root, bad, self.limits)
        bad = copy.deepcopy(self.index)
        self.at(bad, "ami")["status"] = "fail"
        self.rejects(bad, "failed")

    def test_artifacts_must_be_files_inside_the_root_with_their_digest(self):
        for path, code in (("../outside", "path"), ("/etc/hosts", "path"), ("missing.json", "artifact-missing"), ("", "path")):
            bad = copy.deepcopy(self.index)
            bad["measurements"][0]["artifacts"][0]["path"] = path
            self.rejects(bad, code)
        (self.root / "link.json").symlink_to(self.root / "result.json")
        bad = copy.deepcopy(self.index)
        bad["measurements"][0]["artifacts"][0]["path"] = "link.json"
        self.rejects(bad, "path")
        bad["measurements"][0]["artifacts"] = []
        self.rejects(bad, "artifacts")
        bad = copy.deepcopy(self.index)
        bad["measurements"][0]["artifacts"][0]["sha256"] = "0" * 64
        self.rejects(bad, "artifact-digest")
        (self.root / "result.json").unlink()
        self.rejects(self.index, "artifact-missing")

    def test_numbers_must_be_finite_and_of_their_type(self):
        for change in ({"correct": float("nan")}, {"correct": float("inf")}, {"correct": True}, {"persons": 5.0}, {"mixed": -1}, {"correct": "0.9"}):
            self.rejects(self.mutated("ami", **change))
        (self.root / "nan.json").write_text('{"x": NaN}')
        (self.root / "twice.json").write_text('{"x": 1, "x": 2}')
        for name in ("nan.json", "twice.json"):
            with self.assertRaises(EvidenceError):
                evidence.read(self.root / name)

    def test_schema_is_exact(self):
        for change in ({"extra": 1},):
            bad = copy.deepcopy(self.index)
            bad.update(change)
            self.rejects(bad, "schema")
        bad = copy.deepcopy(self.index)
        bad["schema"] = True
        self.rejects(bad, "schema-version")
        bad = self.mutated("ami")
        del self.at(bad, "ami")["metrics"]["correct"]
        self.rejects(bad, "schema")
        self.rejects(self.mutated("ami", unknown=1), "schema")

    def test_a_stale_tested_sha_needs_its_documented_equivalence(self):
        bad = copy.deepcopy(self.index)
        bad["measurements"][0]["testedSHA"] = OLD
        self.rejects(bad, "stale-sha")
        bad["equivalentSHAs"] = {OLD: "  "}
        self.rejects(bad, "stale-sha")
        bad["equivalentSHAs"] = {OLD: "only the docs changed"}
        bad["measurements"][0]["codeFingerprint"] = "d" * 64
        evidence.validate(self.root, bad, self.limits)
        bad["measurements"][0]["modelFingerprint"] = "d" * 64
        self.rejects(bad, "model-fingerprint")
        bad = copy.deepcopy(self.index)
        bad["measurements"][0]["codeFingerprint"] = "d" * 64
        self.rejects(bad, "fingerprint")
        bad = copy.deepcopy(self.index)
        bad["equivalentSHAs"] = {OLD: "never used"}
        self.rejects(bad, "unused-equivalence")

    def test_the_ruled_decision_and_an_accepted_diarizer_are_required(self):
        for field, value in (("diarizerSet", "fluid-wespeaker"), ("russian", "gigaam"), ("variant", "v3"), ("diarizerVersion", "1.13.8"),
                             ("diarizerAccepted", False), ("printFingerprint", "d" * 64)):
            bad = copy.deepcopy(self.index)
            bad["decision"][field] = value
            self.rejects(bad, "decision")
        limits = dict(self.limits, diarizerAccepted=False)
        with self.assertRaises(EvidenceError):
            evidence.validate(self.root, self.index, limits)
        self.rejects(self.mutated("cross-parts", fingerprint="d" * 64), "print-fingerprint")

    def test_eligibility_needs_stable_releases_at_least_14_days_old(self):
        for i, field, value in ((0, "stable", False), (0, "published", "2026-10-26"), (1, "exception", " ")):
            bad = copy.deepcopy(self.index)
            bad["eligibility"]["artifacts"][i][field] = value
            self.rejects(bad)
        bad = copy.deepcopy(self.index)
        bad["eligibility"]["artifacts"][0]["exception"] = "not the owner's"
        self.rejects(bad, "exception")
        bad["eligibility"]["artifacts"] = []
        self.rejects(bad, "no-models")

    # spec: recording R33. A correct person count can still conceal a split voice and a missing one.
    def test_aggregate_speaker_scores_are_insufficient(self):
        bad = self.mutated("held-out", people=4, persons=4, correct=0.98)
        scores = self.at(bad, "held-out")["metrics"].pop("speakerCoverage")
        self.rejects(bad, "schema")
        self.rejects(self.mutated("held-out", speakerCoverage=scores[:-1]), "speaker-coverage")
        self.rejects(self.mutated("held-out", correct=0.99), "speaker-coverage")
        for key, value in (("detectedSeconds", 100.01), ("rightSeconds", 100.01), ("singleSeconds", False),
                           ("singleSeconds", 100.001), ("singleSeconds", -1)):
            rows = [dict(scores[0], **{key: value})] + scores[1:]
            self.rejects(self.mutated("held-out", speakerCoverage=rows))
        rows = [dict(singleSeconds=2, detectedSeconds=0, rightSeconds=0)]
        rows += [dict(singleSeconds=100, detectedSeconds=100, rightSeconds=100) for _ in range(3)]
        self.rejects(self.mutated("held-out", persons=4, correct=300 / 302, speakerCoverage=rows), "speaker-coverage")

    # spec: recording R33
    def test_the_swift_and_python_gates_use_the_same_solo_speech_limits(self):
        cases = evidence.read(evidence.CONFIG.parent / "fixtures/mac-speakers/coverage.json")
        self.assertTrue(cases)
        for case in cases:
            passes = case.pop("passes")
            if passes:
                evidence._speaker_ticks(case, self.limits)
            else:
                with self.assertRaises(EvidenceError, msg=case):
                    evidence._speaker_ticks(case, self.limits)

    # spec: recording R33. Correct attribution can look perfect if every label covers the whole meeting.
    def test_spurious_overlap_and_speech_have_their_own_budget(self):
        for key in ("falseSeconds", "falseOverlapSeconds"):
            m = dict(passing_metrics("", self.limits)["ami"], persons=4, correct=1, falseSeconds=0, falseOverlapSeconds=0,
                     speakerCoverage=[dict(singleSeconds=100, detectedSeconds=100, rightSeconds=100) for _ in range(4)])
            evidence.metrics("ami", dict(m, **{key: 80}), self.limits, lambda _: False)
            self.rejects(self.mutated("ami", **dict(m, **{key: 80.01})), "false-speech")
            self.rejects(self.mutated("ami", **dict(m, **{key: 400})), "false-speech")
            self.rejects(self.mutated("ami", **dict(m, **{key: 0.001})), "speaker-grid")

    def test_two_voices_correct_gate_cannot_be_bypassed_by_matching_coverage(self):
        scores = [dict(singleSeconds=100, detectedSeconds=100, rightSeconds=89.99) for _ in range(2)]
        self.rejects(self.mutated("two-voices", correct=8999 / 10000, speakerCoverage=scores), "number")

    def test_diarizer_gates_hold_their_limits(self):
        l = self.limits
        for kind, change in (("two-voices", {"persons": 3}), ("ami", {"persons": 6}),
                             ("ami", {"persons": 3}), ("ami", {"correct": l["meetingCorrect"] - 1e-6}),
                             ("held-out", {"people": l["meetingPeople"] - 1, "persons": l["meetingPeople"] - 1}),
                             ("ami", {"overlapFoundSeconds": 2.01}), ("real-boundary", {"recordSeconds": l["partSeconds"]}),
                             ("real-boundary", {"partSeconds": 60}), ("real-boundary", {"correct": l["meetingCorrect"] - 0.01}),
                             ("cross-parts", {"englishCorrect": l["crossPartsCorrect"] - 0.001}), ("cross-parts", {"readersOnePersonEach": False}),
                             ("cross-parts", {"russianInEnglishSeconds": 0.01}), ("cross-parts", {"passingTo": self.limits["linkSimilarity"]}),
                             ("cross-parts", {"linkSimilarity": 0.4}), ("overlap", {"temporalFallback": False})):
            self.rejects(self.mutated(kind, **change))

    # spec: recording R33
    def test_the_diarizer_gates_come_from_the_shared_configuration(self):
        gates = evidence.read(evidence.CONFIG / "transcription-mac.json")["diarizerGates"]
        self.assertEqual({k: self.limits[k] for k in gates}, gates)
        # Tightened in the configuration, a score between the old and the new gate fails.
        tight = dict(self.limits, twoVoicesCorrect=0.95, meetingCorrect=0.9, meetingPeople=5, crossPartsCorrect=0.9)
        at = passing_metrics("", tight)
        for kind, key in (("two-voices", "correct"), ("ami", "correct"), ("held-out", "people"), ("cross-parts", "englishCorrect")):
            evidence.metrics(kind, at[kind], tight, lambda _: False)
            below = dict(at[kind], **{key: at[kind][key] - (1 if key == "people" else 0.01)})
            if key == "correct":
                # Short speakers pass individually. Only the independently tightened aggregate gate should fail.
                ticks = round(1000 * below[key])
                below["speakerCoverage"] = [dict(singleSeconds=10, detectedSeconds=10, rightSeconds=ticks / 100)
                                            for _ in range(below["people"])]
                below[key] = ticks / 1000
            elif key == "people":
                below["persons"] = below["people"]
                below["speakerCoverage"] = below["speakerCoverage"][:below["people"]]
            with self.assertRaises(EvidenceError, msg=kind) as caught:
                evidence.metrics(kind, below, tight, lambda _: False)
            self.assertEqual(str(caught.exception), "speaker-count" if key == "people" else "number")

    # The same cases as SherpaGateTests.swift's theDiarizerGatesMustBeSharesAndAWholePositivePeopleCount, as JSON text.
    MALFORMED_GATES = [("minSoloSeconds", "0"), ("fullSoloSeconds", "1"), ("maxFalseShare", "1.01"),
                       ("twoVoicesCorrect", "-1"), ("meetingCorrect", "1.01"), ("crossPartsCorrect", "true"), ("twoVoicesCorrect", '"0.9"'),
                       ("meetingCorrect", "1e999"), ("crossPartsCorrect", "null"), ("meetingPeople", "4.5"), ("meetingPeople", "0"),
                       ("meetingPeople", "-4"), ("meetingPeople", "true"), ("meetingPeople", '"4"'), ("meetingPeople", "9223372036854775808")]

    # spec: recording R33
    def test_malformed_diarizer_gates_are_refused(self):
        with tempfile.TemporaryDirectory() as temp:
            config = Path(temp)
            for name in ("transcription-bench-mac.json", "sherpa-diarizer-mac.json", "mac-capture-checks.json", "speech.json"):
                (config / name).write_bytes((evidence.CONFIG / name).read_bytes())
            rest = {k: v for k, v in evidence.read(evidence.CONFIG / "transcription-mac.json").items() if k != "diarizerGates"}

            def limits(**raw):
                gates = {"twoVoicesCorrect": "0.9", "meetingCorrect": "0.8", "meetingPeople": "4", "crossPartsCorrect": "0.85",
                         "minSoloSeconds": "1.5", "fullSoloSeconds": "12", "maxFalseShare": "0.2", **raw}
                text = json.dumps(rest)[:-1] + ', "diarizerGates": {' + ", ".join(f'"{k}": {v}' for k, v in gates.items()) + "}}"
                (config / "transcription-mac.json").write_text(text)
                return evidence.limits(config)

            self.assertEqual(limits()["meetingPeople"], 4)
            edges = limits(meetingPeople="4.0", twoVoicesCorrect="0", crossPartsCorrect="1")
            self.assertEqual((edges["meetingPeople"], type(edges["meetingPeople"]), edges["twoVoicesCorrect"], edges["crossPartsCorrect"]), (4, int, 0, 1))
            for key, value in self.MALFORMED_GATES:
                with self.assertRaises(EvidenceError, msg=f"{key}: {value}") as caught:
                    limits(**{key: value})
                self.assertEqual(caught.exception.args[0], "config")

    def test_only_the_ruled_boundary_count_can_be_an_accepted_limitation(self):
        bad = self.mutated("real-boundary", persons=7)
        self.rejects(bad, "speaker-count")
        bad["limitations"] = {"real-boundary": {"speaker-count": "  "}}
        self.rejects(bad)
        bad["limitations"] = {"real-boundary": {"speaker-count": "owner ruling: 3 extra persons of 5 to 11 s"}}
        self.assertEqual(evidence.assess(self.root, bad, self.limits)["limitations"], ["real-boundary speaker-count"])
        self.rejects(self.mutated("real-boundary", persons=3) | {"limitations": bad["limitations"]}, "speaker-count")
        attribution = copy.deepcopy(bad)
        self.at(attribution, "real-boundary")["metrics"]["correct"] = 0.79
        self.rejects(attribution)
        unused = copy.deepcopy(self.index)
        unused["limitations"] = bad["limitations"]
        self.rejects(unused, "unused-limitation")
        other = self.mutated("ami", persons=7)
        other["limitations"] = {"ami": {"speaker-count": "no"}}
        self.rejects(other, "limitation")

    def test_live_and_system_gates_hold_their_limits(self):
        l = self.limits
        for kind, change in (("live-file", {"droppedSamples": 1}), ("live-both", {"unrecoveredBlankSamples": -1}),
                             ("live-file", {"unrecoveredBlankSamples": True}), ("live-hidden", {"sources": 1}),
                             ("live-hidden", {"liveLoads": 1}), ("live-hidden", {"liveDecodes": 1}), ("live-hidden", {"liveReads": 1}),
                             ("live-hidden", {"liveTimerWakes": 1}), ("live-hidden", {"publications": 1}), ("live-hidden", {"completeWAVs": False}),
                             ("live-hidden", {"identicalWAVs": False}), ("live-hidden", {"recordSeconds": 60}),
                             ("live-catch-up", {"waitedForPause": True}), ("live-catch-up", {"firstSuccessfulDecodePublishes": False}),
                             ("live-catch-up", {"resident": False}), ("live-catch-up", {"reloaded": False}), ("live-catch-up", {"latePublications": 1}),
                             ("live-catch-up", {"trials": l["catchUpTrials"] - 1}), ("live-catch-up", {"casesPassed": False}),
                             ("live-catch-up", {"bothSourcesP95Seconds": 0.29}), ("live-catch-up", {"hiddenSeconds": l["hiddenSeconds"] - 1}),
                             ("english-ready", {"sources": 1}), ("russian-ready", {"recordSeconds": l["recordSeconds"] - 1}),
                             ("english-ready", {"audioKept": False}), ("english-ready", {"people": 0}),
                             ("english-ready", {"engineReleasedBeforeDiarizer": False}), ("russian-ready", {"utilityOnly": False}),
                             ("scale-2h", {"recordSeconds": l["scaleSeconds"] - 1}), ("scale-2h", {"coldOpenSeconds": l["openSeconds"] + 0.001}),
                             ("scale-2h", {"headers": l["headers"] - 1}), ("scale-2h", {"listSeconds": l["listSeconds"] + 0.001}),
                             ("quiet", {"wakeups": l["quietWakeups"] + 1}), ("quiet", {"cpuSeconds": l["quietCpuSeconds"] + 0.001}),
                             ("quiet", {"modelsHeld": 1}), ("quiet", {"seconds": l["quietSeconds"] - 1}),
                             ("https", {"sha256Verified": False}), ("memory", {"swapDeltaBytes": 1}), ("memory", {"exclusiveResidency": False}),
                             ("memory-8gb", {"ramBytes": 16 * 1024 ** 3}),
                             ("short-stop", {"cutoffErrorMs": l["stopLimitMs"] + 1}), ("short-stop", {"sources": 1}),
                             ("short-stop", {"latePublications": 1}), ("short-stop", {"ready": False}),
                             ("app-check", {"noteEndErrorMs": l["stopLimitMs"] + 1}), ("app-check", {"wakeups": l["quietWakeups"] + 1}),
                             ("macos-26", {"os": "27.0.1"}), ("macos-26", {"checkAll": False})):
            self.rejects(self.mutated(kind, **change))
        live = self.mutated("live-both")
        sources = self.at(live, "live-both")["metrics"]["sources"]
        for change in ([], sources[:1], [sources[0], sources[0]], [dict(sources[0], p95WithOmissions=l["liveLatency"] + 0.01), sources[1]],
                       [dict(sources[0], p95WithOmissions=float("nan")), sources[1]], [dict(sources[0], matched=127), sources[1]],
                       [dict(sources[0], referenceWords=0, matched=0), sources[1]]):
            self.rejects(self.mutated("live-both", sources=change))

    def test_energy_needs_every_run_on_battery_and_a_reasoned_regression(self):
        runs = self.at(self.index, "english-energy")["metrics"]["runs"]
        for change in ({"runs": []}, {"runs": runs[:-1]}, {"runs": runs[:-1] + [dict(runs[-1], number=1)]},
                       {"runs": runs[:-1] + [dict(runs[-1], terminalSample=False)]}, {"runs": runs[:-1] + [dict(runs[-1], power="AC")]},
                       {"runs": runs[:-1] + [dict(runs[-1], exitCode=1)]}, {"runs": runs[:-1] + [dict(runs[-1], recordSeconds=60)]},
                       {"runs": runs[:-1] + [{k: v for k, v in runs[-1].items() if k != "aneJ"}]},
                       {"regressionRatio": 1 + self.limits["regression"] + 0.001}):
            self.rejects(self.mutated("capture-energy", **change))
        evidence.validate(self.root, self.mutated("capture-energy", regressionRatio=1.5, regressionReason="diarization runs on the CPU"), self.limits)
        for differences in ([0.01, 0.0], [0.5, 0.5, 0.6], [0.0, 0.2, -0.2], [0.0, float("nan"), 0.0]):
            self.rejects(self.mutated("hidden-energy", differencesWhPerHour=differences))

    def test_the_index_never_holds_a_home_path_or_url(self):
        for text in ("/Users/someone/x", "https://example.com", "~/x"):
            bad = copy.deepcopy(self.index)
            bad["hardware"]["chip"] = text
            self.rejects(bad, "private-text")

    def test_the_command_reports_accepted_provisional_and_invalid(self):
        def run(index):
            (self.root / "evidence.json").write_text(json.dumps(index))
            out, err = io.StringIO(), io.StringIO()
            with redirect_stdout(out), redirect_stderr(err):
                code = delia.main(["evidence", str(self.root / "evidence.json")], root=TOOLS.parent)
            return code, out.getvalue(), err.getvalue()

        self.assertEqual(run(self.index), (0, "transcription evidence: accepted\n", ""))
        code, out, err = run(self.owner_pending())
        self.assertEqual(code, 1)
        self.assertEqual(out, "transcription evidence: provisional\nowner-pending: " + ", ".join(sorted(evidence.OWNER)) + "\n")
        self.assertEqual(err, "transcription evidence is not accepted: owner runs are pending\n")
        bad = copy.deepcopy(self.index)
        bad["measurements"][0]["artifacts"][0]["sha256"] = "0" * 64
        self.assertEqual(run(bad), (1, "", "transcription evidence invalid: artifact-digest\n"))
        (self.root / "evidence.json").write_text("{")
        out, err = io.StringIO(), io.StringIO()
        with redirect_stdout(out), redirect_stderr(err):
            self.assertEqual(delia.main(["evidence", str(self.root / "evidence.json")], root=TOOLS.parent), 1)
        self.assertEqual(err.getvalue(), "transcription evidence invalid: json\n")


if __name__ == "__main__":
    unittest.main()
