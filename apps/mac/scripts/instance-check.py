#!/usr/bin/env python3
"""Two real processes, isolated data, app actions only; never sends desktop input."""
import json
import os
from pathlib import Path
import signal
import subprocess
import time
import uuid

root = Path(__file__).resolve().parents[3]
app = root / 'apps/mac/DerivedData/Build/Products/Debug/Delia.app/Contents/MacOS/Delia'
config = json.loads((root / 'shared/config/mac-capture-checks.json').read_text())
if subprocess.run(['pgrep', '-x', 'Delia'], stdout=subprocess.DEVNULL).returncode == 0:
    raise SystemExit('Close Delia before the instance check')
folder = root / '_prive/capture/instance' / str(uuid.uuid4())
folder.mkdir(parents=True)
report = folder / 'window.txt'
trap = folder / 'second-must-not-exist'
first = subprocess.Popen([str(app), '-DeliaCheckData', str(folder / 'first'), '-DeliaRunCheck', str(report), '-DeliaInstanceCheck', 'YES'])
def wait_for(text):
    deadline = time.monotonic() + config['timeoutSeconds']
    while time.monotonic() < deadline:
        if report.exists() and report.read_text().strip() == text:
            return
        if first.poll() is not None:
            raise AssertionError('first process exited')
        time.sleep(config['pollMs'] / 1000)
    raise AssertionError('window report deadline')
try:
    wait_for('closed')
    second = subprocess.run([str(app), '-DeliaCheckData', str(trap)], timeout=config['timeoutSeconds'], check=True)
    wait_for('setup')
    assert not trap.exists(), 'second process touched its data folder'
    (folder / 'result.json').write_text(json.dumps({'secondExit': second.returncode, 'dataUntouched': True, 'window': 'setup'}) + '\n')
    print('PASS secondary exit 0, data untouched, primary window reopened')
finally:
    if first.poll() is None:
        os.kill(first.pid, signal.SIGTERM)
        first.wait(timeout=config['timeoutSeconds'])
