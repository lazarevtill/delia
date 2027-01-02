"""tools/meetings-fetch.sh: which WAV hashes it holds a set to on each platform. Runs the script's own Python, without
bash, ffmpeg or downloads."""
import hashlib
import io
import json
import re
import subprocess
import sys
import tempfile
import unittest
import wave
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
SCRIPT = ROOT / "tools/meetings-fetch.sh"
RECIPE = json.loads((ROOT / "shared/config/meetings.json").read_text(encoding="utf-8"))
PYTHON = re.search(r"<<'DELIA_PYTHON'\n(.*)\nDELIA_PYTHON\n", SCRIPT.read_text(encoding="utf-8"), re.S).group(1)


def wav(samples):
    buffer = io.BytesIO()
    with wave.open(buffer, "wb") as w:
        w.setparams((1, 2, 16000, 0, "NONE", "not compressed"))
        w.writeframes(bytes(2 * samples))
    return buffer.getvalue()


class MeetingsFetch(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name)
        self.out = self.root / "set"
        self.out.mkdir()
        self.items = []
        for id, kind, samples in (("en-a", "ami", 160), ("en-b", "voxpopuli", 320)):
            manifest = {"id": id, "language": "en", "startSeconds": 0, "endSeconds": samples / 16000,
                        "seconds": samples / 16000, "words": 2}
            (self.out / f"{id}.wav").write_bytes(wav(samples))
            (self.out / f"{id}.txt").write_bytes(b"two words\n")
            self.items.append({"manifest": manifest, "kind": kind, "meeting": id,
                               "wavSha256": hashlib.sha256(wav(samples)).hexdigest(),
                               "textSha256": hashlib.sha256(b"two words\n").hexdigest()})
        (self.out / "manifest.json").write_text(json.dumps({"items": [x["manifest"] for x in self.items]}), encoding="utf-8")

    def verify(self, decodes):
        recipe = {"defaultOutput": "set", "defaultCache": "cache", "csvFieldSizeLimit": 1000, "download": {"blockBytes": 4096},
                  "items": self.items, "platformDecodes": decodes,
                  "validation": {"languages": ["en"], "minimumSeconds": 0, "maximumSeconds": 1, "minimumWords": 1,
                                 "minimumMeetings": 1}}
        (self.root / "shared/config").mkdir(parents=True, exist_ok=True)
        (self.root / "shared/config/meetings.json").write_text(json.dumps(recipe), encoding="utf-8")
        return subprocess.run([sys.executable, "-I", "-", str(self.root / "tools/meetings-fetch.sh"), "--verify-only",
                               "--output", str(self.out)], input=PYTHON, capture_output=True, text=True, encoding="utf-8")

    def platform(self):
        """This host's platform key, as the script names it when it has no pinned decode for it."""
        result = self.verify({"elsewhere": {}})
        self.assertEqual(result.returncode, 1, result.stderr)
        return re.search(r"No pinned decode for (\S+);", result.stderr).group(1)

    def test_a_platform_without_a_map_holds_every_item_to_its_own_hash(self):
        key = self.platform()
        self.assertEqual(self.verify({key: {"ffmpegArgs": []}}).returncode, 0)
        (self.out / "en-b.wav").write_bytes(wav(320)[:-2] + b"\x01\x00")
        result = self.verify({key: {"ffmpegArgs": []}})
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("Checksum mismatch", result.stderr)

    def test_a_platform_map_overrides_only_the_items_it_names(self):
        key = self.platform()
        decoded = wav(320)[:-2] + b"\x01\x00"
        (self.out / "en-b.wav").write_bytes(decoded)
        pinned = {key: {"ffmpegArgs": ["-cpuflags", "0"], "wavSha256": {"en-b": hashlib.sha256(decoded).hexdigest()}}}
        self.assertEqual(self.verify(pinned).returncode, 0, "en-b by the map, en-a by its own hash")
        (self.out / "en-a.wav").write_bytes(decoded[:322])
        self.assertIn("Checksum mismatch", self.verify(pinned).stderr)

    def test_an_unpinned_platform_is_refused_before_reading_the_set(self):
        result = self.verify({"elsewhere": {}})
        self.assertEqual(result.returncode, 1)
        self.assertIn("the meeting set is pinned on: elsewhere", result.stderr)

    def check_decoder(self, version="9.1", mismatch=False):
        key = self.platform()
        # Only a compressed source is in the cache. The check must never ask for AMI or text.
        data = b"encoded source"
        cache = self.root / "cache"
        cache.mkdir(exist_ok=True)
        (cache / "source").write_bytes(data)
        self.items[0]["audioSource"] = "raw"
        self.items[1]["audioSource"] = "compressed"
        audio = {"id": "compressed", "path": "source", "bytes": len(data), "sha256": hashlib.sha256(data).hexdigest()}
        if mismatch:
            self.items[1]["wavSha256"] = "0" * 64
        recipe = {"defaultOutput": "unused", "defaultCache": "cache", "csvFieldSizeLimit": 1000,
                  "download": {"blockBytes": 4096, "workers": 1}, "decodePaddingSeconds": 0, "ffmpegVersion": "9.1",
                  "items": self.items, "sources": [audio, {"id": "other"}],
                  "platformDecodes": {key: {"ffmpegArgs": ["-cpuflags", "0"], "ffmpegBuild": "test"}}}
        (self.root / "shared/config/meetings.json").write_text(json.dumps(recipe), encoding="utf-8")
        fake = f"""import shutil, subprocess
shutil.which = lambda name: name
subprocess.check_output = lambda cmd, text: 'ffmpeg version {version}-essentials_build-www.gyan.dev'
def convert(cmd, check):
    assert check and cmd[4:6] == ['-cpuflags', '0']
    Path(cmd[-1]).write_bytes(bytes(640))
subprocess.run = convert
"""
        return subprocess.run([sys.executable, "-I", "-", str(self.root / "tools/meetings-fetch.sh"), "--check-decoder"],
                              input=fake + PYTHON, capture_output=True, text=True, encoding="utf-8")

    # spec: speech R9 R10
    def test_decoder_check_only_compares_compressed_audio_and_never_replaces_the_set(self):
        result = self.check_decoder()
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("1 decoded WAV", result.stdout)
        self.assertFalse((self.root / "unused").exists())

    # spec: speech R9 R10
    def test_decoder_check_rejects_a_different_binary_version_or_changed_audio(self):
        for version in ("9.10", "9.1.1", "9.0.2", "n9.1-dev"):
            result = self.check_decoder(version)
            self.assertNotEqual(result.returncode, 0)
            self.assertIn("requires FFmpeg 9.1", result.stderr)
        result = self.check_decoder(mismatch=True)
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("en-b " + hashlib.sha256(wav(320)).hexdigest(), result.stdout)
        self.assertFalse((self.root / "unused").exists())


