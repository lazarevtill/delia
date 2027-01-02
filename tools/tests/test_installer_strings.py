"""Tauri 2.13 NSIS language contract and the data-retention messages in the Windows installer."""
import json
from pathlib import Path
import re
import unittest

ROOT = Path(__file__).resolve().parents[2]
SHELL = ROOT / "apps/windows/shell"


class InstallerStrings(unittest.TestCase):
    def setUp(self):
        self.nsis = json.loads((SHELL / "tauri.conf.json").read_text(encoding="utf-8"))["bundle"]["windows"]["nsis"]

    def test_installer_contract_covers_the_locked_tauri_cli(self):
        lock = json.loads((SHELL.parent / "package-lock.json").read_text(encoding="utf-8"))
        self.assertEqual(
            lock["packages"]["node_modules/@tauri-apps/cli"]["version"],
            "2.13.1",
            "Compare the new CLI's NSIS messages and variables with all three installer files before updating this pin.",
        )

    def test_all_display_languages_use_their_own_custom_file(self):
        self.assertEqual(self.nsis["languages"], ["English", "Russian", "Spanish"])
        self.assertEqual(list(self.nsis["customLanguageFiles"]), self.nsis["languages"])

    def test_windows_bundle_contains_the_project_and_dependency_notices(self):
        resources = json.loads((SHELL / "tauri.conf.json").read_text(encoding="utf-8"))["bundle"]["resources"]
        files = {target: (SHELL / source).resolve() for source, target in resources.items()}
        required = {
            "NOTICE.md": ROOT / "NOTICE.md",
            "LICENSE": ROOT / "LICENSE",
            "LICENSE-ASSETS.md": ROOT / "LICENSE-ASSETS.md",
            "licenses/fluent-icons.txt": ROOT / "apps/windows/ui/src/assets/icons/LICENSE",
        }
        for name in ("Unicode-3.0.txt", "aws-lc-rs.txt", "aws-lc-sys.txt"):
            required["licenses/" + name] = ROOT / "shared/licenses" / name
        for target, expected in required.items():
            with self.subTest(target=target):
                self.assertEqual(files.get(target), expected)
                self.assertGreater(expected.stat().st_size, 0)

    def test_installer_has_current_tauri_messages_and_named_values(self):
        # Delia overrides the entire file, so a new Tauri message has no upstream fallback.
        for language, path in self.nsis["customLanguageFiles"].items():
            with self.subTest(language=language):
                lines = (SHELL / path).read_text(encoding="utf-8").splitlines()
                entries = {}
                for line in lines:
                    if line.startswith(";") or not line:
                        continue
                    match = re.fullmatch(r'LangString (\w+) \$\{LANG_' + language.upper() + r'\} "(.+)"', line)
                    self.assertIsNotNone(match, line)
                    key, text = match.groups()
                    self.assertNotIn(key, entries)
                    entries[key] = text
                self.assertIn("noPermissionToCloseApp", entries)
                self.assertEqual(entries.pop("choowHowToInstall", None), entries["chooseHowToInstall"])
                self.assertEqual(len(entries), 28)
                for key in ("noPermissionToCloseApp", "appRunning", "appRunningOkKill", "failedToKillApp"):
                    self.assertIn("{{product_name}}", entries[key])
                self.assertIn("$ExistingVersionKind", entries["olderOrUnknownVersionInstalled"])
                self.assertIn("$Webview2DownloadResult", entries["webview2DownloadError"])
                self.assertIn("$Webview2InstallExitCode", entries["webview2InstallError"])
                self.assertIn("${VERSION}", entries["alreadyInstalledLong"])
                self.assertIn("deleteAppData", entries)
                words = {
                    "English": ("recordings", "notes", "settings"),
                    "Russian": ("записи", "заметки", "настройки"),
                    "Spanish": ("grabaciones", "notas", "ajustes"),
                }
                for key in ("alreadyInstalledLong", "olderOrUnknownVersionInstalled", "newerVersionInstalled", "deleteAppData"):
                    for word in words[language]:
                        self.assertIn(word, entries[key].lower(), key)


if __name__ == "__main__":
    unittest.main()
