import copy
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path
sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from delialib import strings

class MacStrings(unittest.TestCase):
    def test_mac_only_entry_keeps_both_windows_outputs_unchanged(self):
        catalog = {'languages': ['en', 'ru', 'es'], 'strings': {'record.start': {'en': 'Record', 'ru': 'Записать', 'es': 'Grabar'}}}
        before = strings._render(catalog)
        extended = copy.deepcopy(catalog)
        extended['strings']['capture.mic-usage'] = {'en': 'Microphone', 'ru': 'Микрофон', 'es': 'Micrófono', 'platforms': ['mac']}
        self.assertEqual(strings._problems(extended), [])
        after = strings._render(extended)
        self.assertEqual(after[strings.RUST], before[strings.RUST])
        self.assertEqual(after[strings.TS], before[strings.TS])
        self.assertIn('captureMicUsage', after[strings.SWIFT])

    def test_mac_only_catalog_keeps_the_empty_rust_prelude(self):
        catalog = {'languages': ['en', 'ru', 'es'], 'strings': {
            'capture.mic-usage': {'en': 'Microphone', 'ru': 'Микрофон', 'es': 'Micrófono', 'platforms': ['mac']},
        }}
        self.assertEqual(strings._problems(catalog), [])
        output = strings._render(catalog)
        self.assertIn(strings.RUST_PRELUDE, output[strings.RUST])
        self.assertTrue(output[strings.RUST].endswith('\n}\n'))
        self.assertNotIn('capture_mic_usage', output[strings.RUST])
        self.assertNotIn('captureMicUsage', output[strings.TS])
        self.assertIn('captureMicUsage', output[strings.SWIFT])

    def test_windows_only_catalog_keeps_the_empty_swift_prelude(self):
        catalog = {'languages': ['en', 'ru', 'es'], 'strings': {
            'record.start': {'en': 'Record', 'ru': 'Записать', 'es': 'Grabar', 'platforms': ['windows']},
        }}
        self.assertEqual(strings._problems(catalog), [])
        output = strings._render(catalog)
        self.assertIn(strings.SWIFT_PRELUDE, output[strings.SWIFT])
        self.assertTrue(output[strings.SWIFT].endswith('\n}\n'))
        self.assertNotIn('recordStart', output[strings.SWIFT])
        self.assertIn('record_start', output[strings.RUST])
        self.assertIn('recordStart', output[strings.TS])

    @unittest.skipUnless(sys.platform == 'darwin', 'Swift parsing runs on the Mac host')
    def test_single_platform_catalogs_generate_parseable_swift(self):
        for platform in ('mac', 'windows'):
            with self.subTest(platform=platform), tempfile.TemporaryDirectory() as folder:
                catalog = {'languages': ['en', 'ru', 'es'], 'strings': {
                    'record.start': {'en': 'Record', 'ru': 'Записать', 'es': 'Grabar', 'platforms': [platform]},
                }}
                path = Path(folder) / 'Strings.swift'
                path.write_text(strings._render(catalog)[strings.SWIFT], encoding='utf-8', newline='\n')
                result = subprocess.run(['swiftc', '-parse', str(path)], capture_output=True, text=True)
                self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