class Recipe(unittest.TestCase):
    def test_the_mac_decodes_as_its_hashes_were_made(self):
        # The items' own hashes are the Mac output. The Mac gets no other arguments and no override.
        self.assertEqual(RECIPE["platformDecodes"]["macos-arm64"]["ffmpegArgs"], [])
        self.assertNotIn("wavSha256", RECIPE["platformDecodes"]["macos-arm64"])

    def test_windows_pins_every_decoded_item_and_no_raw_one(self):
        windows = RECIPE["platformDecodes"]["windows-x86_64"]
        archive = windows["archive"]
        self.assertIn("/" + RECIPE["ffmpegVersion"] + "/", archive["url"])
        self.assertRegex(archive["sha256"], "^[0-9a-f]{64}$")
        self.assertGreater(archive["bytes"], 0)
        self.assertEqual(windows["ffmpegArgs"], ["-cpuflags", "0"], "the C path: the same bytes on every x86-64 CPU")
        decoded = [x["manifest"]["id"] for x in RECIPE["items"] if x["kind"] != "ami"]
        self.assertEqual(list(windows["wavSha256"]), decoded, "in manifest order")
        for spec in RECIPE["items"]:
            self.assertRegex(windows["wavSha256"].get(spec["manifest"]["id"], spec["wavSha256"]), "^[0-9a-f]{64}$")


if __name__ == "__main__":
    unittest.main()
