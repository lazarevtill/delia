import errno
import hashlib
import http.client
import http.server
import io
import json
import ssl
import sys
import tempfile
import threading
import unittest
import urllib.error
from unittest import mock
from pathlib import Path

TOOLS = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(TOOLS))

import delia  # noqa: E402
from delialib import models, notice  # noqa: E402

BODY = b"model bytes " * 1000


def row(name, url, body=BODY):
    return {
        "name": name,
        "url": url,
        "sha256": hashlib.sha256(body).hexdigest(),
        "size": len(body),
        "license": "MIT",
        "origin": "a test model",
        "allowedRedirectHosts": ["127.0.0.1"],
    }


class Server(http.server.ThreadingHTTPServer):
    """Serves BODY at every path and counts the requests."""

    def __init__(self):
        self.requests = 0
        server = self

        class Handler(http.server.BaseHTTPRequestHandler):
            def do_GET(self):
                server.requests += 1
                self.send_response(200)
                self.send_header("Content-Length", str(len(BODY)))
                self.end_headers()
                self.wfile.write(BODY)

            def log_message(self, *args):
                pass

        super().__init__(("127.0.0.1", 0), Handler)
        threading.Thread(target=self.serve_forever, daemon=True).start()

    @property
    def url(self):
        return f"http://127.0.0.1:{self.server_address[1]}"


