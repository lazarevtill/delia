import copy
import sys
import unittest
from pathlib import Path
sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from delialib import strings

class MacStrings(unittest.TestCase):
    def test_mac_only_entry_keeps_both_windows_outputs_unchanged(self):
        catalog = {'languages': ['en', 'ru'], 'strings': {'record.start': {'en': 'Record', 'ru': 'Записать'}}}
        before = strings._render(catalog)
        extended = copy.deepcopy(catalog)
        extended['strings']['capture.mic-usage'] = {'en': 'Microphone', 'ru': 'Микрофон', 'platforms': ['mac']}
        self.assertEqual(strings._problems(extended), [])
        after = strings._render(extended)
        self.assertEqual(after[strings.RUST], before[strings.RUST])
        self.assertEqual(after[strings.TS], before[strings.TS])
        self.assertIn('captureMicUsage', after[strings.SWIFT])
