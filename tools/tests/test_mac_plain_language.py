"""The Mac's visible strings use plain words (docs/development/strings.md, Plain words on the Mac)."""
import json
import re
import sys
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from delialib import strings

ROOT = Path(__file__).resolve().parents[2]
APP = ROOT / "apps/mac/App"


def mac_sources():
    return "\n".join(p.read_text(encoding="utf-8") for p in sorted(APP.rglob("*.swift")) if "Generated" not in p.parts)


def mac_visible():
    """{key: entry} of every catalog entry the Mac app shows: scoped to the Mac and called from its own sources."""
    catalog = json.loads((ROOT / strings.CATALOG).read_text(encoding="utf-8"))["strings"]
    source = mac_sources()
    return {key: entry for key, entry in catalog.items()
            if "mac" in entry.get("platforms", ["windows", "mac"])
            and re.search(rf"(?<![\w.])S\.{strings.camel(key)}\b", source)}


def problems(text, deny):
    """What makes one text not plain: a denied word or stem, an error code, or more than one sentence."""
    found = [w for w in deny["words"] if re.search(rf"(?<!\w){re.escape(w)}(?!\w)", text, re.IGNORECASE)]
    found += [s for s in deny["stems"] if re.search(rf"(?<!\w){re.escape(s)}", text, re.IGNORECASE)]
    found += re.findall(rf"(?<![\w{{}}]){deny['code']}(?!\w)", text)
    if re.search(r"[.!?…]\s+\S", text):
        found.append("two sentences")
    return found


class MacPlainLanguage(unittest.TestCase):
    deny = json.loads((ROOT / "shared/config/plain-language.json").read_text(encoding="utf-8"))

    # spec: setup R12 R21
    def test_every_mac_string_in_both_languages_is_one_plain_sentence(self):
        visible = mac_visible()
        self.assertGreater(len(visible), 100)
        bad = [f"{key} [{lang}]: {entry[lang]!r} -> {found}" for key, entry in visible.items() for lang in strings.LANGUAGES
               if (found := problems(entry[lang], self.deny))]
        if bad:
            self.fail("not plain on the Mac:\n" + "\n".join(bad))

    def test_the_check_rejects_jargon_codes_and_two_sentences(self):
        for text in ["Downloading the speech model", "Загрузка модели", "Needs 2 GB on the disk", "Failed: model-unavailable",
                     "It failed. Try again.", "Export as Markdown", "Свободно на диске", "the WAV file"]:
            self.assertNotEqual(problems(text, self.deny), [], text)
        for text in ["Getting Delia ready to transcribe", "Delia couldn't start; open it again.", "{0}.{1} GB", "Meeting · {0}"]:
            self.assertEqual(problems(text, self.deny), [], text)

    def test_the_mac_never_shows_raw_system_error_text(self):
        raw = [p.name for p in sorted(APP.rglob("*.swift")) if "localizedDescription" in p.read_text(encoding="utf-8")]
        self.assertEqual(raw, [])


if __name__ == "__main__":
    unittest.main()
