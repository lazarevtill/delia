#!/bin/bash
# Rebuild the public meeting corpus from the committed recipe; audio stays in _prive/meetings/.
set -euo pipefail
# The first of these that runs Python 3.9 or later. Git Bash tries `python` first: there `python3` can be the
# Microsoft Store alias, which is not Python.
case "${OSTYPE:-}" in
  msys* | cygwin*) candidates="python python3" ;;
  *) candidates="python3 python" ;;
esac
python=
for candidate in $candidates; do
  if "$candidate" -c 'import sys; sys.exit(sys.version_info < (3, 9))' 2>/dev/null; then
    python=$candidate
    break
  fi
done
if [ -z "$python" ]; then
  echo "Python 3.9 or later is required; neither python3 nor python runs it." >&2
  exit 1
fi
# Isolated: the sources it reads are downloads.
exec "$python" -I - "$0" "$@" <<'DELIA_PYTHON'
import json
from pathlib import Path
import sys
ROOT = Path(sys.argv[1]).resolve().parents[1]
RECIPE = json.loads((ROOT / 'shared/config/meetings.json').read_text(encoding='utf-8'))
import argparse
import concurrent.futures
import csv
import gzip
import hashlib
import io
import json
import math
import os
from pathlib import Path
import re
import shutil
import subprocess
import time
import urllib.request
import wave
import xml.etree.ElementTree as ET
import zipfile

# Paths are resolved against the checkout, not the caller's working directory.
p = argparse.ArgumentParser(description='Rebuild the pinned Delia meeting speech set; no ASR/model download is needed.')
p.add_argument('--output', type=Path, default=ROOT / RECIPE["defaultOutput"])
p.add_argument('--cache', type=Path, default=ROOT / RECIPE['defaultCache'])
p.add_argument('--refresh', action='store_true', help='Download sources again even if the cache matches.')
mode = p.add_mutually_exclusive_group()
mode.add_argument('--check-decoder', action='store_true', help='Check only the compressed public audio against this platform’s WAV hashes without writing the set.')
mode.add_argument('--verify-only', action='store_true', help='Verify all WAVs, references and manifest without downloading.')
args = p.parse_args(sys.argv[2:])
out, cache = args.output.resolve(), args.cache.resolve()
items = RECIPE['items']
manifest = {'items': [x['manifest'] for x in items]}
csv.field_size_limit(RECIPE['csvFieldSizeLimit'])
# FFmpeg's float decoders round differently per CPU code path and build, so each platform has its own pinned decode;
# a platform without a `wavSha256` map decodes to the items' own hashes.
import platform
machine = platform.machine().lower()
PLATFORM = {'darwin': 'macos', 'win32': 'windows'}.get(sys.platform, sys.platform) + '-' + {'amd64': 'x86_64', 'aarch64': 'arm64'}.get(machine, machine)
if PLATFORM not in RECIPE['platformDecodes']:
    sys.exit(f"No pinned decode for {PLATFORM}; the meeting set is pinned on: {', '.join(RECIPE['platformDecodes'])}")
DECODE = RECIPE['platformDecodes'][PLATFORM]

def wav_sha256(spec):
    return DECODE.get('wavSha256', {}).get(spec['manifest']['id'], spec['wavSha256'])

def digest(path):
    h = hashlib.sha256()
    with path.open('rb') as f:
        while block := f.read(RECIPE['download']['blockBytes']):
            h.update(block)
    return h.hexdigest()

def word_count(text):
    return len(re.findall(r"[^\W_]+(?:['’\-][^\W_]+)*", text))

