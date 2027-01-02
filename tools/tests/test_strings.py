import contextlib
import io
import json
import sys
import tempfile
import unittest
from pathlib import Path

TOOLS = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(TOOLS))

import delia  # noqa: E402
from delialib import docs, strings  # noqa: E402

TS, RUST, SWIFT = strings.GENERATED
SAMPLE = {
    "tray.open": {"en": "Open Delia", "ru": "Открыть Delia", "es": "Abrir Delia"},
    "setup.progress": {"en": "{0} of {1} done", "ru": "Готово {0} из {1}", "es": "{0} de {1} listos"},
    "setup.step.os-version": {"en": "Checking the system version", "ru": "Проверка версии системы", "es": "Comprobando la versión del sistema"},
}


class StringsTree(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name)

    def write(self, rel, text):
        path = self.root / rel
        path.parent.mkdir(parents=True, exist_ok=True)
        with open(path, "w", encoding="utf-8", newline="\n") as f:
            f.write(text)

    def catalog(self, entries=SAMPLE):
        text = json.dumps({"languages": ["en", "ru", "es"], "strings": entries}, ensure_ascii=False, indent=2)
        self.write(strings.CATALOG, text + "\n")

    def generate(self, entries=SAMPLE):
        """Write the catalog and the generated files."""
        self.catalog(entries)
        self.assertEqual(strings.write(self.root), [])

    def use_every_key(self, entries=SAMPLE):
        """Write a source file that uses every sample key, so only other rules can fail."""
        accessors = {
            "tray.open": "S.trayOpen()",
            "setup.progress": "S.setupProgress(a, b)",
            "setup.step.os-version": "S.setupStepOsVersion()",
        }
        used = " ".join(accessors[key] for key in entries if key in accessors)
        if used:
            self.write("apps/windows/ui/src/lib/users.ts", f"const t = [{used}];" + chr(10))

    def read(self, rel):
        return (self.root / rel).read_bytes()

    def run_cli(self, *argv):
        out, err = io.StringIO(), io.StringIO()
        with contextlib.redirect_stdout(out), contextlib.redirect_stderr(err):
            code = delia.main(list(argv), root=self.root)
        return code, out.getvalue(), err.getvalue()


