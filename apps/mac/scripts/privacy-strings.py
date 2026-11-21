#!/usr/bin/env python3
"""Generate InfoPlist strings and usage descriptions from the catalog, never from English in project.yml."""
import json
from pathlib import Path

root = Path(__file__).resolve().parents[3]
catalog = json.loads((root / 'shared/strings/catalog.json').read_text(encoding='utf-8'))['strings']
keys = {'NSMicrophoneUsageDescription': 'capture.mic-usage', 'NSAudioCaptureUsageDescription': 'capture.system-usage',
        'NSCalendarsFullAccessUsageDescription': 'calendar.usage-mac'}
for language in json.loads((root / 'shared/strings/catalog.json').read_text(encoding='utf-8'))['languages']:
    folder = root / 'apps/mac/App/Generated' / (language + '.lproj')
    folder.mkdir(parents=True, exist_ok=True)
    text = ''.join(json.dumps(key) + ' = ' + json.dumps(catalog[value][language], ensure_ascii=False) + ';\n' for key, value in keys.items())
    with (folder / 'InfoPlist.strings').open('w', encoding='utf-8', newline='\n') as output:
        output.write(text)
project = root / 'apps/mac/project.yml'
text = project.read_text()
lines = text.splitlines()
lines = [line for line in lines if not any(line.strip().startswith(key + ':') for key in keys)]
index = lines.index('        LSUIElement: true') + 1
lines[index:index] = ['        ' + key + ': ' + json.dumps(catalog[value]['en'], ensure_ascii=False) for key, value in keys.items()]
with project.open('w', encoding='utf-8', newline='\n') as output:
    output.write('\n'.join(lines) + '\n')
