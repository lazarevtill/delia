#!/usr/bin/env python3
"""Gives a Windows version of Delia out through the update server (docs/operations/updates.md).

  python tools/release.py keygen    makes the signing key, once: the secret half goes to Credential Manager, the public
                                    half to shared/config/updates.json, to commit
  python tools/release.py build     builds the installer of this commit with the server's address in it
  python tools/release.py publish   signs it, uploads it, then the list that names it, and tags the commit

`DELIA_UPDATE_URL` names the server, https. `build` needs the variables of docs/operations/build.md, `publish` a
Cloudflare login (`npx wrangler login`).
"""
import argparse
import ctypes
import hashlib
import json
import os
from pathlib import Path
import re
import shutil
import subprocess
import sys
import tempfile
import urllib.error
import urllib.request

ROOT = Path(__file__).resolve().parents[1]
APP = "apps/windows"
CONFIG = "shared/config/updates.json"
WRANGLER = "wrangler@4.173.1"
SECRET = "release-signing.cloud.lazarev.delia"

KEYGEN = """const k = require("crypto").generateKeyPairSync("ed25519");
console.log(JSON.stringify({ secret: k.privateKey.export({ type: "pkcs8", format: "der" }).toString("base64"),
  public: k.publicKey.export({ type: "spki", format: "der" }).subarray(-32).toString("hex") }));"""
# The secret comes over stdin, so it is on no command line.
SIGN = """const c = require("crypto"), { secret, text } = JSON.parse(require("fs").readFileSync(0, "utf8"));
const key = c.createPrivateKey({ key: Buffer.from(secret, "base64"), type: "pkcs8", format: "der" });
console.log(JSON.stringify({ signature: c.sign(null, Buffer.from(text), key).toString("hex"),
  public: c.createPublicKey(key).export({ type: "spki", format: "der" }).subarray(-32).toString("hex") }));"""


class Stop(Exception):
    """Why nothing was given out."""


def node(script, given=""):
    done = subprocess.run(["node", "-e", script], input=given, capture_output=True, text=True, encoding="utf-8")
    if done.returncode:
        raise Stop("node could not make or use the signing key")
    return json.loads(done.stdout)


def git(root, *args):
    done = subprocess.run(["git", "-C", str(root), *args], capture_output=True, text=True, encoding="utf-8")
    return done.returncode, done.stdout.strip()


def number(version):
    return tuple(int(part) for part in version.split("."))


def version_of(root):
    return re.search(r'(?m)^version = "(\d+\.\d+\.\d+)"', (root / APP / "Cargo.toml").read_text(encoding="utf-8"))[1]


def server(env):
    url = env.get("DELIA_UPDATE_URL", "").rstrip("/")
    if not url.startswith("https://"):
        raise Stop("set DELIA_UPDATE_URL to the update server's https address")
    return url


def signed(secret, version, file):
    """The list that names `file`: its text, and the signature of exactly that text."""
    data = file.read_bytes()
    release = json.dumps({"version": version, "windows-x86_64": {
        "file": file.name, "size": len(data), "sha256": hashlib.sha256(data).hexdigest()}}, separators=(",", ":"))
    made = node(SIGN, json.dumps({"secret": secret, "text": release}))
    return {"release": release, "signature": made["signature"]}, made["public"]


def commit(root):
    """The commit the checkout is at, refused while tracked files differ from it."""
    if git(root, "status", "--porcelain", "--untracked-files=no")[1]:
        raise Stop("commit or drop the changes first")
    return git(root, "rev-parse", "HEAD")[1]


def record(root, file):
    """What `build` writes beside the installer and `publish` compares: the commit it came from and its bytes."""
    return {"commit": commit(root), "sha256": hashlib.sha256(file.read_bytes()).hexdigest()}


def built_here(root, file):
    """Refuses an installer that `build` did not make from exactly this commit."""
    note = file.with_suffix(".json")
    if not file.is_file() or not note.is_file() or json.loads(note.read_text(encoding="utf-8")) != record(root, file):
        raise Stop("this commit has no installer of its own: python tools/release.py build")


def ready(root, version, live):
    """Refuses what would break the version rule: uncommitted work, a commit not on main, a version already out."""
    head = commit(root)
    if git(root, "merge-base", "--is-ancestor", "HEAD", "origin/main")[0]:
        raise Stop("this commit is not on origin/main")
    tagged = git(root, "rev-parse", "-q", "--verify", f"refs/tags/v{version}^{{commit}}")
    if tagged[0] == 0 and tagged[1] != head:
        raise Stop(f"v{version} names another commit: raise the version")
    if live is not None and number(version) <= number(live):
        raise Stop(f"the server has {live}: a version given out is never replaced, raise it")


def get(url):
    """The body at `url`, or None when the server has nothing there."""
    request = urllib.request.Request(url, headers={"User-Agent": "Delia-release"})
    try:
        with urllib.request.urlopen(request, timeout=60) as answer:
            return answer.read()
    except urllib.error.HTTPError as e:
        if e.code == 404:
            return None
        raise Stop(f"the update server answered {e.code}") from e
    except OSError as e:
        raise Stop("the update server does not answer") from e