class Generated(StringsTree):
    def test_installer_messages_have_fixed_arguments_and_cannot_add_nsis_syntax(self):
        entries = {}
        for key, args in strings.NSIS_ARGS.items():
            text = "Text " + " ".join(f"{{{i}}}" for i in reversed(range(len(args))))
            entries[key] = {**dict.fromkeys(strings.LANGUAGES, text), "platforms": ["windows"]}
        self.generate(entries)
        self.assertEqual(strings.check(self.root), [])
        for path in strings.NSIS_FILES.values():
            self.assertIn(b"Text ${VERSION} ${PRODUCTNAME}", self.read(path))
        for path in strings.GENERATED:
            self.assertNotIn(b"nstaller", self.read(path))

        key = "installer.webview2-install-error"
        for invalid in ("", "no code", "{0} {1}", '" {0}', "$0 {0}", "\\n {0}"):
            with self.subTest(invalid=invalid):
                entries[key]["ru"] = invalid
                self.catalog(entries)
                self.assertTrue(any(key in error for error in strings.write(self.root)))
        del entries[key]
        self.catalog(entries)
        self.assertIn(f"{key}: missing NSIS message", strings.check(self.root))
        for path in strings.NSIS_FILES.values():
            self.assertIn(b"Text $Webview2InstallExitCode", self.read(path))

    def test_linux_copy_changes_only_the_shared_desktop_accessors(self):
        # spec: setup R24. Linux never tells a user to open Windows Settings.
        entry = dict(SAMPLE["setup.progress"])
        entry["linux"] = {"en": "Linux {0} of {1}", "ru": "Linux {0} из {1}", "es": "Linux {0} de {1}"}
        self.generate({"setup.progress": entry})
        ts, rust, swift = [self.read(path).decode() for path in (TS, RUST, SWIFT)]
        self.assertIn('deliaPlatform', ts)
        self.assertIn('Linux {0} of {1}', ts)
        self.assertIn('cfg!(target_os = "linux")', rust)
        self.assertIn('Linux {0} of {1}', rust)
        self.assertNotIn('Linux {0} of {1}', swift)

    def test_accessor_names(self):
        self.assertEqual((strings.camel("tray.open"), strings.snake("tray.open")), ("trayOpen", "tray_open"))
        self.assertEqual(strings.camel("setup.step.os-version"), "setupStepOsVersion")
        self.assertEqual(strings.snake("setup.step.os-version"), "setup_step_os_version")

    def test_placeholders_become_arguments(self):
        self.generate()
        ts, rust, swift = (self.read(p).decode("utf-8") for p in (TS, RUST, SWIFT))
        self.assertIn("setupProgress(a0: string, a1: string)", ts)
        self.assertIn("static func setupProgress(_ a0: String, _ a1: String) -> String", swift)
        self.assertIn("pub fn setup_progress(a0: &str, a1: &str) -> String", rust)
        self.assertIn("trayOpen()", ts)
        self.assertIn("static func trayOpen() -> String", swift)
        self.assertIn("static func each<T>(_ text: () -> T) -> [T]", swift)
        self.assertIn("pub fn tray_open() -> String", rust)
        self.assertIn("setupStepOsVersion()", ts)
        self.assertIn("pub fn setup_step_os_version() -> String", rust)

    def test_rust_gives_a_text_in_each_language_on_request(self):
        # A rule that must know a text in every language, whatever Windows' own, asks for each one.
        self.generate()
        rust = self.read(RUST).decode("utf-8")
        self.assertIn("pub fn each<T>(text: impl Fn() -> T) -> [T; 3] {", rust)
        self.assertIn('pub const LANGUAGES: [&str; 3] = ["en", "ru", "es"];', rust)
        self.assertIn("LANGUAGES.map(", rust)
        self.assertIn("if let Some(each) = EACH.with(std::cell::Cell::get) {", rust)
        self.assertIn("assert_eq!(each(lang), [\"en\", \"ru\", \"es\"]);", rust)

    # spec: setup R24
    def test_rust_speaks_the_language_chosen_in_settings_on_every_thread(self):
        # Settings' Language: every accessor speaks it from then on, until Windows' own is chosen again; each still
        # asks for every language.
        self.generate()
        rust = self.read(RUST).decode("utf-8")
        self.assertIn("pub fn choose(language: Option<&str>) {", rust)
        self.assertIn("static CHOSEN: std::sync::atomic::AtomicUsize", rust)
        each, chosen, system = (rust.index(text) for text in (
            "if let Some(each) = EACH.with(std::cell::Cell::get) {",
            "if let Some(chosen) = CHOSEN.load(std::sync::atomic::Ordering::Relaxed).checked_sub(1) {",
            "super::locale::language()"))
        self.assertLess(each, chosen)
        self.assertLess(chosen, system)
        self.assertIn(
            "    // spec: setup R24\n    #[cfg(test)]\n    #[test]\n"
            "    fn a_chosen_language_speaks_on_every_thread_until_windows_own_is_chosen_again() {",
            rust,
        )

    # spec: summary R23
    def test_typescript_gives_a_text_in_each_language_on_request(self):
        # The page knows the names Delia gave speakers in every language, as the window's language can change.
        self.generate()
        ts = self.read(TS).decode("utf-8")
        self.assertIn("export function each<T>(text: () => T): T[] {", ts)
        asked, shell = ts.index("if (asked !== null) {"), ts.index("const shell = ")
        self.assertLess(asked, shell)

    # spec: setup R24
    def test_typescript_exports_each_label_without_shadowing_keywords_or_the_language_source(self):
        self.generate({key: {"en": "Open", "ru": "Открыть", "es": "Abrir", "platforms": ["windows"]}
                       for key in ("default", "navigator", "asked")})
        ts = self.read(TS).decode("utf-8")
        for name in ("default", "navigator", "asked"):
            self.assertIn(f"function _{name}(): string", ts)
            self.assertIn(f"export {{ _{name} as {name} }}", ts)
        self.assertNotIn("export const S =", ts)

    def test_files_are_lf_utf8_with_the_header(self):
        self.generate()
        self.use_every_key()
        for rel in strings.GENERATED:
            data = self.read(rel)
            self.assertTrue(data.startswith(b"// Generated by tools/delia.py strings. Do not edit.\n"), rel)
            self.assertTrue(data.endswith(b"\n") and not data.endswith(b"\n\n"), rel)
            self.assertNotIn(b"\r", data, rel)
            self.assertIn("Открыть Delia".encode("utf-8"), data, rel)  # Cyrillic as-is, not escaped
        self.assertEqual(strings.check(self.root), [])

    def test_texts_are_quoted_for_all_three_languages(self):
        entries = {"error.quote": {"en": 'Say "hi" \\ it\'s {0}', "ru": 'Скажи "привет" \\ {0}', "es": 'Di "hola" \\ {0}'}}
        self.generate(entries)
        for rel in strings.GENERATED:
            self.assertIn('"Say \\"hi\\" \\\\ it\'s {0}"', self.read(rel).decode("utf-8"), rel)

    def test_invalid_catalog_writes_nothing(self):
        self.generate()
        for rel in strings.GENERATED:
            (self.root / rel).unlink()
        self.catalog({"tray.open": {"en": "Open Delia", "es": "Abrir Delia"}})
        self.assertEqual(len(strings.write(self.root)), 1)
        self.assertFalse(any((self.root / rel).exists() for rel in strings.GENERATED))


