"""The hosted WebView checks use a temporary profile, no call data, audio probes, models or external clients."""
import importlib.util
import json
from pathlib import Path
import tempfile
import unittest
from unittest.mock import Mock

SPEC = importlib.util.spec_from_file_location("desktop_ui", Path(__file__).resolve().parents[1] / "check-desktop-ui.py")
ui = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(ui)


class DesktopUI(unittest.TestCase):
    def test_each_job_launches_the_binaries_it_built(self):
        self.assertEqual(ui.binaries(True), ui.APP / "target/debug")
        self.assertEqual(ui.binaries(False), ui.ROOT / "_prive/linux/target/debug")

    # spec: mcp R1
    def test_feedback_in_a_paragraph_can_have_text_but_no_accessible_name(self):
        unnamed, paragraph, text_api = Mock(), Mock(), Mock()
        unnamed.get_text_iface.return_value = None
        paragraph.get_text_iface.return_value = paragraph
        paragraph.get_text.side_effect = TypeError("Accessible.get_text takes no offsets")
        text_api.get_text.return_value = "Paste here."
        items = [(unnamed, "Unrelated"), (paragraph, "")]
        self.assertTrue(ui.has_text(items, "Unrelated", text_api))
        text_api.get_text.assert_not_called()
        self.assertTrue(ui.has_text(items, "Paste here.", text_api))
        text_api.get_text.assert_called_once_with(paragraph, 0, -1)
        self.assertFalse(ui.has_text(items, "Paste", text_api))

    # spec: setup R7 R13 R18, summary R30, mcp R1
    def test_only_the_platform_check_and_assistant_invitation_are_left(self):
        with tempfile.TemporaryDirectory() as folder:
            data = ui.prepare(Path(folder))
            settings = json.loads((data / "settings.json").read_text())
            self.assertTrue(settings["launchAtLoginRegistered"])
            self.assertFalse(settings["detectMeetings"])
            self.assertNotIn("mcpServer", settings)
            self.assertTrue((data / "on-this-pc.removed").is_file())
            pending = json.loads((data / "setup-state.json").read_text())
            self.assertEqual(pending, {"version": 1, "steps": dict.fromkeys(
                ["disk-space", "mic-test", "system-audio-test", "model-diarizer", "model-parakeet"], "skipped")})
            with self.assertRaises(FileExistsError):
                ui.prepare(Path(folder))

    # spec: mcp R1
    def test_browsing_copy_and_revoke_require_the_exact_saved_boolean(self):
        with tempfile.TemporaryDirectory() as folder:
            data = ui.prepare(Path(folder))
            with self.assertRaises(RuntimeError):
                ui.verify(data)
            for value in [True, None, 0, 1, "false", "true", False]:
                (data / "settings.json").write_text(json.dumps({"version": 1, "mcpServer": value}))
                for expected in (False, True):
                    if value is expected:
                        ui.verify(data, expected)
                    else:
                        with self.assertRaises(RuntimeError):
                            ui.verify(data, expected)

    # spec: mcp R1
    def test_the_hosted_run_revokes_even_if_the_clipboard_refuses_the_copy(self):
        for failed in (False, True):
            with tempfile.TemporaryDirectory() as folder:
                data = ui.prepare(Path(folder))
                steps = []

                def run(_, step):
                    steps.append(step)
                    (data / "settings.json").write_text(json.dumps({"version": 1, "mcpServer": step == "copy"}))
                    if step == "copy" and failed:
                        raise RuntimeError("Copy failed")

                app = Mock()
                app.poll.return_value = None
                if failed:
                    with self.assertRaisesRegex(RuntimeError, "Copy failed"):
                        ui.check_setup(app, data, run)
                else:
                    ui.check_setup(app, data, run)
                self.assertEqual(steps, ["navigate", "copy", "revoke"])
                ui.verify(data)