class Models(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name)
        self.models = self.root / "models"
        self.server = Server()
        self.addCleanup(self.server.server_close)
        self.addCleanup(self.server.shutdown)

    def manifest(self, rows):
        path = self.root / models.default_manifest()
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(json.dumps(rows) + "\n", encoding="utf-8")

    def test_fetches_nested_rows_and_checks_size_and_sha256(self):
        self.manifest([
            row("a-set/Encoder.mlmodelc/weights/weight.bin", self.server.url + "/weight.bin"),
            row("a-set/vocab.json", self.server.url + "/vocab.json"),
            row("other-set/x.bin", self.server.url + "/x.bin"),
        ])
        out = io.StringIO()
        self.assertEqual(models.fetch(self.root, self.models, "a-set", out=out), [])
        self.assertEqual((self.models / "a-set/Encoder.mlmodelc/weights/weight.bin").read_bytes(), BODY)
        self.assertEqual((self.models / "a-set/vocab.json").read_bytes(), BODY)
        self.assertFalse((self.models / "other-set").exists(), "only the named set")
        self.assertEqual(self.server.requests, 2)
        self.assertEqual(sorted(p.name for p in (self.models / "a-set").rglob("*.part")), [])
        # R4: a file already in place with its size and sha256 is not fetched again.
        self.assertEqual(models.fetch(self.root, self.models, "a-set", out=out), [])
        self.assertEqual(self.server.requests, 2)
        self.assertIn("a-set/vocab.json: present", out.getvalue())

    def test_a_wrong_sha256_or_size_leaves_no_file(self):
        bad = row("a-set/x.bin", self.server.url + "/x.bin")
        bad["sha256"] = "0" * 64
        short = row("a-set/y.bin", self.server.url + "/y.bin", BODY[:-1])
        self.manifest([bad, short])
        errors = models.fetch(self.root, self.models, "a-set", out=io.StringIO())
        self.assertEqual(len(errors), 2, errors)
        self.assertTrue(errors[0].startswith("a-set/x.bin: size or sha256 differs"), errors)
        self.assertTrue(errors[1].startswith("a-set/y.bin: size or sha256 differs"), errors)
        self.assertEqual(sorted(p.name for p in (self.models / "a-set").iterdir()), [])

    def test_a_row_that_escapes_the_models_folder_is_refused_before_anything_is_fetched(self):
        self.manifest([row("a-set/../x.bin", self.server.url + "/x.bin"), row("C:/escape/x.bin", self.server.url + "/x.bin"), row("a-set/x.bin", self.server.url + "/x.bin")])
        errors = models.fetch(self.root, self.models, "a-set", out=io.StringIO())
        self.assertEqual(len(errors), 2, errors)
        self.assertIn("name 'a-set/../x.bin'", errors[0])
        self.assertIn("name 'C:/escape/x.bin'", errors[1])
        self.assertEqual(self.server.requests, 0, "nothing is fetched while a row is invalid")
        self.assertFalse(self.models.exists())

    def test_an_unknown_set_and_a_bad_manifest_are_errors(self):
        self.manifest([row("a-set/x.bin", self.server.url + "/x.bin")])
        self.assertEqual(models.fetch(self.root, self.models, "no-such", out=io.StringIO()), [f"{models.default_manifest()}: no rows for the set no-such"])
        (self.root / models.default_manifest()).write_text("[{}]\n", encoding="utf-8")
        errors = models.fetch(self.root, self.models, "a-set", out=io.StringIO())
        self.assertEqual(len(errors), 1)
        self.assertIn("must be an object with exactly", errors[0])

    # spec: models R3 R4
    def test_a_trailing_dot_or_space_is_refused_before_any_fetch_or_write(self):
        for manifest in (notice.MODELS, notice.MODELS_MAC):
            for name in ("a/x.", "a/x ", "a./x", "a /x"):
                with self.subTest(manifest=manifest, name=name):
                    self.manifest([])
                    (self.root / manifest).write_text(json.dumps([
                        row("a/x", self.server.url + "/model"),
                        row(name, self.server.url + "/model"),
                    ]) + "\n", encoding="utf-8")
                    opener = mock.Mock(side_effect=AssertionError("an invalid manifest fetched a file"))
                    with mock.patch.object(Path, "mkdir", side_effect=AssertionError("an invalid manifest created a folder")):
                        errors = models.fetch(self.root, self.models, "a", opener=opener, out=io.StringIO(), manifest=manifest)
                    self.assertEqual(len(errors), 1, errors)
                    self.assertIn(f"{manifest}[1]: name {name!r}", errors[0])
                    opener.assert_not_called()
                    self.assertEqual(self.server.requests, 0)
                    self.assertFalse(self.models.exists())

    # spec: models R3 R4
    def test_destination_and_staging_aliases_are_refused_before_any_write(self):
        pairs = (
            ("a/x.part", "a/x"),
            ("a/X", "a/x"),
            ("a/X.PART", "a/x"),
            ("a/\u00e9", "a/e\u0301"),
            ("a/\u00c9.PART", "a/e\u0301"),
            ("a/STRASSE", "a/stra\u00dfe"),
        )
        for pair in pairs:
            for names in (pair, pair[::-1]):
                with self.subTest(names=names):
                    self.manifest([row(name, self.server.url + "/model") for name in ("a/first",) + names])
                    opener = mock.Mock(side_effect=AssertionError("an invalid manifest fetched a file"))
                    with mock.patch.object(Path, "mkdir", side_effect=AssertionError("an invalid manifest created a folder")):
                        errors = models.fetch(self.root, self.models, "a", opener=opener, out=io.StringIO())
                    self.assertEqual(len(errors), 1, errors)
                    self.assertIn(f"{models.default_manifest()}[2]: name {names[1]!r}", errors[0])
                    self.assertIn("row 1", errors[0])
                    opener.assert_not_called()
                    self.assertFalse(self.models.exists())

    def test_the_command_fetches_into_the_given_folder(self):
        self.manifest([row("a-set/x.bin", self.server.url + "/x.bin")])
        out, err = io.StringIO(), io.StringIO()
        with mock.patch("sys.stdout", out), mock.patch("sys.stderr", err):
            code = delia.main(["models", "a-set", "--dir", str(self.models)], root=self.root)
        self.assertEqual((code, err.getvalue()), (0, ""))
        self.assertEqual((self.models / "a-set/x.bin").read_bytes(), BODY)

    @mock.patch("sys.platform", "darwin")  # where the Mac manifest is the default
    def test_the_manifest_option_selects_the_windows_reference_without_changing_the_mac_manifest(self):
        self.manifest([row("mac-only/x.bin", self.server.url + "/mac")])
        before = (self.root / notice.MODELS_MAC).read_bytes()
        reference = self.root / notice.MODELS
        reference.write_text(json.dumps([row("gigaam-reference/x.bin", self.server.url + "/ru")]))
        out, err = io.StringIO(), io.StringIO()
        with mock.patch("sys.stdout", out), mock.patch("sys.stderr", err):
            code = delia.main(["models", "gigaam-reference", "--manifest", notice.MODELS, "--dir", str(self.models)], root=self.root)
        self.assertEqual((code, err.getvalue()), (0, ""))
        self.assertEqual((self.models / "gigaam-reference/x.bin").read_bytes(), BODY)
        self.assertEqual((self.root / notice.MODELS_MAC).read_bytes(), before)

    def test_linux_models_follow_absolute_xdg_and_ignore_relative_paths(self):
        (self.root / "shared/config").mkdir(parents=True)
        (self.root / models.APP).write_text('{"identifier":"x.example.app"}')
        with mock.patch("sys.platform", "linux"), mock.patch.dict("os.environ", {"XDG_DATA_HOME": str(self.root / "xdg")}, clear=True):
            self.assertEqual(models.default_dir(self.root), self.root / "xdg/x.example.app/models")
        with mock.patch("sys.platform", "linux"), mock.patch.dict("os.environ", {"XDG_DATA_HOME": "relative"}, clear=True), mock.patch("pathlib.Path.home", return_value=self.root / "home"):
            self.assertEqual(models.default_dir(self.root), self.root / "home/.local/share/x.example.app/models")

    def test_the_default_manifest_is_the_one_of_the_app_this_platform_runs(self):
        (self.root / "shared/config").mkdir(parents=True)
        (self.root / notice.MODELS_MAC).write_text(json.dumps([row("mac-set/x.bin", self.server.url + "/mac")]))
        (self.root / notice.MODELS).write_text(json.dumps([row("windows-set/x.bin", self.server.url + "/win")]))
        for platform, wanted, other in (("win32", "windows-set", "mac-set"), ("darwin", "mac-set", "windows-set"), ("linux", "windows-set", "mac-set")):
            with self.subTest(platform=platform):
                out, err = io.StringIO(), io.StringIO()
                with mock.patch("sys.platform", platform), mock.patch("sys.stdout", out), mock.patch("sys.stderr", err):
                    code = delia.main(["models", wanted, "--dir", str(self.models)], root=self.root)
                    refused = delia.main(["models", other, "--dir", str(self.models)], root=self.root)
                self.assertEqual(code, 0, err.getvalue())
                self.assertEqual((self.models / wanted / "x.bin").read_bytes(), BODY)
                self.assertEqual(refused, 1)

    def test_default_folder_follows_the_variable(self):
        (self.root / "shared/config").mkdir(parents=True)
        (self.root / models.APP).write_text('{"identifier": "x.example.app", "displayName": "X", "repo": "x/x"}', encoding="utf-8")
        with mock.patch.dict("os.environ", {"DELIA_MODELS_DIR": str(self.models)}):
            self.assertEqual(models.default_dir(self.root), self.models)
        with mock.patch.dict("os.environ", {"DELIA_MODELS_DIR": ""}):
            self.assertEqual(models.default_dir(self.root).parts[-2:], ("x.example.app", "models"))

    # spec: models R3 R4 R5
    def test_each_per_file_io_failure_is_reported_and_later_files_succeed(self):
        names = ["a-set/first.bin", "a-set/middle/b.bin", "a-set/last.bin"]
        self.manifest([row(name, self.server.url + "/" + name) for name in names])
        for operation in ("mkdir", "stat", "hash", "open-part", "replace"):
            with self.subTest(operation=operation):
                destination = self.models / operation
                target = destination / names[1]
                part = target.with_name(target.name + ".part")
                target.parent.mkdir(parents=True)
                part.write_bytes(b"an interrupted download")
                if operation in ("stat", "hash", "replace"):
                    target.write_bytes(BODY if operation != "replace" else b"old model")
                before = target.read_bytes() if target.exists() else None
                failure = PermissionError(errno.EACCES, "Permission denied")

                if operation in ("mkdir", "stat"):
                    original = getattr(Path, operation)

                    def fail(path, *args, **kwargs):
                        if path == (target.parent if operation == "mkdir" else target):
                            raise failure
                        return original(path, *args, **kwargs)

                    patch = mock.patch.object(Path, operation, autospec=True, side_effect=fail)
                elif operation in ("hash", "open-part"):
                    original = open

                    def fail(path, *args, **kwargs):
                        if path == (target if operation == "hash" else part):
                            raise failure
                        return original(path, *args, **kwargs)

                    patch = mock.patch("builtins.open", side_effect=fail)
                else:
                    original = models.os.replace

                    def fail(source, dest):
                        if dest == target:
                            raise failure
                        return original(source, dest)

                    patch = mock.patch.object(models.os, "replace", side_effect=fail)

                out, err = io.StringIO(), io.StringIO()
                with patch, mock.patch("sys.stdout", out), mock.patch("sys.stderr", err):
                    code = delia.main(["models", "a-set", "--dir", str(destination)], root=self.root)
                self.assertEqual((code, err.getvalue()), (1, names[1] + ": Permission denied\n"))
                self.assertEqual((destination / names[0]).read_bytes(), BODY)
                self.assertEqual((destination / names[2]).read_bytes(), BODY)
                self.assertEqual(target.read_bytes() if target.exists() else None, before)
                self.assertFalse(part.exists())

    def test_cleanup_failure_is_reported_and_later_files_succeed(self):
        names = ["a-set/first.bin", "a-set/middle.bin", "a-set/last.bin"]
        bad = dict(row(names[1], self.server.url + "/middle"), sha256="0" * 64)
        self.manifest([row(names[0], self.server.url + "/first"), bad, row(names[2], self.server.url + "/last")])
        part = self.models / (names[1] + ".part")
        original = Path.unlink

        def fail(path, *args, **kwargs):
            if path == part:
                raise PermissionError(errno.EACCES, "Permission denied")
            return original(path, *args, **kwargs)

        with mock.patch.object(Path, "unlink", autospec=True, side_effect=fail):
            errors = models.fetch(self.root, self.models, "a-set", out=io.StringIO())
        self.assertEqual(len(errors), 1, errors)
        self.assertTrue(errors[0].startswith(names[1] + ": size or sha256 differs"), errors)
        self.assertIn("cleanup failed: Permission denied", errors[0])
        self.assertEqual((self.models / names[0]).read_bytes(), BODY)
        self.assertEqual((self.models / names[2]).read_bytes(), BODY)
        self.assertFalse((self.models / names[1]).exists())
        self.assertTrue(part.exists(), "the reported cleanup failure left the part on disk")

    def test_network_errors_report_safe_reasons_and_continue(self):
        names = ["a-set/first.bin", "a-set/middle.bin", "a-set/last.bin"]
        self.manifest([row(name, self.server.url + "/" + name) for name in names])
        diagnostic = "https://example.invalid/model?detail=diagnostic-marker"
        cases = (
            (urllib.error.URLError(PermissionError(errno.EACCES, "Permission denied", diagnostic)), "Permission denied"),
            (urllib.error.URLError(diagnostic), "URLError"),
            (urllib.error.HTTPError(diagnostic, 403, diagnostic, {}, io.BytesIO(BODY)), "HTTP 403"),
            (urllib.error.URLError(ssl.SSLError(1, diagnostic)), "SSLError"),
            (http.client.IncompleteRead(b"diagnostic-marker", 1), "IncompleteRead"),
        )
        for index, (failure, reason) in enumerate(cases):
            if isinstance(failure, urllib.error.HTTPError):
                self.addCleanup(failure.close)
            with self.subTest(reason=reason):
                destination = self.models / str(index)
                part = destination / (names[1] + ".part")
                part.parent.mkdir(parents=True)
                part.write_bytes(b"an interrupted download")

                def opener(url):
                    if url.endswith(names[1]):
                        raise failure
                    return io.BytesIO(BODY)

                errors = models.fetch(self.root, destination, "a-set", opener=opener, out=io.StringIO())
                self.assertEqual(errors, [names[1] + ": " + reason])
                if isinstance(failure, urllib.error.HTTPError):
                    self.assertTrue(failure.fp.closed, "the failed HTTP response must be closed")
                self.assertEqual((destination / names[0]).read_bytes(), BODY)
                self.assertEqual((destination / names[2]).read_bytes(), BODY)
                self.assertFalse(part.exists())


if __name__ == "__main__":
    unittest.main()
