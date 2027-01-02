"""Manual hosted checks of invitation, setup and revocation in WebView2 and WebKitGTK. See docs/operations/ci.md."""
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import time

ROOT = Path(__file__).resolve().parents[1]
APP = ROOT / "apps/windows"


def read(path):
    return json.loads(path.read_text(encoding="utf-8"))


def prepare(home):
    """Keep setup incomplete for the first draft. Skip every device and model step."""
    data = home / read(ROOT / "shared/config/app.json")["identifier"]
    data.mkdir()
    steps = dict.fromkeys(["disk-space", "mic-test", "system-audio-test", "model-diarizer", "model-parakeet"], "skipped")
    (data / "setup-state.json").write_text(json.dumps({"version": 1, "steps": steps}), encoding="utf-8")
    (data / "on-this-pc.removed").touch()
    # Exercise the upgrade of settings that predate mcpServer. The app itself must save false.
    settings = dict(version=1, language="en", launchAtLoginRegistered=True, readyNotification=False, detectMeetings=False)
    (data / "settings.json").write_text(json.dumps(settings), encoding="utf-8")
    return data


def access(data):
    settings = read(data / "settings.json")
    if settings.get("version") != 1:
        raise RuntimeError("Missing current settings version")
    return settings.get("mcpServer")


def verify(data, expected=False):
    if access(data) is not expected:
        raise RuntimeError(f"Expected call access saved as {expected}")


def wait(app, probe, description):
    end = time.monotonic() + 45
    while time.monotonic() < end:
        if app.poll() is not None:
            raise RuntimeError(f"Desktop process exited before {description} ({app.returncode})")
        result = probe()
        if result:
            return result
        time.sleep(0.25)
    raise RuntimeError(f"Timed out waiting for {description}")


def binaries(windows):
    # scripts/check-all.mjs uses the workspace's default, Linux check-all.sh its own CARGO_TARGET_DIR.
    return (APP / "target" if windows else ROOT / "_prive/linux/target") / "debug"


def webview2(app, step):
    subprocess.run(["powershell.exe", "-NoProfile", "-NonInteractive", "-File", APP / "scripts/check-assistants.ps1",
                    "-AppProcessId", str(app.pid), "-Step", step], check=True, timeout=190)


def has_text(items, expected, text_api):
    """WebKitGTK exposes some paragraphs as AT-SPI Text with an empty accessible name."""
    if any(name == expected for _, name in items):
        return True
    for node, name in items:
        if not name:
            text = node.get_text_iface()
            # Both Accessible and Text have a get_text in PyGObject. Only Text takes offsets.
            if text and text_api.get_text(text, 0, -1) == expected:
                return True
    return False


def webkitgtk(app, step):
    """Invoke Delia's own accessible actions on the private session bus."""
    import gi
    gi.require_version("Atspi", "2.0")
    from gi.repository import Atspi, GLib

    Atspi.init()
    words = read(ROOT / "shared/strings/catalog.json")["strings"]

    def label(key):
        return words[key]["en"]

    def descendants(node):
        yield node
        for index in range(node.get_child_count()):
            child = node.get_child_at_index(index)
            if child:
                yield from descendants(child)

    def page(test):
        try:
            for node in descendants(Atspi.get_desktop(0)):
                if node.get_role() == Atspi.Role.DOCUMENT_WEB:
                    result = test([(item, item.get_name() or "") for item in descendants(node)])
                    if result:
                        return result
        except GLib.Error:
            # A navigation can destroy an accessible subtree during the walk.
            return None

    def navigate(key, last=False):
        title = label(key)

        def link(items):
            links = [item for item, name in items if item.get_role() == Atspi.Role.LINK and name == title]
            if len(links) >= (2 if last else 1):
                return links[-1 if last else 0]

        target = wait(app, lambda: page(link), title)
        if not target.get_action_iface().do_action(0):
            raise RuntimeError(f"Could not open {title}")

    def invited(items):
        return any(name == label("welcome.assistants-open") for _, name in items)

    def access_switch(items):
        return next((node for node, name in items if label("mcp.switch") in name
                     and node.get_state_set().contains(Atspi.StateType.CHECKABLE)), None)

    copies = [
        ("mcp.app.claude-desktop", "mcp.copy-entry-label",
         " ".join(label(key) for key in ("mcp.manual-open", "mcp.manual", "mcp.manual-check"))),
        ("mcp.app.copilot", "mcp.copy-command-label", label("mcp.paste-console") + " " + label("mcp.check-copilot")),
        ("mcp.app.antigravity", "mcp.copy-command-label", label("mcp.paste-console") + " " + label("mcp.check-antigravity")),
        ("mcp.app.antigravity", "mcp.copy-entry-label", label("mcp.paste-antigravity")),
        ("mcp.app.vscode", "mcp.copy-entry-label", label("mcp.paste-vscode")),
        ("mcp.app.other", "mcp.copy-entry-label", label("mcp.paste-other")),
    ]
    profile = label("mcp.editor-profile-label").format(label("mcp.app.vscode"))
    controls = {label(key).format(label(client)) for client, key, _ in copies} | {profile}

    def ready(items):
        switch = access_switch(items)
        if not switch or not controls.issubset(name for _, name in items):
            return False
        state = switch.get_state_set()
        return state.contains(Atspi.StateType.ENABLED) and not state.contains(Atspi.StateType.CHECKED)

    if step == "copy":
        def feedback(items, client, guidance):
            error = label("mcp.copy-failed").format(label(client))
            if has_text(items, error, Atspi.Text):
                raise RuntimeError("WebKitGTK refused the setup copy")
            return has_text(items, label("mcp.copied") + ". " + guidance, Atspi.Text)

        for client, action, guidance in copies:
            copy = label(action).format(label(client))
            button = wait(app, lambda: page(lambda items: next((item for item, name in items if name == copy), None)), copy)
            if not button.get_action_iface().do_action(0):
                raise RuntimeError(f"Could not invoke {copy}")
            wait(app, lambda: page(lambda items: feedback(items, client, guidance)), f"paste instructions for {copy}")
        return
    if step == "revoke":
        switch = wait(app, lambda: page(access_switch), "the access switch")
        if not switch.get_state_set().contains(Atspi.StateType.CHECKED) or not switch.get_action_iface().do_action(0):
            raise RuntimeError("Could not turn access back off")
        wait(app, lambda: page(ready), "the access switch turning off")
        return

    wait(app, lambda: page(invited), "the optional assistant invitation")
    navigate("mcp.open-assistants")
    wait(app, lambda: page(ready), "the off switch and Other apps")
    navigate("page.settings")
    navigate("mcp.open-assistants", last=True)
    wait(app, lambda: page(ready), "unchanged access from Settings")
    navigate("mcp.summary-settings")
    wait(app, lambda: page(lambda items: any(name == label("summary.engine") for _, name in items)), "summary engine")
    navigate("mcp.open-assistants")
    wait(app, lambda: page(ready), "unchanged access after opening Summaries")
    print("WebKitGTK exposed the invitation, setup links, summary engine, off switch and JSON action")


