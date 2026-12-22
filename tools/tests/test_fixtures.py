import shutil
import sys
import tempfile
import unittest
from pathlib import Path

TOOLS = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(TOOLS))

from delialib import fixtures, rules  # noqa: E402

RUST = "apps/windows/crates/core/tests/note.rs"
SWIFT = "apps/mac/Packages/DeliaCore/Tests/DeliaCoreTests/NoteTests.swift"
READS = 'let dir = "shared/fixtures/note/valid"\n'
PENDING = "shared/fixtures/pending.json"


class FixturesTree(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name)
        self.write("shared/fixtures/note/valid.json", "{}\n")

    def write(self, rel, text=""):
        path = self.root / rel
        path.parent.mkdir(parents=True, exist_ok=True)
        with open(path, "w", encoding="utf-8", newline="\n") as f:
            f.write(text)


class Fixtures(FixturesTree):
    def test_fixture_area_needs_all_platforms_unless_pending(self):
        errors = fixtures.check(self.root)
        self.assertEqual(len(errors), 3, errors)
        self.assertTrue(all(e.startswith("shared/fixtures/note: ") for e in errors), errors)
        self.write(RUST, READS)
        errors = fixtures.check(self.root)
        self.assertEqual(len(errors), 1, errors)
        self.assertIn("mac", errors[0])
        self.write(PENDING, '{"note": ["mac"]}\n')
        self.assertEqual(fixtures.check(self.root), [])
        self.write(SWIFT, READS)
        self.write(PENDING, "{}\n")
        self.assertEqual(fixtures.check(self.root), [])

    def test_stale_pending_entry_is_reported(self):
        self.write(RUST, READS)
        self.write(SWIFT, READS)
        self.write(PENDING, '{"note": ["mac"]}\n')
        errors = fixtures.check(self.root)
        self.assertEqual(len(errors), 1, errors)
        self.assertTrue(errors[0].startswith(PENDING + ": "), errors)
        self.assertIn("remove from pending.json", errors[0])

    def test_a_reference_must_be_in_a_test_file_of_that_platform(self):
        self.write("apps/windows/shell/src/lib.rs", READS)  # not a test file
        self.write(SWIFT, READS)
        self.write("apps/windows/crates/core/tests/note.swift", READS)  # a Swift file does not count for Windows
        self.write("apps/mac/Packages/DeliaCore/Tests/x.rs", READS)  # nor a Rust file for the Mac
        errors = fixtures.check(self.root)
        self.assertEqual(len(errors), 2, errors)
        self.assertIn("windows", errors[0])

    def test_a_windows_only_crate_does_not_claim_linux_coverage(self):
        self.write(SWIFT, READS)
        self.write(RUST, '#![cfg(windows)]\n' + READS)
        errors = fixtures.check(self.root)
        self.assertEqual(len(errors), 1, errors)
        self.assertIn('Linux', errors[0])
        self.write(PENDING, '{"note": ["linux"]}\n')
        self.assertEqual(fixtures.check(self.root), [])

    def test_a_windows_front_end_test_reads_an_area(self):
        self.write(SWIFT, READS)
        self.write("apps/windows/ui/tests/note.test.ts", 'const path = new URL("../../../../shared/fixtures/note/valid.json", import.meta.url);\n')
        self.assertEqual(fixtures.check(self.root), [])
        self.write("apps/windows/ui/src/lib/note.ts", READS)  # not a test file
        Path(self.root, "apps/windows/ui/tests/note.test.ts").unlink()
        errors = fixtures.check(self.root)
        self.assertEqual(len(errors), 2, errors)
        self.assertIn("windows", errors[0])

    def test_an_area_name_is_not_matched_inside_a_longer_name(self):
        self.write(RUST, 'let a = "fixtures/note-v2";\nlet b = "fixtures/notes";\n')
        self.write(SWIFT, 'let a = "fixtures/note";\n')
        errors = fixtures.check(self.root)
        self.assertEqual(len(errors), 2, errors)
        self.assertIn("windows", errors[0])

    def test_a_comment_does_not_read_an_area(self):
        self.write(SWIFT, READS)
        for text in (
            "// shared/fixtures/note comes later\n",
            "//! Reads every fixture in `shared/fixtures/note/`.\n",
            '/* let dir = "shared/fixtures/note"; */\n',
            'let url = "https://example.com"; // "shared/fixtures/note"\n',
        ):
            self.write(RUST, text)
            errors = fixtures.check(self.root)
            self.assertEqual(len(errors), 2, (text, errors))
            self.assertIn("windows", errors[0])

    def test_a_string_literal_reads_an_area(self):
        self.write(SWIFT, READS)
        for text in (
            'let dir = concat!(env!("CARGO_MANIFEST_DIR"), "/../../shared/fixtures/note");\n',
            "let q = '\"'; let p = r#\"{\"dir\": \"shared/fixtures/note\"}\"#; // a \"comment\n",
            'let s = "a \\" quote, // not a comment"; let p = "shared/fixtures/note";\n',
        ):
            self.write(RUST, text)
            self.assertEqual(fixtures.check(self.root), [], text)

    def test_pending_json_problems_are_error_lines(self):
        self.write(RUST, READS)
        self.write(SWIFT, READS)
        for text in ("{", "[]", '[{"a": 1}]', '{"note": "mac"}', '{"note": ["android"]}', '{"note": [["mac"]]}', '{"note": [{"a": 1}]}', '{"note": [1]}', '{"gone": ["mac"]}'):
            self.write(PENDING, text)
            errors = fixtures.check(self.root)
            self.assertEqual(len(errors), 1, (text, errors))
            self.assertTrue(errors[0].startswith(PENDING + ": "), errors)
            rules.check(self.root)  # it reads the same file and must not raise either

    def test_note_fixture_must_be_canonical(self):
        self.write(PENDING, '{"note": ["windows", "mac", "linux"]}\n')
        valid = "shared/fixtures/note/valid/"
        self.write(valid + "a.json", '{\n  "title": "Ставим релиз",\n  "lines": [],\n  "error": {}\n}\n')
        self.write(valid + "notes.txt", "not a note fixture\n")
        self.assertEqual(fixtures.check(self.root), [])
        for text in ('{"title": "x"}\n', '{\n    "title": "x"\n}\n', '{\n  "title": "x"\n}', '{\n  "title": "\\u0430"\n}\n', '{\n  "title": "x"\n}\r\n'):
            self.write(valid + "b.json", text)
            errors = fixtures.check(self.root)
            self.assertEqual(len(errors), 1, (text, errors))
            self.assertTrue(errors[0].startswith(valid + "b.json: "), errors)

    def test_unreadable_note_fixture_is_an_error_line(self):
        self.write(PENDING, '{"note": ["windows", "mac", "linux"]}\n')
        path = self.root / "shared/fixtures/note/valid/b.json"
        path.parent.mkdir(parents=True)
        # NaN is not JSON, though Python round-trips it; a lone surrogate parses but has no UTF-8 form
        for data in (b"{", b"\xff{}\n", b"\xef\xbb\xbf{}\n", b'{\n  "a": NaN\n}\n', b'{\n  "a": "\\ud800"\n}\n'):
            path.write_bytes(data)
            errors = fixtures.check(self.root)
            self.assertEqual(len(errors), 1, (data, errors))
            self.assertTrue(errors[0].startswith("shared/fixtures/note/valid/b.json: "), errors)

    def test_no_fixture_areas_pass(self):
        shutil.rmtree(self.root / "shared")
        self.assertEqual(fixtures.check(self.root), [])
        self.write(PENDING, "{}\n")
        self.assertEqual(fixtures.check(self.root), [])


if __name__ == "__main__":
    unittest.main()