class Credential(ctypes.Structure):
    _fields_ = [("flags", ctypes.c_uint32), ("type", ctypes.c_uint32), ("target", ctypes.c_wchar_p),
                ("comment", ctypes.c_wchar_p), ("written", ctypes.c_uint64), ("size", ctypes.c_uint32),
                ("blob", ctypes.c_void_p), ("persist", ctypes.c_uint32), ("attributes", ctypes.c_uint32),
                ("attribute", ctypes.c_void_p), ("alias", ctypes.c_wchar_p), ("user", ctypes.c_wchar_p)]


def read_secret():
    api, found = ctypes.WinDLL("advapi32", use_last_error=True), ctypes.POINTER(Credential)()
    if not api.CredReadW(SECRET, 1, 0, ctypes.byref(found)):
        return None
    try:
        return ctypes.string_at(found.contents.blob, found.contents.size).decode("ascii")
    finally:
        api.CredFree(found)


def save_secret(secret):
    data = secret.encode("ascii")
    held = ctypes.create_string_buffer(data, len(data))
    entry = Credential(type=1, target=SECRET, size=len(data), blob=ctypes.addressof(held), persist=2, user="Delia")
    if not ctypes.WinDLL("advapi32", use_last_error=True).CredWriteW(ctypes.byref(entry), 0):
        raise Stop("Credential Manager did not take the key")


def keygen(root):
    config = json.loads((root / CONFIG).read_text(encoding="utf-8"))
    if config["publicKey"] or read_secret():
        raise Stop("there is a key already: with another one, no installed Delia would take an update again")
    made = node(KEYGEN)
    save_secret(made["secret"])
    config["publicKey"] = made["public"]
    (root / CONFIG).write_text(json.dumps(config, indent=2) + "\n", encoding="utf-8", newline="\n")
    print(f"The signing key is in Credential Manager as {SECRET}. Commit {CONFIG}.")


def installer(root, env):
    target = Path(env.get("CARGO_TARGET_DIR") or root / APP / "target")
    return target / "release/bundle/nsis" / f"Delia_{version_of(root)}_x64-setup.exe", target / "release/delia.exe"


def build(root, env):
    server(env)
    if not json.loads((root / CONFIG).read_text(encoding="utf-8"))["publicKey"]:
        raise Stop("make the signing key first: python tools/release.py keygen")
    file, head = installer(root, env)[0], commit(root)
    file.with_suffix(".json").unlink(missing_ok=True)
    subprocess.run([shutil.which("npm"), "run", "tauri", "build"], cwd=root / APP, env=env, check=True)
    note = record(root, file)
    if note["commit"] != head:
        raise Stop("the checkout moved during the build: build again")
    file.with_suffix(".json").write_text(json.dumps(note), encoding="utf-8", newline="\n")
    print(file)


def upload(key, file, kind):
    subprocess.run([shutil.which("npx"), "--yes", WRANGLER, "r2", "object", "put", f"delia-releases/{key}",
                    "--file", str(file), "--content-type", kind, "--remote"], check=True)


def publish(root, env):
    url, version = server(env), version_of(root)
    file, program = installer(root, env)
    built_here(root, file)
    if url.encode() not in program.read_bytes():
        raise Stop("this build does not know the update server: python tools/release.py build")
    git(root, "fetch", "-q", "--tags", "origin")
    live = get(f"{url}/latest.json")
    ready(root, version, live and json.loads(json.loads(live)["release"])["version"])
    secret = read_secret()
    if not secret:
        raise Stop("Credential Manager holds no signing key")
    listed, public = signed(secret, version, file)
    if public != json.loads((root / CONFIG).read_text(encoding="utf-8"))["publicKey"]:
        raise Stop(f"the signing key is not the one of {CONFIG}: no installed Delia would take this update")
    # The installer first: the list never names a file that is not there.
    upload(f"files/{file.name}", file, "application/octet-stream")
    if get(f"{url}/files/{file.name}") != file.read_bytes():
        raise Stop("the server does not give the installer back as it was uploaded; the list was not changed")
    with tempfile.TemporaryDirectory() as folder:
        text = Path(folder) / "latest.json"
        text.write_text(json.dumps(listed), encoding="utf-8", newline="\n")
        upload("latest.json", text, "application/json")
    if json.loads(get(f"{url}/latest.json") or "null") != listed:
        raise Stop("the server does not give the new list yet; check it before you tag")
    git(root, "tag", f"v{version}")
    if git(root, "push", "-q", "origin", f"v{version}")[0]:
        raise Stop(f"{version} is out, but its tag was not pushed: git push origin v{version}")
    print(f"Delia {version} is out. New users: {url}/download")


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("command", choices=["keygen", "build", "publish"])
    command = parser.parse_args(argv).command
    if sys.platform != "win32":
        parser.error("the Windows installer is built and given out on Windows")
    try:
        keygen(ROOT) if command == "keygen" else {"build": build, "publish": publish}[command](ROOT, dict(os.environ))
    except Stop as e:
        print(e, file=sys.stderr)
        return 1
    except subprocess.CalledProcessError as e:
        return e.returncode
    return 0


if __name__ == "__main__":
    sys.exit(main())