class Staleness(StringsTree):
    def test_stale_generated_file_is_reported(self):
        self.generate()
        self.use_every_key()
        self.write(RUST, self.read(RUST).decode("utf-8").replace("Open Delia", "Open Delib"))
        errors = strings.check(self.root)
        self.assertEqual(len(errors), 1, errors)
        self.assertIn(RUST, errors[0])
        self.assertIn("stale", errors[0])

    def test_crlf_generated_file_is_reported(self):
        self.generate()
        self.use_every_key()
        (self.root / TS).write_bytes(self.read(TS).replace(b"\n", b"\r\n"))
        errors = strings.check(self.root)
        self.assertEqual(len(errors), 1, errors)
        self.assertIn(TS, errors[0])
        self.assertIn("stale", errors[0])

    def test_missing_generated_file_is_reported(self):
        self.generate()
        self.use_every_key()
        (self.root / SWIFT).unlink()
        errors = strings.check(self.root)
        self.assertEqual(len(errors), 1, errors)
        self.assertIn(SWIFT, errors[0])

    def test_no_catalog_passes_but_orphan_generated_files_do_not(self):
        self.assertEqual(strings.check(self.root), [])
        self.write(SWIFT, "// Generated by tools/delia.py strings. Do not edit.\n")
        errors = strings.check(self.root)
        self.assertEqual(len(errors), 1, errors)
        self.assertIn(SWIFT, errors[0])


class Usage(StringsTree):
    def test_unused_key_is_reported(self):
        self.generate()
        self.write("apps/windows/ui/src/App.svelte", "<p>{S.trayOpen()}</p>\n<p>{S.setupStepOsVersionExtra()}</p>\n")
        self.write("apps/windows/shell/src/main.rs", "let t = s::setup_progress(a, b);\n")
        errors = strings.check(self.root)
        self.assertEqual(len(errors), 1, errors)
        self.assertIn("setup.step.os-version", errors[0])

    def test_each_language_uses_its_own_accessor_form(self):
        self.generate()
        self.write("apps/mac/App/Main.swift", "Text(S.trayOpen())\nText(S.setupProgress(a, b))\nText(S.setupStepOsVersion())\n")
        self.write("apps/windows/ui/src/lib/x.ts", "const t = S.setupStepOsVersion();\n")
        self.assertEqual(strings.check(self.root), [])
        self.write("apps/mac/App/Main.swift", "Text(s::trayOpen())\n")  # the Rust form does not count in Swift
        self.write("apps/windows/shell/src/main.rs", "let t = S.setup_progress(a, b); s::tray_open;\n")
        self.assertEqual(len(strings.check(self.root)), 2)

    def test_generated_files_and_build_folders_do_not_count_as_users(self):
        self.generate()
        self.write(TS, "S.trayOpen S.setupProgress S.setupStepOsVersion\n")
        self.write("apps/windows/ui/node_modules/x/index.ts", "S.trayOpen\n")
        self.write("apps/windows/shell/target/x.rs", "s::tray_open()\n")
        errors = [e for e in strings.check(self.root) if "stale" not in e]
        self.assertEqual(len(errors), 3, errors)


