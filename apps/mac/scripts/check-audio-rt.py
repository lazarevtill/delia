#!/usr/bin/env python3
"""Reject every unapproved undefined symbol in every real-time C target object."""
import argparse
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile

# Mach-O spelling, including the leading underscore. Atomics must remain lock-free/inlined.
# Mach clocks preserve the packet's absolute/continuous arrival pair; memcpy copies bounded bytes.
ALLOWED_UNDEFINED = {'_memcpy', '___memcpy_chk', '_mach_absolute_time', '_mach_continuous_time'}


def inspect(objects, directory):
    directory.mkdir(parents=True, exist_ok=True)
    if not objects:
        raise RuntimeError('no real-time target objects found')
    forbidden = set()
    for index, obj in enumerate(objects):
        shutil.copy2(obj, directory / f'{index}-{obj.name}')
        output = subprocess.check_output(['xcrun', 'nm', '-u', '-j', str(obj)], text=True)
        (directory / f'{index}-{obj.name}.undefined.txt').write_text(output)
        symbols = set(output.splitlines())
        bad = symbols - ALLOWED_UNDEFINED
        if bad:
            print('FAIL ' + str(obj) + ': ' + ', '.join(sorted(bad)))
            forbidden |= bad
        else:
            print('PASS undefined-symbol allowlist: ' + str(obj))
    return forbidden


def build(package, scratch, configuration):
    subprocess.run(['swift', 'build', '--package-path', str(package), '--build-system', 'native',
                    '--scratch-path', str(scratch), '-c', configuration, '--target', 'DeliaAudioRT'], check=True)
    # Inspect all objects in the target, including any later-added C helper, before linking or dead stripping.
    directories = {p.resolve() for p in scratch.glob('**/' + configuration + '/DeliaAudioRT.build')}
    if len(directories) != 1:
        raise RuntimeError('expected exactly one real-time target object directory: ' + repr(directories))
    objects = sorted(next(iter(directories)).rglob('*.o'))
    if not objects:
        raise RuntimeError('real-time target produced no objects')
    return objects


def negative_tests(repo, temporary, artifacts):
    target = repo / 'apps/mac/Packages/DeliaKit/Sources/DeliaAudioRT'
    original = (target / 'DeliaAudioRT.c').read_text()
    marker = '    DeliaRTRing *r = context;'
    assert original.count(marker) == 1
    tail_marker = '    atomic_fetch_or_explicit(&((DeliaRTFlags *)context)->bits, 4, memory_order_relaxed); return noErr;'
    assert original.count(tail_marker) == 1
    variants = {
        'malloc': ('_malloc', '#include <stdlib.h>\n' + original.replace(marker,
            '    static void *volatile escaped; escaped = malloc(16);\n' + marker)),
        'tail-helper': ('_DeliaRTExternalHelper', original.replace(tail_marker,
            '    extern OSStatus DeliaRTExternalHelper(AudioObjectID, UInt32, const AudioObjectPropertyAddress *, void *);\n'
            '    __attribute__((musttail)) return DeliaRTExternalHelper(object, count, addresses, context);')),
        'swift-export': ('_DeliaRTSwiftProbe', original.replace(marker,
            '    extern void DeliaRTSwiftProbe(void); DeliaRTSwiftProbe();\n' + marker)),
    }
    for variant, (expected, source) in variants.items():
        package = temporary / variant
        shutil.copytree(target, package / 'Sources/DeliaAudioRT')
        (package / 'Sources/DeliaAudioRT/DeliaAudioRT.c').write_text(source)
        (package / 'Package.swift').write_text('''// swift-tools-version: 6.4
import PackageDescription
let package = Package(name: "RTNegative", platforms: [.macOS(.v26)],
    targets: [.target(name: "DeliaAudioRT", linkerSettings: [.linkedFramework("CoreAudio")])])
''')
        if variant == 'swift-export':
            helper = package / 'SwiftProbe.swift'
            helper.write_text('@_cdecl("DeliaRTSwiftProbe") public func swiftProbe() {}\n')
            obj = package / 'SwiftProbe.o'
            subprocess.run(['xcrun', 'swiftc', '-parse-as-library', '-emit-object', str(helper), '-o', str(obj)], check=True)
            symbols = subprocess.check_output(['xcrun', 'nm', '-g', str(obj)], text=True)
            (artifacts / 'swift-helper-symbols.txt').write_text(symbols)
            shutil.copy2(obj, artifacts / 'SwiftProbe.o')
            if ' T _DeliaRTSwiftProbe' not in symbols:
                raise RuntimeError('missing actual Swift C export')
        for configuration in ('debug', 'release'):
            objects = build(package, package / '.build', configuration)
            directory = artifacts / variant / configuration
            command = [sys.executable, __file__, '--artifacts', str(directory)]
            for obj in objects:
                command += ['--object', str(obj)]
            checked = subprocess.run(command, text=True, capture_output=True)
            (directory / 'check.txt').write_text(checked.stdout + checked.stderr)
            if checked.returncode == 0 or expected not in checked.stdout:
                raise RuntimeError(f'{variant}/{configuration}: checker did not reject {expected}')
            # Save assembly as evidence of musttail code generation, never parse it for acceptance.
            if variant == 'tail-helper':
                for index, obj in enumerate(objects):
                    assembly = subprocess.check_output(['xcrun', 'otool', '-tvV', str(obj)], text=True)
                    (directory / f'{index}-tail.asm').write_text(assembly)
                    relocations = subprocess.check_output(['xcrun', 'otool', '-rv', str(obj)], text=True)
                    (directory / f'{index}-tail-relocations.txt').write_text(relocations)
            print(f'PASS negative {variant}/{configuration}: checker exit {checked.returncode}, rejected {expected}')


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument('--artifacts', type=Path)
    parser.add_argument('--self-test', action='store_true')
    parser.add_argument('--object', type=Path, action='append')
    args = parser.parse_args()
    repo = Path(__file__).resolve().parents[3]
    artifacts = args.artifacts or repo / '_prive/capture/rt'
    artifacts.mkdir(parents=True, exist_ok=True)
    if args.object:
        if inspect(args.object, artifacts):
            raise RuntimeError('unapproved undefined symbols')
        return
    with tempfile.TemporaryDirectory(prefix='delia-rt-') as temporary:
        temporary = Path(temporary)
        for configuration in ('debug', 'release'):
            objects = build(repo / 'apps/mac/Packages/DeliaKit', temporary / 'real', configuration)
            if inspect(objects, artifacts / configuration):
                raise RuntimeError(configuration + ': unapproved undefined symbols')
        if args.self_test:
            negative_tests(repo, temporary, artifacts)


if __name__ == '__main__':
    main()
