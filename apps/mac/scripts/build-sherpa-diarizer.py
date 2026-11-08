"""Build a Mac arm64 XCFramework from checked upstream release bytes; no privileged operations.

Usage: build-sherpa-diarizer.py <checkout> <cache>. An existing framework is never rebuilt: it is reused only when its
files match the receipt written beside it, else the script fails until the framework is removed by hand."""
from pathlib import Path
import hashlib,json,subprocess,tarfile,tempfile,urllib.request,sys,shutil
root=Path(sys.argv[1]).resolve();config=json.loads((root/'shared/config/sherpa-diarizer-mac.json').read_text())
out=root/'apps/mac/Packages/DeliaKit/Frameworks/SherpaDiarizationC.xcframework'
receipt=out.parent/'sherpa-diarizer-build.json'
def hashes():return {str(p.relative_to(out)):hashlib.sha256(p.read_bytes()).hexdigest() for p in out.rglob('*') if p.is_file()}
if out.exists():
 if receipt.is_file() and json.loads(receipt.read_text())==dict(version=config['version'],files=hashes()):raise SystemExit(0)
 raise SystemExit('framework-mismatch: remove apps/mac/Packages/DeliaKit/Frameworks and rebuild')
cache=Path(sys.argv[2]).resolve();cache.mkdir(parents=True,exist_ok=True)
for key in ('archive','header'):
 row=config[key];path=cache/row['name']
 if not path.exists():
  with urllib.request.urlopen(row['url'],timeout=60) as response,path.open('xb') as dest:shutil.copyfileobj(response,dest)
 if path.stat().st_size!=row['size'] or hashlib.sha256(path.read_bytes()).hexdigest()!=row['sha256']:raise SystemExit('artifact-mismatch: remove '+row['name']+' from the cache')
with tempfile.TemporaryDirectory(dir=cache) as temporary:
 work=Path(temporary)
 with tarfile.open(cache/config['archive']['name']) as archive:archive.extractall(work,filter='data')
 libs=sorted((work/config['folder']/'lib').glob('*.a'))
 if {p.name for p in libs}!=set(config['libraries']):raise SystemExit('unexpected-libraries')
 headers=work/'headers';headers.mkdir();shutil.copy2(cache/config['header']['name'],headers/'c-api.h')
 (headers/'module.modulemap').write_text('module SherpaDiarizationC { header "c-api.h" export * }\n')
 library=work/'libSherpaDiarizationC.a'
 subprocess.run(['xcrun','libtool','-static','-o',str(library),*map(str,libs)],check=True)
 out.parent.mkdir(parents=True,exist_ok=True)
 subprocess.run(['xcodebuild','-create-xcframework','-library',str(library),'-headers',str(headers),'-output',str(out)],check=True)
 receipt.write_text(json.dumps(dict(version=config['version'],files=hashes()),sort_keys=True)+'\n')