def verify():
    actual = json.loads((out / 'manifest.json').read_text(encoding='utf-8'))
    if actual != manifest:
        raise RuntimeError('manifest.json differs from the pinned recipe')
    expected_ids = {x['manifest']['id'] for x in items}
    assert {p.stem for p in out.glob('*.wav')} == expected_ids, 'Unexpected/missing WAVs'
    assert {p.stem for p in out.glob('*.txt')} == expected_ids, 'Unexpected/missing references'
    totals = {}
    for spec in items:
        m = spec['manifest']
        for suffix, expected in [('.wav', wav_sha256(spec)), ('.txt', spec['textSha256'])]:
            path = out / (m['id'] + suffix)
            if digest(path) != expected:
                raise RuntimeError(f'Checksum mismatch: {path}')
        text = (out / (m['id'] + '.txt')).read_text(encoding='utf-8')
        assert text.endswith('\n') and text.count('\n') == 1 and '\r' not in text
        assert word_count(text) == m['words']
        assert not re.search(r'[\[\]<>]|(?:Вопрос|В\.Путин|М\.Вялков|А\.Лихачёв|Г\.Никитин)\s*:', text)
        with wave.open(str(out / (m['id'] + '.wav'))) as w:
            assert (w.getnchannels(), w.getsampwidth(), w.getframerate(), w.getcomptype()) == (1, 2, 16000, 'NONE')
            assert w.getnframes() == round(m['seconds'] * 16000)
            assert w.getnframes() == round(m['endSeconds'] * 16000) - round(m['startSeconds'] * 16000)
            assert len(w.readframes(w.getnframes())) == w.getnframes() * 2
        t = totals.setdefault(m['language'], {'items': 0, 'seconds': 0, 'words': 0, 'meetings': set()})
        t['items'] += 1
        t['seconds'] += m['seconds']
        t['words'] += m['words']
        t['meetings'].add(spec.get('meeting', spec.get('session', spec.get('recordId'))))
    for language in RECIPE['validation']['languages']:
        t = totals[language]
        limits = RECIPE['validation']
        assert limits['minimumSeconds'] <= t['seconds'] <= limits['maximumSeconds']
        assert t['words'] >= limits['minimumWords'] and len(t['meetings']) >= limits['minimumMeetings']
        print(f"VERIFIED {language}: {t['items']} items, {len(t['meetings'])} meetings, {t['seconds']/60:.2f} minutes, {t['words']} words", flush=True)
    print(f'All {len(items)} WAV and {len(items)} reference SHA-256 checks passed.', flush=True)

if args.verify_only:
    verify()
    sys.exit(0)
if not shutil.which('ffmpeg'):
    sys.exit(f"ffmpeg is required (reference build on {PLATFORM}: {DECODE['ffmpegBuild']}). Install: {DECODE['install']}")
version = subprocess.check_output(['ffmpeg', '-version'], text=True).splitlines()[0]
print(version, flush=True)
if not re.match(r"^ffmpeg version " + re.escape(RECIPE["ffmpegVersion"]) + r"(?:-essentials_build-www\.gyan\.dev)?(?: |$)", version):
    sys.exit(f"This recipe requires FFmpeg {RECIPE['ffmpegVersion']} ({DECODE['ffmpegBuild']})")
print(f"Reference conversion on {PLATFORM}: {DECODE['ffmpegBuild']}, arguments {DECODE['ffmpegArgs']}; exact output checksums are mandatory.", flush=True)
if not args.check_decoder:
    out.mkdir(parents=True, exist_ok=True)
cache.mkdir(parents=True, exist_ok=True)


def fetch(s):
    target = cache / s['path']
    target.parent.mkdir(parents=True, exist_ok=True)
    if not args.refresh and target.exists() and target.stat().st_size == s['bytes'] and digest(target) == s['sha256']:
        print('Verified cache: ' + s['id'], flush=True)
        return s['id'], target
    headers = {'User-Agent': RECIPE['download']['userAgent']}
    if 'byteRange' in s:
        start, end = s['byteRange']
        headers['Range'] = f'bytes={start}-{end}'
    temp = target.with_name(target.name + '.part')
    for attempt in range(RECIPE['download']['attempts']):
        try:
            request = urllib.request.Request(s['url'], headers=headers)
            with urllib.request.urlopen(request, timeout=RECIPE['download']['timeoutSeconds']) as response:
                if 'byteRange' in s:
                    expected = f'bytes {start}-{end}/'
                    if response.status != 206 or not response.headers.get('Content-Range', '').startswith(expected):
                        raise RuntimeError(f"{s['id']}: server did not honor the exact byte range")
                h = hashlib.sha256()
                size = 0
                with temp.open('wb') as f:
                    while block := response.read(RECIPE['download']['blockBytes']):
                        size += len(block)
                        if size > s['bytes']:
                            raise RuntimeError('Source is larger than pinned size: ' + s['id'])
                        h.update(block)
                        f.write(block)
            if size != s['bytes'] or h.hexdigest() != s['sha256']:
                raise RuntimeError('Source hash/size changed: ' + s['id'])
            os.replace(temp, target)
            print('Downloaded and verified: ' + s['id'], flush=True)
            return s['id'], target
        except Exception:
            if attempt + 1 == RECIPE['download']['attempts']:
                raise
            time.sleep(attempt + 1)
    raise AssertionError('unreachable')

