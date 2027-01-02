#!/usr/bin/env python3
"""The built helper for AI apps, `Delia.app/Contents/MacOS/delia-mcp` (docs/specs/mcp.md R2), run as an AI app runs it.

Usage: check-mcp-helper.py Debug|Release, after that build of the app. It runs the helper only with -DeliaCheckData and a
new folder under _prive/capture/mcp-check/, so it never reads the owner's data folder. Both: the helper links no AppKit,
SwiftUI, audio, speech or Apple model library and is signed. Debug answers over a ready call and a draft and changes
nothing in the folder; Release refuses the check folder, writes nothing and exits with 1."""
import json
from pathlib import Path
import plistlib
import re
import shutil
import subprocess
import sys
import tempfile

root = Path(__file__).resolve().parents[3]
configuration = sys.argv[1]
assert configuration in ('Debug', 'Release'), configuration
app = root / 'apps/mac/DerivedData/Build/Products' / configuration / 'Delia.app'
helper = app / 'Contents/MacOS/delia-mcp'
timeout = json.loads((root / 'shared/config/mac-capture-checks.json').read_text())['timeoutSeconds']
if not helper.is_file():
    raise SystemExit(f'Build {configuration} Delia before the helper check: no {helper}')

libraries = subprocess.run(['otool', '-L', str(helper)], check=True, capture_output=True, text=True).stdout
for name in ('AppKit', 'SwiftUI', 'FoundationModels', 'FluidAudio', 'sherpa', 'CoreAudio'):
    assert name.lower() not in libraries.lower(), f'the helper links {name}:\n{libraries}'
subprocess.run(['codesign', '--verify', '--strict', str(helper)], check=True)


def snapshot(folder):
    """Every file's bytes and every folder under `folder`, by its path there."""
    return {str(p.relative_to(folder)): (b'folder' if p.is_dir() else p.read_bytes()) for p in sorted(folder.rglob('*'))}


(root / '_prive/capture/mcp-check').mkdir(parents=True, exist_ok=True)
folder = Path(tempfile.mkdtemp(prefix=configuration + '-', dir=root / '_prive/capture/mcp-check'))
ready = json.loads((root / 'shared/fixtures/mac-note/valid-v2.json').read_text())['header']
draft = json.loads((root / 'shared/fixtures/mac-note/draft.json').read_text())
for source, note_id in (('valid-v2.json', ready['id']), ('draft.json', draft['header']['id'])):
    (folder / 'notes' / note_id).mkdir(parents=True)
    shutil.copyfile(root / 'shared/fixtures/mac-note' / source, folder / 'notes' / note_id / 'note.json')
shutil.copyfile(root / 'shared/fixtures/summary/file/valid/full.json', folder / 'notes' / ready['id'] / 'summary.json')
(folder / 'settings.json').write_text('{"version": 1, "mcpServer": true}\n')
before = snapshot(folder)

if configuration == 'Release':
    # spec: mcp R2
    run = subprocess.run([str(helper), '-DeliaCheckData', str(folder)], input=b'{"jsonrpc":"2.0","id":1,"method":"ping"}\n',
                         capture_output=True, timeout=timeout)
    assert run.returncode == 1 and run.stdout == b'' and run.stderr == b'', (run.returncode, run.stdout, run.stderr)
    assert snapshot(folder) == before, 'the folder changed'
    shutil.rmtree(folder)
    print('check-mcp-helper: Release refuses a check folder')
    raise SystemExit(0)

# spec: mcp R2 R3 R5 R6 R8 R10
mcp = json.loads((root / 'shared/config/mcp.json').read_text())
strings = json.loads((root / 'shared/strings/catalog.json').read_text())['strings']


def export_words(language):
    """R10: the headings and minutes of the Mac's export in `language`, from the catalog."""
    word = lambda key: strings[key][language]
    return [f" {word('export.minutes')}_\n", f"\n## {word('export.my-notes')}\n", f"\n## {word('export.summary-mac')}\n",
            f"\n## {word('export.transcript')}\n"]


version = plistlib.loads((app / 'Contents/Info.plist').read_bytes())['CFBundleShortVersionString']
requests = [
    {'jsonrpc': '2.0', 'id': 1, 'method': 'initialize', 'params': {'protocolVersion': '2025-06-18', 'capabilities': {}}},
    {'jsonrpc': '2.0', 'method': 'notifications/initialized'},
    {'jsonrpc': '2.0', 'id': 2, 'method': 'tools/call', 'params': {'name': 'list_calls'}},
    {'jsonrpc': '2.0', 'id': 3, 'method': 'tools/call', 'params': {'name': 'read_call', 'arguments': {'id': ready['id']}}},
]
# A line that is not UTF-8 is not JSON either; the last line has no line break.
lines = b''.join(json.dumps(r, ensure_ascii=False).encode() + b'\n' for r in requests) + b'\xff\xfe\n' + b'{"jsonrpc":"2.0","id":4,"method":"ping"}'
run = subprocess.run([str(helper), '-DeliaCheckData', str(folder), '-AppleLanguages', '(en)'], input=lines, capture_output=True,
                     timeout=timeout)
