"""Current Mac store and HAL consumers must not be documented as unwired."""
from pathlib import Path
import unittest


ROOT = Path(__file__).resolve().parents[2]


class MacCaptureDocs(unittest.TestCase):
    # spec: note R1
    def test_note_spec_describes_the_app_store_consumer(self):
        controller = (ROOT / "apps/mac/App/RecordingController.swift").read_text(encoding="utf-8")
        note = (ROOT / "docs/specs/note.md").read_text(encoding="utf-8")
        for operation in ("store.create(", "store.beginCapture(", "store.recover(", "store.sweep("):
            self.assertIn(operation, controller)
        self.assertNotIn("its app does not yet use them", note)
        self.assertIn("RecordingController", note)
        self.assertIn("NoteStore", note)

    # spec: recording R16
    def test_dependencies_describe_the_registered_hal_callbacks(self):
        hal = (ROOT / "apps/mac/Packages/DeliaKit/Sources/DeliaAudio/HALDevice.swift").read_text(encoding="utf-8")
        dependencies = (ROOT / "docs/architecture/dependencies.md").read_text(encoding="utf-8")
        self.assertNotIn("No HAL registration is wired", dependencies)
        self.assertIn("HALDevice.swift", dependencies)
        for registration in ("AudioDeviceCreateIOProcID", "AudioObjectAddPropertyListener"):
            self.assertIn(registration, hal)
            self.assertIn(registration, dependencies)
