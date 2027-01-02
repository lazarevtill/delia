"""Exercise the built stdio helper in isolation on Windows, Linux and macOS (Debug). See docs/specs/mcp.md."""

import json
import os
from pathlib import Path
import signal
import subprocess
import sys
import tempfile


ROOT = Path(__file__).resolve().parents[1]
SHARED = ROOT / "shared"


def config(name):
    return json.loads((SHARED / "config" / (name + ".json")).read_bytes())


def timed_out(*_):
    raise TimeoutError("the local helper did not finish the synthetic scan")


def exercise(helper, tool, action):
    """A private note and settings file for each process. No access to the user's data folder."""
    mac = sys.platform == "darwin"
    checks = ROOT / "_prive/capture/mcp-check"
    checks.mkdir(parents=True, exist_ok=True)
    mcp = config("mcp")
    meta = {"io.modelcontextprotocol/protocolVersion": mcp["versions"]["modern"][0],
            "io.modelcontextprotocol/clientCapabilities": {}}
    data = (SHARED / "fixtures" / ("mac-note/valid-v2.json" if mac else "note/valid/ready-call.json")).read_bytes()
    note = json.loads(data)
    header = note["header"] if mac else note
    with tempfile.TemporaryDirectory(dir=checks) as tmp:
        folder = Path(tmp) if mac else Path(tmp) / config("app")["identifier"]
        path = folder / "notes" / header["id"] / "note.json"
        path.parent.mkdir(parents=True)
        settings = folder / "settings.json"
        settings.write_bytes(b'{"version":1,"mcpServer":true}')
        command = [helper, "-DeliaCheckData", tmp] if mac else [helper]
        env = {"HOME": tmp, "XDG_DATA_HOME": tmp, "TMPDIR": tmp}
        if sys.platform == "win32":
            env.update(LOCALAPPDATA=tmp, USERPROFILE=tmp, TEMP=tmp, TMP=tmp, SystemRoot=os.environ["SystemRoot"])
        if action == "drain":
            # spec: mcp R2 R3 R4 R6 R11. More requests than queue slots, with no final newline.
            path.write_bytes(data)
            count = mcp["limits"]["pendingRequests"] * 2 + 1
            calls = [{"jsonrpc": "2.0", "id": i, "method": "tools/call",
                      "params": {"_meta": meta, "name": "read_call", "arguments": {"id": header["id"]}}}
                     for i in range(count)]
            run = subprocess.run(command, input=b"\n".join(json.dumps(c).encode() for c in calls), env=env,
                                 capture_output=True, timeout=mcp["setup"]["commandSeconds"], check=True)
            replies = [json.loads(line) for line in run.stdout.splitlines()]
            assert not run.stderr and [r["id"] for r in replies] == list(range(count))
            assert all(header["title"] in r["result"]["content"][0]["text"] for r in replies)
            assert path.read_bytes() == data
            # Stop reading before the first response. A write failure must end the
            # process even when its reader is still blocked on the open input.
            with subprocess.Popen(command, env=env, stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.PIPE) as child:
                child.stdout.close()
                try:
                    child.stdin.write(json.dumps(calls[0]).encode() + b"\n")
                    child.stdin.flush()
                    assert child.wait(timeout=mcp["setup"]["commandSeconds"]) == 0
                    assert not child.stderr.read()
                finally:
                    if child.poll() is None:
                        child.kill()
                        child.wait()
            return
        # On POSIX, hold one header read open to trigger the next event during the scan.
        os.mkfifo(path)
        with subprocess.Popen(command, env=env, stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.PIPE) as child:
            def send(method, params, **identifier):
                message = dict(identifier, jsonrpc="2.0", method=method, params=dict(params, _meta=meta))
                child.stdin.write(json.dumps(message).encode() + b"\n")
                child.stdin.flush()

            signal.alarm(mcp["setup"]["commandSeconds"])
            try:
                arguments = {"search_calls": {"query": header["title"].split()[0]},
                             "read_call": {"id": header["id"]}}.get(tool, {})
                send("tools/call", {"name": tool, "arguments": arguments}, id="scan")
                # Opening the writer waits for the helper's reader. Later reads get a regular file.
                with path.open("wb") as gate:
                    path.unlink()
                    path.write_bytes(data)
                    if action == "revoke":
                        settings.write_bytes(b'{"version":1,"mcpServer":false}')
                    elif action == "cancel":
                        send("notifications/cancelled", {"requestId": "scan"})
                        send("tools/call", {"name": "list_calls"}, id=1)
                        send("notifications/cancelled", {"requestId": 1})
                        # Force the reader past both notifications before releasing the first scan.
                        child.stdin.write(b" " * (2 * 1024 * 1024) + b"\n")
                        child.stdin.flush()
                    gate.write(data)
                send("tools/call", {"name": "list_calls"}, id=2)
                output, errors = child.communicate()
            finally:
                signal.alarm(0)
                if child.poll() is None:
                    child.kill()
                    child.wait()
        assert child.returncode == 0 and not errors, (tool, action, child.returncode)
        replies = [json.loads(line) for line in output.splitlines()]
        assert [r["id"] for r in replies] == ([2] if action == "cancel" else ["scan", 2]), (tool, action)
        for reply in replies:
            result = reply["result"]
            if action == "revoke":
                assert result["isError"] and "structuredContent" not in result, tool
                assert result["content"] == [{"type": "text", "text": mcp["messages"]["off"]}], tool
            elif tool == "read_call" and reply["id"] == "scan":
                assert header["title"] in result["content"][0]["text"]
            else:
                assert [row["id"] for row in result["structuredContent"]["calls"]] == [header["id"]], tool


if __name__ == "__main__":
    if sys.platform == "win32" and len(sys.argv) == 1:
        helper = Path(os.environ.get("CARGO_TARGET_DIR", "target")) / "debug" / config("mcp")["setup"]["exe"]
    elif sys.platform in ("linux", "darwin") and len(sys.argv) == 2:
        helper = Path(sys.argv[1])
    else:
        raise SystemExit("Run in apps/windows on Windows, or pass the path to the Debug Mac or Linux helper.")
    helper = helper.resolve(strict=True)
    exercise(helper, "read_call", "drain")
    print("MCP stream returned the full queue in order and exited on EOF and closed output")
    if sys.platform == "win32":
        raise SystemExit(0)
    signal.signal(signal.SIGALRM, timed_out)
    # spec: mcp R2 R3 R6 R8 R9 R10 R11
    # Foundation reads whole notes only from regular files. The header scanner accepts a pipe.
    tools = ["list_calls", "search_calls"]
    if sys.platform == "linux":
        tools.append("read_call")
    for name in tools:
        for event in ("read", "revoke", "cancel"):
            exercise(helper, name, event)
    print(f"MCP stream passed {len(tools) * 3} checks for reads, revocation and cancellation during a scan")