audio_ids = list(dict.fromkeys(x['audioSource'] for x in items if x['kind'] != 'ami'))
sources = [s for s in RECIPE['sources'] if not args.check_decoder or s['id'] in audio_ids]
with concurrent.futures.ThreadPoolExecutor(max_workers=RECIPE['download']['workers']) as pool:
    paths = dict(pool.map(fetch, sources))

# Decode each original recording once; preserve every sample between its cut points.
decoded = {}
for source_id in audio_ids:
    relevant = [x for x in items if x['audioSource'] == source_id]
    limit = math.ceil(max(x['manifest']['endSeconds'] for x in relevant) + RECIPE['decodePaddingSeconds'])
    target = paths[source_id].parent / 'rebuild-decoded.pcm'
    subprocess.run(['ffmpeg', '-nostdin', '-v', 'error', *DECODE['ffmpegArgs'], '-i', str(paths[source_id]), '-t', str(limit), '-map', '0:a:0', '-ac', '1', '-ar', '16000', '-f', 's16le', '-y', str(target)], check=True)
    decoded[source_id] = target
    print('Decoded: ' + source_id, flush=True)


def wav_data(spec):
    m = spec['manifest']
    nframes = round(m['endSeconds'] * 16000) - round(m['startSeconds'] * 16000)
    pcm_path = paths[spec['audioSource']] if spec['kind'] == 'ami' else decoded[spec['audioSource']]
    offset = 0 if spec['kind'] == 'ami' else round(m['startSeconds'] * 16000) * 2
    with pcm_path.open('rb') as f:
        f.seek(offset)
        pcm = f.read(nframes * 2)
    assert len(pcm) == nframes * 2, m['id']
    buffer = io.BytesIO()
    with wave.open(buffer, 'wb') as w:
        w.setparams((1, 2, 16000, 0, 'NONE', 'not compressed'))
        w.writeframes(pcm)
    return buffer.getvalue()


if args.check_decoder:
    checked = 0
    changed = 0
    for spec in items:
        if spec['kind'] == 'ami':
            continue
        actual = hashlib.sha256(wav_data(spec)).hexdigest()
        checked += 1
        if actual != wav_sha256(spec):
            print(spec['manifest']['id'], actual, flush=True)
            changed += 1
    if changed or not checked:
        sys.exit(f"Decoder verification failed: {changed} different, {checked} checked")
    print(f"Verified {checked} decoded WAV hashes.")
    sys.exit(0)


# Load only the selected source records. Source content is data, never executed.
ru_ids = {x['recordId'] for x in items if x['kind'] == 'kremlin'}
ru = {}
with gzip.open(paths['kremlin-transcripts'], 'rt', encoding='utf-8', newline='') as f:
    for row in csv.DictReader(f):
        if row['doc_id'] in ru_ids:
            ru[row['doc_id']] = row
assert ru.keys() == ru_ids
es_ids = {id for x in items if x['kind'] == 'voxpopuli' for id in x['rowIds']}
es = {}
with gzip.open(paths['voxpopuli-annotations'], 'rt', encoding='utf-8', newline='') as f:
    for row in csv.DictReader(f, delimiter='|'):
        if row['id_'] in es_ids:
            assert row['split'] in ('train', 'dev', 'test')
            es[row['id_']] = row
assert es.keys() == es_ids
annotations = zipfile.ZipFile(paths['ami-annotations'])