def check_setup(app, data, run):
    run(app, "navigate")
    verify(data)
    try:
        run(app, "copy")
        verify(data, True)
    finally:
        # A failed copy may already have enabled the helper in this empty, disposable profile.
        if access(data) is True:
            run(app, "revoke")
            wait(app, lambda: access(data) is False, "revocation saved to disk")
    verify(data)


def main():
    if os.environ.get("RUNNER_ENVIRONMENT") != "github-hosted" or os.environ.get("GITHUB_EVENT_NAME") != "workflow_dispatch":
        raise SystemExit("Use a manually dispatched workflow on a disposable GitHub-hosted runner.")
    windows = sys.platform == "win32"
    if not windows and not (sys.platform == "linux" and os.environ.get("DBUS_SESSION_BUS_ADDRESS") and os.environ.get("DISPLAY")):
        raise SystemExit("The Linux check needs its own D-Bus session and Xvfb.")
    suffix = ".exe" if windows else ""
    debug = binaries(windows)
    if not (debug / ("delia-mcp" + suffix)).is_file():
        raise SystemExit("The debug build is missing its MCP helper")
    with tempfile.TemporaryDirectory(dir=os.environ["RUNNER_TEMP"], ignore_cleanup_errors=windows) as folder:
        home = Path(folder)
        data = prepare(home)
        env = os.environ.copy()
        if windows:
            env.update(LOCALAPPDATA=folder,
                       WEBVIEW2_ADDITIONAL_BROWSER_ARGUMENTS="--disable-gpu --force-renderer-accessibility")
        else:
            env.update(HOME=folder, XDG_DATA_HOME=folder, XDG_CONFIG_HOME=str(home / "config"),
                       XDG_CACHE_HOME=str(home / "cache"), GDK_BACKEND="x11", WEBKIT_DISABLE_DMABUF_RENDERER="1",
                       PULSE_SERVER="unix:" + str(home / "unused"), NO_AT_BRIDGE="0")
        with subprocess.Popen([debug / ("delia" + suffix)], env=env) as app:
            try:
                check_setup(app, data, webview2 if windows else webkitgtk)
            except subprocess.SubprocessError:
                # Report only known milestones and error categories, never the log text or profile contents.
                log = data / "delia.log"
                events = log.read_bytes() if log.is_file() else b""
                print("Window creation failed:", b"could not open the window" in events,
                      "startup failed:", b"Delia could not start" in events,
                      "setup started:", "ai-assistants-introduced" in read(data / "setup-state.json")["steps"])
                raise
            finally:
                if app.poll() is None:
                    app.kill()
        print("Browsing kept access off, Copy JSON enabled access and the switch revoked it")


if __name__ == "__main__":
    main()
