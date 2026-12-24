"""Synthetic native-format fixtures for the local development handoff tool."""

import hashlib
import json
import sys
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch

TOOLS = Path(__file__).resolve().parents[1]
ROOT = TOOLS.parent
sys.path.insert(0, str(TOOLS))

from delialib import note_handoff as handoff  # noqa: E402


class NoteHandoff(unittest.TestCase):
    def setUp(self):
        fixtures = ROOT / "shared/fixtures"
        self.windows = (fixtures / "note/valid/edited.json").read_bytes()
        self.mac = (fixtures / "mac-note/own-title-edited.json").read_bytes()
        self.voices = (fixtures / "note/valid/russian-prints.json").read_bytes()
        self.fixed = {"artifact_id": "example-copy", "observed_at": "2026-12-24T00:00:00Z"}
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.folder = Path(tmp.name)
        self.note = self.folder / "note.json"
        self.note.write_bytes(self.windows)
        self.output = self.folder / "selected.json"
        self.limits = {"source_limit": 100_000, "bundle_limit": 100_000}

    def prepare(self, raw, **selection):
        return json.loads(handoff.prepare(raw, **self.fixed, **selection))

    def test_windows_selected_line_timing_unicode_and_original_id(self):
        source = json.loads(self.windows)
        result = self.prepare(self.windows, selected_ids=["l1"], origin_identity=True)
        self.assertEqual(result["payload"]["transcript"]["lines"], [source["lines"][0]])
        self.assertTrue(result["payload"]["transcript"]["noteEdited"])
        self.assertEqual(result["origin"]["nativeNoteId"], source["id"])
        self.assertEqual(result["origin"]["snapshotDigest"]["value"],
                         hashlib.sha256(self.windows).hexdigest())
        self.assertIsNone(result["origin"]["scopeNamespace"])
        self.assertEqual(result["origin"]["sourcePlatform"], "windows-linux")
        self.assertEqual(result["disclosure"]["transcript"], "partially_selected")
        self.assertNotIn("speakerName", result["payload"]["transcript"]["lines"][0])

    def test_mac_native_envelope_preserved_and_labels_opt_in(self):
        source = json.loads(self.mac)
        result = self.prepare(self.mac, selected_ids=["l2"], speaker_names=True)
        expected = {**source["body"]["lines"][1], "speakerName": "Борис"}
        self.assertEqual(result["payload"]["transcript"]["lines"], [expected])
        self.assertTrue(result["payload"]["transcript"]["noteEdited"])
        self.assertEqual(result["origin"]["sourcePlatform"], "mac")
        self.assertEqual(result["origin"]["nativeSchemaVersion"], 4)
        self.assertNotIn("nativeNoteId", result["origin"])
        self.assertNotIn("snapshotDigest", result["origin"])
        self.assertNotIn("Анна", json.dumps(result, ensure_ascii=False))

    def test_mac_optional_edit_flag_is_unavailable_not_invented(self):
        for filename in ("valid-v2.json", "own-title.json"):
            raw = (ROOT / "shared/fixtures/mac-note" / filename).read_bytes()
            result = self.prepare(raw, selected_ids=["l1"])
            self.assertIsNone(result["payload"]["transcript"]["noteEdited"])
            self.assertEqual(result["payload"]["transcript"]["lines"][0]["text"], "Привет")

    def test_withheld_text_repeated_in_derived_fields_is_not_copied(self):
        source = json.loads(self.voices)
        first = source["lines"][0]
        secret = "WITHHELD synthetic phrase"
        source["title"] = source["myNotes"] = secret
        source["speakers"][0]["name"] = secret
        source["sources"][0]["devices"] = [secret]
        source["lines"][1]["text"] = secret
        # Unrecognized sidecar-like keys are never interpreted or copied by this projection.
        source["summary"] = source["marks"] = source["followUps"] = secret
        bundle = self.prepare(json.dumps(source).encode(), selected_ids=[first["id"]])
        decoded = json.dumps(bundle, ensure_ascii=False)
        self.assertNotIn(secret, decoded)
        self.assertNotIn("voicePrint", decoded)
        self.assertNotIn("snapshotDigest", decoded)
        self.assertEqual(bundle["payload"]["transcript"]["lines"][0], first)
        self.assertEqual(bundle["disclosure"]["summaryFollowUpsHighlights"], "withheld")

    def test_notes_and_title_are_separate_explicit_selection(self):
        source = json.loads(self.windows)
        result = self.prepare(self.windows, notes=True)
        self.assertEqual(result["payload"], {"myNotes": source["myNotes"]})
        self.assertEqual(result["disclosure"]["transcript"], "withheld")
        self.assertEqual(self.prepare(self.windows, title=True)["payload"], {"title": source["title"]})
        self.assertEqual(result["payloadDigest"]["value"], hashlib.sha256(
            (json.dumps(result["payload"], ensure_ascii=True, indent=2) + "\n").encode("ascii")
        ).hexdigest())

    def test_missing_duplicate_and_unsupported_requests_refused(self):
        for selection in ({}, {"selected_ids": ["missing"]}, {"selected_ids": ["l1", "l1"]},
                          {"speaker_names": True, "notes": True}, {"notes": "true"}):
            with self.subTest(selection=selection), self.assertRaises(handoff.HandoffError):
                self.prepare(self.windows, **selection)
        for change in (
            {"schemaVersion": 999}, {"schemaVersion": True}, {"status": "recording"},
            {"lines": [{**json.loads(self.windows)["lines"][0], "endMs": 1}]},
        ):
            source = {**json.loads(self.windows), **change}
            with self.subTest(change=change), self.assertRaises(handoff.HandoffError):
                self.prepare(json.dumps(source).encode(), selected_ids=["l1"])
        with self.assertRaises(handoff.HandoffError):
            self.prepare(b'{"schemaVersion":4,"schemaVersion":4}', notes=True)

    def test_unrecognized_fields_in_line_refused_without_leaking_value(self):
        source = json.loads(self.mac)
        source["body"]["lines"][0]["extra"] = "Private synthetic"
        with self.assertRaises(handoff.HandoffError) as err:
            self.prepare(json.dumps(source).encode(), selected_ids=["l1"])
        self.assertNotIn("Private synthetic", str(err.exception))

    def test_exact_preview_confirm_bytes_and_original_unchanged(self):
        previewed = []

        def review(data, digest):
            previewed.append(data)
            self.assertEqual(digest, hashlib.sha256(data).hexdigest())
            return f"EXPORT {digest}"

        self.assertTrue(handoff.export_reviewed(self.note, self.output, **self.limits,
                                                review=review, selected_ids=["l1"], **self.fixed))
        self.assertEqual(self.output.read_bytes(), previewed[0])
        self.assertEqual(self.note.read_bytes(), self.windows)
        first = self.output.read_bytes()
        with self.assertRaises(handoff.HandoffError):
            handoff.export_reviewed(self.note, self.output, **self.limits, review=review,
                                    selected_ids=["l1"])
        self.assertEqual(self.output.read_bytes(), first)
        with self.assertRaises(handoff.HandoffError):
            handoff.export_reviewed(self.note, self.note, **self.limits, review=review,
                                    selected_ids=["l1"])

    def test_cancel_changed_source_and_late_destination_conflict(self):
        self.assertFalse(handoff.export_reviewed(self.note, self.output, **self.limits,
                        review=lambda data, digest: "no", selected_ids=["l1"]))
        self.assertFalse(self.output.exists())

        def change(data, digest):
            self.note.write_bytes(self.mac)
            return f"EXPORT {digest}"

        with self.assertRaises(handoff.HandoffError):
            handoff.export_reviewed(self.note, self.output, **self.limits, review=change,
                                    selected_ids=["l1"])
        self.assertFalse(self.output.exists())
        self.assertEqual(self.note.read_bytes(), self.mac)

        def occupy(data, digest):
            self.output.write_bytes(b"existing")
            return f"EXPORT {digest}"

        with self.assertRaises(FileExistsError):
            handoff.export_reviewed(self.note, self.output, **self.limits, review=occupy,
                                    selected_ids=["l1"])
        self.assertEqual(self.output.read_bytes(), b"existing")
        self.assertEqual(list(self.folder.glob(".handoff-*")), [])

    def test_complete_file_is_not_reported_as_unsaved_on_cleanup_failure(self):
        with patch.object(Path, "unlink", side_effect=OSError("synthetic cleanup failure")):
            with self.assertRaisesRegex(handoff.HandoffError, "Complete output saved"):
                handoff.export_reviewed(self.note, self.output, **self.limits,
                                        review=lambda data, digest: f"EXPORT {digest}",
                                        selected_ids=["l1"])
        self.assertEqual(json.loads(self.output.read_bytes())["payload"]["transcript"]["lines"][0]["id"], "l1")
        self.assertEqual(self.note.read_bytes(), self.windows)

    def test_budgets_and_failed_publish_never_replace_source(self):
        with self.assertRaises(handoff.HandoffError):
            handoff.export_reviewed(self.note, self.output, source_limit=1, bundle_limit=100_000,
                                    review=lambda *_: self.fail("review should not run"),
                                    selected_ids=["l1"])
        with self.assertRaises(handoff.HandoffError):
            handoff.export_reviewed(self.note, self.output, source_limit=100_000, bundle_limit=1,
                                    review=lambda *_: self.fail("review should not run"),
                                    selected_ids=["l1"])
        with patch.object(handoff.os, "link", side_effect=OSError("unsupported fixture FS")):
            with self.assertRaises(OSError):
                handoff.export_reviewed(self.note, self.output, **self.limits,
                                        review=lambda data, digest: f"EXPORT {digest}",
                                        selected_ids=["l1"])
        self.assertFalse(self.output.exists())
        self.assertEqual(self.note.read_bytes(), self.windows)
        self.assertEqual(list(self.folder.glob(".handoff-*")), [])