def text_for(spec):
    m = spec['manifest']
    if spec['kind'] == 'ami':
        words = []
        for name in annotations.namelist():
            if name.startswith('words/' + spec['meeting'] + '.'):
                speaker = name.split('.')[1]
                for node in ET.fromstring(annotations.read(name)):
                    if node.tag != 'w' or 'starttime' not in node.attrib or node.get('punc') == 'true':
                        continue
                    start, end = float(node.get('starttime')), float(node.get('endtime'))
                    assert not (start < m['startSeconds'] < end or start < m['endSeconds'] < end)
                    if m['startSeconds'] <= start and end <= m['endSeconds']:
                        words.append((start, speaker, end, node.text))
        # Stable chronological serialization, retaining lexical fillers and repetitions.
        words.sort(key=lambda w: (w[0], w[1], w[2]))
        text = ' '.join(w[3] for w in words)
    elif spec['kind'] == 'voxpopuli':
        rows = [es[id] for id in spec['rowIds']]
        assert all(x['session_id'] == spec['session'] for x in rows)
        assert len({x['speaker_id'] for x in rows}) == 1
        assert len({x['paragraph_id'] for x in rows}) == 1
        assert all(abs(float(a['end_time']) - float(b['start_time'])) < .002 for a, b in zip(rows, rows[1:]))
        import ast
        vads = [ast.literal_eval(x['vad']) for x in rows]
        assert all(len(x) == 1 for x in vads)
        assert round(vads[0][0][0] * 16000) == round(m['startSeconds'] * 16000)
        assert round(vads[-1][-1][1] * 16000) == round(m['endSeconds'] * 16000)
        text = ' '.join(' '.join(x['original_text'].split()) for x in rows)
    else:
        text = ru[spec['recordId']]['text']
        if spec['selection'] == 'press':
            prefix = 'Начало ответов на вопросы журналистов '
            assert text.startswith(prefix)
            text = text[len(prefix):]
        else:
            assert text.count('В.Кулешова:') >= 1
            text = text.split('В.Кулешова:')[0]
            text = re.sub(r'Г\.Никитин Никитин[^:]+:', '', text)
            text = re.sub(r'А\.Лихачёв Лихачёв[^:]+:', '', text)
        text = re.sub(r'\([^)]*\)|\[[^]]*\]|<[^>]*>', '', text)
        text = re.sub(r'\b(?:Вопрос|В\.Путин|Г\.Никитин|А\.Лихачёв|М\.Вялков)\s*:', '', text)
        text = ' '.join(text.split())
    assert word_count(text) == m['words'], m['id']
    return (text + '\n').encode('utf-8')

def put_checked(path, data, expected):
    if hashlib.sha256(data).hexdigest() != expected:
        raise RuntimeError(f"Output hash differs: {path.name}; the reference on {PLATFORM} is {DECODE['ffmpegBuild']}, arguments {DECODE['ffmpegArgs']}")
    temp = path.with_name(path.name + '.tmp')
    temp.write_bytes(data)
    os.replace(temp, path)

for spec in items:
    m = spec['manifest']
    put_checked(out / (m['id'] + '.wav'), wav_data(spec), wav_sha256(spec))
    put_checked(out / (m['id'] + '.txt'), text_for(spec), spec['textSha256'])
annotations.close()

def put_text(path, text):
    # Bytes, so Windows writes LF as the Mac does.
    path.write_bytes(text.encode('utf-8'))

put_text(out / 'manifest.json', json.dumps(manifest, ensure_ascii=False, indent=2) + '\n')
provenance = {k: RECIPE[k] for k in ('created', 'ffmpegVersion', 'sources', 'items', 'rejected', 'limitations')}
if 'wavSha256' in DECODE:
    provenance['platformDecode'] = {PLATFORM: DECODE}
put_text(out / 'provenance.json', json.dumps(provenance, ensure_ascii=False, indent=2) + '\n')
put_text(out / 'alignment.json', json.dumps({'items': RECIPE['alignment']}, ensure_ascii=False, indent=2) + '\n')
checksums = []
for spec in items:
    for suffix, expected in [('.wav', wav_sha256(spec)), ('.txt', spec['textSha256'])]:
        checksums.append(f"{expected}  {spec['manifest']['id']}{suffix}")
for name in ('manifest.json', 'provenance.json', 'alignment.json'):
    checksums.append(f'{digest(out / name)}  {name}')
put_text(out / 'SHA256SUMS', '\n'.join(checksums) + '\n')
put_text(out / 'README.md', RECIPE['readme'])
verify()
# Verify metadata files too, without depending on platform-specific sha256sum commands.
for line in (out / 'SHA256SUMS').read_text().splitlines():
    expected, name = line.split('  ', 1)
    assert digest(out / name) == expected, name
print('Rebuild complete: ' + str(out), flush=True)

DELIA_PYTHON
