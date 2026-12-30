"""Local terminal picker exercises the existing selected-note export, never a live app."""
import hashlib
import io
import json
import sys
import tempfile
import unittest
from contextlib import redirect_stdout, redirect_stderr
from pathlib import Path
from unittest.mock import patch

TOOLS = Path(__file__).resolve().parents[1]
ROOT = TOOLS.parent
sys.path.insert(0, str(TOOLS))
from delia import main  # noqa: E402
from delialib import note_handoff as handoff  # noqa: E402


class NoteHandoffPicker(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.folder = Path(tmp.name)
        self.note = self.folder / "note.json"
        self.output = self.folder / "selected.json"
        self.raw = (ROOT / "shared/fixtures/mac-note/own-title-edited.json").read_bytes()
        self.note.write_bytes(self.raw)

    def run_picker(self, replies, *, options=(), mutate=None):
        out, err = io.StringIO(), io.StringIO()
        actions = iter(replies)
        def answer():
            action = next(actions)
            if action == "confirm":
                if mutate:
                    mutate()
                digest = out.getvalue().splitlines()[-1]
                return f"EXPORT {digest}"
            if isinstance(action, BaseException):
                raise action
            if callable(action):
                return action()
            return action
        with patch.object(sys.stdin, "isatty", return_value=True), patch.object(out, "isatty", return_value=True), \
                patch("builtins.input", side_effect=answer), \
                patch("socket.socket", side_effect=AssertionError("network forbidden")), \
                patch("subprocess.Popen", side_effect=AssertionError("process launch forbidden")), \
                redirect_stdout(out), redirect_stderr(err):
            result = main(["note-handoff", str(self.note), str(self.output), "--pick-lines", *options])
        return result, out.getvalue(), err.getvalue()

    def test_existing_mac_fixture_same_exact_v1_projection_as_explicit_line(self):
        result, screen, errors = self.run_picker(["add 1", "review", "confirm"])
        self.assertEqual((result, errors), (0, ""))
        self.assertIn("Selected 1", screen)
        data = self.output.read_bytes()
        value = json.loads(data)
        self.assertEqual(data, handoff.prepare(self.raw, selected_ids=["l1"],
                           artifact_id=value["artifactId"], observed_at=value["observedAt"]))
        self.assertEqual(self.raw, self.note.read_bytes())
        self.assertNotIn("nativeNoteId", value["origin"])
        self.assertNotIn("speakerName", value["payload"]["transcript"]["lines"][0])
        self.assertIn(hashlib.sha256(data).hexdigest(), screen)

    def test_escaped_local_snippets_selected_multiline_unicode_and_withheld_data(self):
        source = json.loads(self.raw)
        selected = "Строка 1\n第二行\t\x1b[31m \u202e конец"
        withheld = "WITHHELD synthetic family text \x1b[2J"
        source["body"]["lines"][0]["text"] = selected
        source["body"]["lines"][1]["text"] = withheld
        source["body"]["myNotes"] = withheld
        source["header"]["title"] = withheld
        self.note.write_bytes(json.dumps(source, ensure_ascii=False).encode())
        result, screen, errors = self.run_picker(["add 1", "review", "confirm"])
        self.assertEqual((result, errors), (0, ""))
        self.assertNotIn("\x1b", screen)
        self.assertNotIn("\u202e", screen)
        self.assertIn(r"\u001b", screen)
        self.assertIn(r"\u202e", screen)
        data = json.loads(self.output.read_bytes())
        self.assertEqual(data["payload"]["transcript"]["lines"], [source["body"]["lines"][0]])
        self.assertNotIn(withheld, json.dumps(data, ensure_ascii=False))
        self.assertNotIn("title", data["payload"])
        self.assertNotIn("myNotes", data["payload"])

    def test_cancel_refusal_and_existing_destination_do_not_write(self):
        for replies in (["cancel"], [EOFError()], ["add 1", "review", "no"], ["add 1", "review", KeyboardInterrupt()]):
            with self.subTest(replies=replies):
                result, _, errors = self.run_picker(replies)
                self.assertEqual((result, errors), (0, ""))
                self.assertFalse(self.output.exists())
                self.assertEqual(self.note.read_bytes(), self.raw)
        self.output.write_bytes(b"already here")
        result, screen, _ = self.run_picker([])
        self.assertEqual(result, 1)
        self.assertNotIn("Transcript lines", screen)
        self.assertEqual(self.output.read_bytes(), b"already here")

    def test_changed_source_before_final_preview_or_confirm_refused(self):
        def change_before_review():
            self.note.write_bytes(self.raw + b"\n")
            return "review"
        result, screen, errors = self.run_picker(["add 1", change_before_review])
        self.assertEqual(result, 1)
        self.assertIn("changed", errors)
        self.assertNotIn("Type EXPORT", screen)
        self.assertFalse(self.output.exists())
        self.note.write_bytes(self.raw)
        result, _, errors = self.run_picker(["add 1", "review", "confirm"],
                                           mutate=lambda: self.note.write_bytes(self.raw + b"\n"))
        self.assertEqual(result, 1)
        self.assertIn("changed", errors)
        self.assertFalse(self.output.exists())

    def test_explicit_flags_conflict_and_noninteractive_refused(self):
        for options in (("--line", "l1"), ("--notes",), ("--title",), ("--speaker-names",), ("--origin-identity",)):
            with self.subTest(options=options):
                result, screen, errors = self.run_picker([], options=options)
                self.assertEqual(result, 1)
                self.assertNotIn("Transcript lines", screen)
                self.assertIn("cannot combine", errors)
        with patch.object(sys.stdin, "isatty", return_value=False), redirect_stderr(io.StringIO()):
            self.assertEqual(main(["note-handoff", str(self.note), str(self.output), "--pick-lines"]), 1)
        self.assertFalse(self.output.exists())

    def test_pagination_explicit_add_remove_and_invalid_unseen_row(self):
        source = json.loads(self.raw)
        original = source["body"]["lines"][0]
        rows = [{**original, "id": f"row-{i}", "text": f"Synthetic line {i}"} for i in range(1, 15)]
        rows[12]["text"] = "текст " + "x" * 230
        source["body"]["lines"] = rows
        self.note.write_bytes(json.dumps(source, ensure_ascii=False).encode())
        result, screen, errors = self.run_picker([
            "review", "add 13", "add 1", "next", "add 13 14", "remove 1 14", "review", "confirm"])
        self.assertEqual((result, errors), (0, ""))
        self.assertIn("Transcript lines 1 to 12 of 14", screen)
        self.assertIn("Transcript lines 13 to 14 of 14", screen)
        self.assertIn("preview shortened", screen)
        self.assertIn("Choose valid displayed row numbers", screen)
        data = json.loads(self.output.read_bytes())
        self.assertEqual(data["payload"]["transcript"]["lines"], [rows[12]])

    def test_invalid_transcript_metadata_never_printed_or_saved(self):
        for bad in ({"id": "bad\x1b[2J"}, {"startMs": "bad\x1b[2J"}):
            source = json.loads(self.raw)
            source["body"]["lines"][0].update(bad)
            self.note.write_bytes(json.dumps(source).encode())
            result, screen, errors = self.run_picker([])
            self.assertEqual(result, 1)
            self.assertNotIn("Transcript lines", screen)
            self.assertNotIn("bad", errors)
            self.assertFalse(self.output.exists())
