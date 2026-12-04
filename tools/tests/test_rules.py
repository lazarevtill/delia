import sys
import tempfile
import unittest
from pathlib import Path

TOOLS = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(TOOLS))

from delialib import rules  # noqa: E402

SPEC = """# Detection

Scope.

## Rules

- **R1** A call starts a recording.
- **R2** A call ends it.
"""


class RulesTree(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name)

    def write(self, rel, text=""):
        path = self.root / rel
        path.parent.mkdir(parents=True, exist_ok=True)
        with open(path, "w", encoding="utf-8", newline="\n") as f:
            f.write(text)


class Rules(RulesTree):
    def test_untagged_rule_and_dangling_tag(self):
        self.write("docs/specs/detection.md", SPEC)
        self.write("apps/windows/crates/core/tests/detect.rs", "// spec: detection R1 R7\n")
        errors = rules.check(self.root)
        self.assertEqual(len(errors), 2, errors)
        self.assertTrue(errors[0].startswith("apps/windows/crates/core/tests/detect.rs:1: "), errors)
        self.assertIn("R7", errors[0])
        self.assertTrue(errors[1].startswith("docs/specs/detection.md:8: "), errors)
        self.assertIn("R2", errors[1])

    def test_retired_and_manual_rules_need_no_tag(self):
        self.write("docs/specs/detection.md", SPEC + "- **R3 (retired)** Gone.\n- **R4** (manual) Looks right.\n- **R5** (retired) Gone too.\n- **R6 (manual)** Looks right too.\n")
        self.write("apps/mac/Tests/DeliaCoreTests/DetectTests.swift", "// spec: detection R1 R2\n")
        self.assertEqual(rules.check(self.root), [])

    def test_a_marker_in_the_text_of_a_rule_does_not_mark_it(self):
        self.write("docs/specs/detection.md", SPEC + "- **R3** The (manual) mode and a (retired) one are described here. (manual)\n- **R4**(manual) No space after the label.\n")
        self.write("apps/mac/Tests/A.swift", "// spec: detection R1 R2\n")
        errors = rules.check(self.root)
        self.assertEqual(len(errors), 2, errors)
        self.assertIn("R3", errors[0])
        self.assertIn("R4", errors[1])

    def test_malformed_items_in_the_rules_section_are_reported(self):
        head = "# D\n\nScope.\n\n## Rules\n\n"
        for item in ("- R1 Plain.", "1. **R1** Numbered.", "-  **R1** Two spaces.", "- **R1a** Suffix.", "* Plain bullet.", "+ **R1** Plus.", "- **R1.** Dot."):
            self.write("docs/specs/x.md", head + item + "\n")
            errors = rules.check(self.root)
            self.assertEqual(errors, ["docs/specs/x.md:7: not a rule; write '- **R<n>** …'"], item)

    def test_sub_bullets_prose_and_other_sections_are_not_malformed_rules(self):
        self.write("docs/specs/x.md", "# D\n\nScope.\n\n## Rules\n\nSome prose.\n\n- **R1** A.\n  - a detail\n    1. a numbered detail\n\n| a | b |\n|---|---|\n\n### Sub\n\n- **R2** B.\n\n## Settings\n\n- plain bullet\n1. numbered\n")
        self.write("apps/windows/tests/a.rs", "// spec: x R1 R2\n")
        self.assertEqual(rules.check(self.root), [])

    def test_a_heading_that_starts_with_rules_but_is_not_exactly_it_is_reported(self):
        for heading in ("## Rules and limits", "## Rulesets", "## Rules:"):
            self.write("docs/specs/x.md", f"# D\n\nScope.\n\n{heading}\n\n- **R1** A.\n")
            errors = rules.check(self.root)
            self.assertEqual(errors, ["docs/specs/x.md:5: the rules heading must be exactly '## Rules'"], heading)

    def test_a_rules_heading_in_another_case_or_level_is_reported(self):
        for heading in ("## rules", "### Rules", "##  Rules", "#### RULES and limits"):
            self.write("docs/specs/x.md", f"# D\n\nScope.\n\n{heading}\n\n- **R1** A.\n")
            errors = rules.check(self.root)
            self.assertEqual(errors, ["docs/specs/x.md:5: the rules heading must be exactly '## Rules'"], heading)

    def test_an_indented_rules_heading_is_reported(self):
        for heading in ("  ## Rules", " ## rules", "   ### Rules and limits"):
            self.write("docs/specs/x.md", f"# D\n\nScope.\n\n{heading}\n\n- **R1** A.\n")
            errors = rules.check(self.root)
            self.assertEqual(errors, ["docs/specs/x.md:5: the rules heading must be exactly '## Rules'"], heading)

    def test_the_title_and_a_rules_subheading_inside_rules_are_not_reported(self):
        self.write("docs/specs/x.md", "# Rules engine\n\nScope.\n\n## Rules\n\n### Rules for capture\n\n- **R1** A.\n")
        self.write("apps/windows/tests/a.rs", "// spec: x R1\n")
        self.assertEqual(rules.check(self.root), [])

    def test_an_indented_rule_is_reported(self):
        self.write("docs/specs/x.md", "# D\n\nScope.\n\n## Rules\n\n- **R1** A.\n  - **R2** Indented under R1.\n    1. **R3** Numbered and indented.\n  - a detail about **R1**\n")
        self.write("apps/windows/tests/a.rs", "// spec: x R1\n")
        problem = "an indented rule is not read; write '- **R<n>** …' at the start of the line"
        self.assertEqual(rules.check(self.root), [f"docs/specs/x.md:8: {problem}", f"docs/specs/x.md:9: {problem}"])

    def test_tag_naming_a_retired_rule_or_an_unknown_spec_is_reported(self):
        self.write("docs/specs/detection.md", SPEC + "- **R3 (retired)** Gone.\n")
        self.write("apps/mac/Tests/A.swift", "// spec: detection R1 R2 R3\n// spec: nothing R1\n")
        errors = rules.check(self.root)
        self.assertEqual(len(errors), 2, errors)
        self.assertTrue(errors[0].startswith("apps/mac/Tests/A.swift:1: "), errors)
        self.assertIn("R3", errors[0])
        self.assertIn("retired", errors[0])
        self.assertTrue(errors[1].startswith("apps/mac/Tests/A.swift:2: "), errors)
        self.assertIn("nothing", errors[1])

    def test_duplicate_rule_number_is_reported(self):
        self.write("docs/specs/detection.md", SPEC + "- **R1** Again.\n")
        self.write("apps/windows/tests/a.rs", "// spec: detection R1 R2\n")
        errors = rules.check(self.root)
        self.assertEqual(len(errors), 1, errors)
        self.assertTrue(errors[0].startswith("docs/specs/detection.md:9: "), errors)
        self.assertIn("duplicate", errors[0])

    def test_only_test_files_carry_tags(self):
        self.write("docs/specs/detection.md", SPEC)
        self.write("apps/windows/shell/src/lib.rs", "// spec: detection R1 R2\n")
        self.assertEqual(len(rules.check(self.root)), 2)
        self.write("apps/windows/shell/src/lib.rs", "// spec: detection R1\n#[cfg(test)]\nmod t {} // spec: detection R2\n")
        self.assertEqual(rules.check(self.root), [])

    def test_a_test_file_is_found_by_its_folder_not_by_a_word_in_its_path(self):
        self.write("docs/specs/detection.md", SPEC)
        for rel, tagged in (
            ("apps/windows/crates/delia-latest/src/a.ts", False),
            ("apps/windows/crates/delia-latest/src/a.rs", False),
            ("apps/windows/scripts/contest.mjs", False),
            ("apps/windows/crates/core/tests/a.rs", True),
            ("apps/windows/ui/tests/a.test.ts", True),
            ("apps/mac/Packages/DeliaCore/Tests/DeliaCoreTests/ATests.swift", True),
            ("apps/mac/AppTests/LaunchTests.swift", True),
        ):
            self.write(rel, "// spec: detection R1 R2\n")
            self.assertEqual(len(rules.check(self.root)), 0 if tagged else 2, rel)
            (self.root / rel).unlink()

    def test_every_spec_of_a_tag_is_checked(self):
        self.write("docs/specs/detection.md", SPEC)
        self.write("docs/specs/other.md", SPEC.replace("Detection", "Other"))
        self.write("apps/windows/tests/a.rs", "// spec: detection R1 R2 other R1 R2\n")
        self.assertEqual(rules.check(self.root), [])
        self.write("apps/windows/tests/a.rs", "// spec: detection R1 R2 other R1 R9 gone R1\n")
        errors = rules.check(self.root)
        self.assertEqual(len(errors), 3, errors)  # other's R9, gone, and other's R2 untagged
        self.assertTrue(any("R9 is not a rule of docs/specs/other.md" in e for e in errors), errors)
        self.assertTrue(any("'spec: gone R1' names no spec" in e for e in errors), errors)

    def test_a_tool_test_tags_in_a_comment_line_only(self):
        self.write("docs/specs/detection.md", SPEC)
        self.write("tools/tests/test_a.py", "    # spec: detection R1 R9\n")
        errors = rules.check(self.root)
        self.assertEqual(len(errors), 2, errors)  # R9, and R2 untagged
        self.write("tools/tests/test_a.py", '    self.write("a.rs", "// spec: detection R9\\n")\n    # spec: detection R1 R2\n')
        self.assertEqual(rules.check(self.root), [])

    def test_build_folders_are_skipped(self):
        self.write("docs/specs/detection.md", SPEC)
        self.write("apps/windows/target/tests/a.rs", "// spec: detection R1 R2\n")
        self.write("apps/windows/ui/node_modules/x/tests/a.ts", "// spec: detection R1 R2\n")
        self.write("tools/tests/__pycache__/test_a.cpython-314.pyc", "# spec: detection R1 R2\n")
        self.assertEqual(len(rules.check(self.root)), 2)

    def test_rules_are_read_only_from_the_rules_section(self):
        self.write("docs/specs/detection.md", "# D\n\nScope.\n\n## Rules\n\n- **R1** A.\n\n```\n- **R2** In a fence.\n```\n\n## Settings\n\n- **R3** Elsewhere.\n")
        self.write("apps/windows/tests/a.rs", "// spec: detection R1\n")
        self.assertEqual(rules.check(self.root), [])

    def test_tag_needs_the_exact_grammar(self):
        self.write("docs/specs/detection.md", SPEC)
        self.write("apps/windows/tests/a.rs", "// spec:detection R1\n// spec: detection R1,R2\n// spec: detection\n")
        errors = rules.check(self.root)
        self.assertEqual(len(errors), 1, errors)  # only R1 of the second line counts; R2 stays untagged
        self.assertIn("R2", errors[0])

    def test_unreadable_spec_is_an_error_line(self):
        self.write("docs/specs/bom.md", "﻿# B\n\nScope.\n")
        self.write("apps/windows/tests/a.rs", "// spec: bom R1\n")
        errors = rules.check(self.root)
        self.assertEqual(len(errors), 1, errors)
        self.assertTrue(errors[0].startswith("docs/specs/bom.md: "), errors)

    def test_rules_of_fully_pending_area_are_not_required(self):
        self.write("docs/specs/detection.md", SPEC)
        self.write("shared/fixtures/detection/a.json", "{}\n")
        self.write("shared/fixtures/pending.json", '{"detection": ["windows", "mac", "linux"]}\n')
        self.assertEqual(rules.check(self.root), [])
        self.write("apps/windows/tests/a.rs", "// spec: detection R9\n")
        errors = rules.check(self.root)
        self.assertEqual(len(errors), 1, errors)  # a tag is still checked
        self.assertIn("R9", errors[0])
        self.write("shared/fixtures/pending.json", '{"detection": ["mac"]}\n')
        self.assertEqual(len(rules.check(self.root)), 3)  # pending on one platform: R1 and R2 need tags again

    def test_no_specs_and_no_apps_pass(self):
        self.assertEqual(rules.check(self.root), [])


if __name__ == "__main__":
    unittest.main()
