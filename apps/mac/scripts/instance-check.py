#!/usr/bin/env python3
"""Two real processes, isolated data, app actions only; never sends desktop input."""
import json
import os
from pathlib import Path
import signal
import subprocess
import tempfile
import time
import uuid

root = Path(__file__).resolve().parents[3]
app = root / 'apps/mac/DerivedData/Build/Products/Debug/Delia.app/Contents/MacOS/Delia'
release_app = root / 'apps/mac/DerivedData/Build/Products/Release/Delia.app/Contents/MacOS/Delia'
config = json.loads((root / 'shared/config/mac-capture-checks.json').read_text())
if subprocess.run(['pgrep', '-x', 'Delia'], stdout=subprocess.DEVNULL).returncode == 0:
    raise SystemExit('Close Delia before the instance check')
if not app.is_file() or not release_app.is_file():
    raise SystemExit('Build Debug and Release Delia before the instance check')
folder = root / '_prive/capture/instance' / str(uuid.uuid4())
folder.mkdir(parents=True)
report = folder / 'window.txt'
trap = folder / 'second-must-not-exist'
first = subprocess.Popen([str(app), '-DeliaCheckData', str(folder / 'first'), '-DeliaRunCheck', str(report), '-DeliaInstanceCheck', 'YES'])
def wait_for(text):
    deadline = time.monotonic() + config['timeoutSeconds']
    while time.monotonic() < deadline:
        if report.exists():
            state = report.read_text().strip()
            assert not state.startswith('error '), state
            if state == text:
                return
        if first.poll() is not None:
            raise AssertionError('first process exited')
        time.sleep(config['pollMs'] / 1000)
    raise AssertionError('window report deadline')
try:
    wait_for('closed')
    second = subprocess.run([str(app), '-DeliaCheckData', str(trap)], timeout=config['timeoutSeconds'], check=True)
    wait_for('welcome')
    assert not trap.exists(), 'second process touched its data folder'
    print('PASS secondary exit 0, data untouched, primary window reopened')

    def refused(binary, data, code):
        failure_report = folder / (code + '.txt')
        result = subprocess.run([str(binary), '-DeliaRunCheck', str(failure_report),
                                 '-DeliaCheckData', *data], timeout=config['timeoutSeconds'])
        assert result.returncode == 1, f'{code}: exit {result.returncode}'
        assert failure_report.read_text().strip() == 'error ' + code
        return result.returncode

    # Freeze only this script's primary. It holds the lease but cannot acknowledge any request.
    timeout_trap = folder / 'timeout-must-not-exist'
    os.kill(first.pid, signal.SIGSTOP)
    try:
        timeout_exit = refused(app, [str(timeout_trap)], 'instance-timeout')
    finally:
        os.kill(first.pid, signal.SIGCONT)
    assert not timeout_trap.exists(), 'timed-out secondary touched its data folder'
    print('PASS unacknowledged secondary exits 1, reports instance-timeout, data untouched')

    # Retain the primary's lease so even a regressed Release cannot select the owner's data.
    release_exit = refused(release_app, [str(trap)], 'check-data-release')
    refused(release_app, [], 'check-data-release')
    assert not trap.exists()
    print('PASS Release rejects DeliaCheckData with or without a value')

    outside = Path(tempfile.gettempdir()) / str(uuid.uuid4())
    escape = folder / 'escape'
    escape.symlink_to(outside, target_is_directory=True)
    refused(app, [str(escape / 'data')], 'check-data-invalid')
    assert not outside.exists(), 'symlink escape created outside data'
    print('PASS Debug rejects a symlink escaping the checkout without creating its target')
    (folder / 'result.json').write_text(json.dumps({
        'secondExit': second.returncode, 'dataUntouched': True, 'window': 'welcome',
        'timeoutExit': timeout_exit, 'releaseExit': release_exit, 'symlinkRejected': True,
    }) + '\n')
finally:
    if first.poll() is None:
        os.kill(first.pid, signal.SIGTERM)
        first.wait(timeout=config['timeoutSeconds'])