assert run.returncode == 0 and run.stderr == b'', (run.returncode, run.stderr)
assert run.stdout.endswith(b'\n'), run.stdout
replies = [json.loads(line) for line in run.stdout.decode().split('\n')[:-1]]
assert [r.get('id') for r in replies] == [1, 2, 3, None, 4], replies
start = replies[0]['result']
assert start['serverInfo'] == {'name': 'delia', 'title': 'Delia', 'version': version} and start['instructions'] == mcp['instructions'], start
calls = replies[1]['result']['structuredContent']['calls']
assert [(c['id'], c['title'], c['start']) for c in calls] == [(ready['id'], ready['title'], ready['startLocal'])], calls
text = replies[2]['result']['content'][0]['text']
assert not replies[2]['result']['isError'] and text.startswith(f"# {ready['title']}\n\n_{ready['startLocal']} · "), text
assert all(words in text for words in export_words('en')), text
assert replies[3]['error']['code'] == -32700 and 'id' not in replies[3] and replies[4]['result'] == {}, replies
# The draft, typed before any call, reaches no reply.
for words in (draft['header']['title'], draft['body']['myNotes']):
    assert words not in run.stdout.decode(), words

# spec: mcp R10: in Russian, the call comes in the Russian words of the Mac's export, in a process of its own, so no test
# process changes its language.
read = {'jsonrpc': '2.0', 'id': 1, 'method': 'tools/call', 'params': {'name': 'read_call', 'arguments': {'id': ready['id']}}}
russian = subprocess.run([str(helper), '-DeliaCheckData', str(folder), '-AppleLanguages', '(ru)'], capture_output=True, timeout=timeout,
                         input=(json.dumps(requests[0]) + '\n' + json.dumps(read) + '\n').encode())
assert russian.returncode == 0 and russian.stderr == b'', (russian.returncode, russian.stderr)
text = json.loads(russian.stdout.decode().split('\n')[1])['result']['content'][0]['text']
assert all(words in text for words in export_words('ru')), text

# spec: mcp R3: a long line comes in many reads, each of which is searched for its line break once, so it is answered in
# time; a search of the whole line again at each read took over a minute for these 8 MB.
meta = {'io.modelcontextprotocol/protocolVersion': '2026-07-28', 'io.modelcontextprotocol/clientCapabilities': {}}
long_line = json.dumps({'jsonrpc': '2.0', 'id': 5, 'method': 'server/discover', 'params': {'_meta': meta, 'pad': 'x' * 8_000_000}}).encode() + b'\n'
run = subprocess.run([str(helper), '-DeliaCheckData', str(folder)], input=long_line, capture_output=True, timeout=timeout)
assert run.returncode == 0 and run.stderr == b'', (run.returncode, run.stdout[:200], run.stderr)
discovery = json.loads(run.stdout)
assert discovery['id'] == 5 and discovery['result']['resultType'] == 'complete', discovery


def peak(requests):
    """The helper's peak memory in bytes, as `time -l` reports it, after `requests` reads of the ready call."""
    read = {'jsonrpc': '2.0', 'method': 'tools/call', 'params': {'_meta': meta, 'name': 'read_call', 'arguments': {'id': ready['id']}}}
    lines = b''.join(json.dumps(dict(read, id=i)).encode() + b'\n' for i in range(requests))
    run = subprocess.run(['/usr/bin/time', '-l', str(helper), '-DeliaCheckData', str(folder)], input=lines, capture_output=True,
                         timeout=timeout)
    assert run.returncode == 0 and run.stdout.count(b'\n') == requests, (run.returncode, run.stderr[-500:])
    return int(re.search(rb'(\d+)\s+maximum resident set size', run.stderr).group(1))


# Each request's Foundation objects go with its reply: without a pool drained per request, 10,000 reads held about five
# times the memory of 100.
few, many = peak(100), peak(10_000)
assert many < few * 1.5, f'the helper kept {many - few} more bytes after 10,000 requests than after 100'

assert snapshot(folder) == before, 'the folder changed'
shutil.rmtree(folder)
print(f'check-mcp-helper: Debug answers {len(replies)} lines, a long one and 10,000 in the memory of 100, in English and Russian, and changes nothing')