class CatalogRules(StringsTree):
    def test_linux_overrides_require_the_same_placeholders_and_three_languages(self):
        entry = dict(SAMPLE["setup.progress"])
        entry["linux"] = {"en": "{0}", "ru": "{0}", "es": "{0}"}
        errors = strings._problems({"languages": strings.LANGUAGES, "strings": {"setup.progress": entry}})
        self.assertTrue(any("Linux placeholders differ" in error for error in errors), errors)
        entry["linux"] = {"en": "{0} of {1}"}
        errors = strings._problems({"languages": strings.LANGUAGES, "strings": {"setup.progress": entry}})
        self.assertTrue(any("missing language ru" in error for error in errors), errors)

    def errors(self, entries):
        self.catalog(entries)
        return strings.check(self.root)

    def test_placeholder_mismatch_is_reported(self):
        errors = self.errors({"setup.progress": {"en": "{0} of {1} done", "ru": "Готово {0} из {1}", "es": "Listo"}})
        self.assertEqual(len(errors), 1, errors)
        self.assertIn("setup.progress", errors[0])
        self.generate({"a.c": {"en": "{0} {0}", "ru": "{0}", "es": "{0}"}})  # a repeat is one argument
        self.write("apps/windows/ui/src/lib/users.ts", "const t = [S.aC(a)];" + chr(10))
        self.assertEqual(strings.check(self.root), [])

    def test_missing_language_is_reported(self):
        errors = self.errors({"tray.open": {"en": "Open Delia", "es": "Abrir Delia"}, "tray.quit": {"en": "Quit", "ru": "", "es": "Salir"}})
        self.assertEqual(len(errors), 2, errors)
        self.assertIn("tray.open", errors[0])
        self.assertIn("ru", errors[0])
        self.assertIn("tray.quit", errors[1])

    def test_a_lone_surrogate_is_an_error_line_not_a_crash(self):
        # JSON's \ud800 escape is half of a pair; UTF-8 cannot hold it alone.
        catalog = {"languages": ["en", "ru", "es"], "strings": {"tray.open": {"en": "Open \ud800", "ru": "Открыть", "es": "Abrir"}}}
        self.write(strings.CATALOG, json.dumps(catalog) + "\n")
        self.assertEqual(strings.write(self.root), ["tray.open: the en text is not Unicode text: a lone surrogate"])
        errors = strings.check(self.root)
        self.assertEqual(errors, ["tray.open: the en text is not Unicode text: a lone surrogate"])

    def test_bad_placeholders_are_reported(self):
        errors = self.errors({"a.b": {"en": "{1} only", "ru": "{1}", "es": "{1}"}, "a.c": {"en": "{ 0 }", "ru": "{0}", "es": "{0}"}})
        self.assertEqual(len(errors), 4, errors)  # a skipped index in all three languages, and a stray brace
        self.assertTrue(all(e.startswith(("a.b", "a.c")) for e in errors), errors)

    def test_bad_keys_are_reported(self):
        entry = {"en": "x", "ru": "x", "es": "x"}
        errors = self.errors({"Tray.Open": entry, "tray_open": entry, "a-b.c": entry, "a.b-c": entry, "lang": entry, "each": entry, "choose": entry})
        self.assertEqual(len(errors), 6, errors)  # two bad keys, one clash, three reserved helper names

    def test_duplicate_json_key_and_bad_json_are_reported(self):
        self.write(strings.CATALOG, '{"languages": ["en", "ru", "es"], "strings": {"a.b": {"en": "x", "ru": "x", "es": "x"}, "a.b": {"en": "y", "ru": "y", "es": "y"}}}\n')
        errors = strings.check(self.root)
        self.assertEqual(len(errors), 1, errors)
        self.assertIn("a.b", errors[0])
        self.write(strings.CATALOG, "{")
        self.assertEqual(len(strings.check(self.root)), 1)

    def test_languages_must_be_en_and_ru(self):
        self.write(strings.CATALOG, '{"languages": ["en", "de"], "strings": {}}\n')
        self.assertEqual(len(strings.check(self.root)), 1)


class Cli(StringsTree):
    def test_strings_command_writes_and_check_runs_the_strings_check(self):
        self.catalog()
        self.use_every_key()
        self.write("docs/architecture/modules.md", "# Modules\n\nThe modules `apps/windows/crates/delia-strings` and `apps/mac/App`.\n")
        # The rule the generated Rust test names.
        self.write("docs/specs/setup.md", "# Guided setup\n\nThe language of `apps/windows/crates/delia-strings`.\n\n## Rules\n\n- **R24** Settings' Language.\n")
        self.write("docs/README.md", docs.index(self.root))
        code, out, err = self.run_cli("strings")
        self.assertEqual((code, out, err), (0, "", ""))
        self.assertTrue(all((self.root / rel).is_file() for rel in strings.GENERATED))
        self.assertEqual(self.run_cli("check"), (0, "", ""))
        self.write(TS, "stale\n")
        code, out, err = self.run_cli("check")
        self.assertEqual((code, out), (1, ""))
        self.assertEqual(err.splitlines(), strings.check(self.root))
        self.assertIn(TS, err)

    def test_strings_command_fails_on_a_bad_catalog(self):
        self.catalog({"tray.open": {"en": "x"}})
        code, out, err = self.run_cli("strings")
        self.assertEqual((code, out), (1, ""))
        self.assertIn("tray.open", err)


if __name__ == "__main__":
    unittest.main()
