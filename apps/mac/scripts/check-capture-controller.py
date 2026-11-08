#!/usr/bin/env python3
"""Run the app controller against its real packages with injected devices, without launching AppKit. With
DELIA_HW_TESTS=1 and --filter stopWhileLiveLoadsKeepsCutoff it runs the opt-in real-device Stop measurement instead."""
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile

repo = Path(__file__).resolve().parents[3]
with tempfile.TemporaryDirectory(prefix='delia-controller-') as temporary:
    package = Path(temporary)
    tests = package / 'Tests'; tests.mkdir()
    for relative in ['apps/mac/App/RecordingController.swift', 'apps/mac/App/PermissionController.swift',
                     'apps/mac/App/SetupController.swift', 'apps/mac/App/CaptureRunCheck.swift', 'apps/mac/App/SetupModelBridge.swift',
                     'apps/mac/AppTests/TranscriptionIntegrationTests.swift', 'apps/mac/AppTests/IntegrationTests.swift',
                     'apps/mac/App/Generated/Strings.swift', 'apps/mac/AppTests/RecordingControllerTests.swift',
                     'apps/mac/AppTests/CaptureRunCheckTests.swift', 'apps/mac/AppTests/ControllerHardwareTests.swift']:
        shutil.copyfile(repo / relative, tests / Path(relative).name)
    config = package / 'shared/config/recording.json'; config.parent.mkdir(parents=True)
    shutil.copyfile(repo / 'shared/config/recording.json', config)
    core = json.dumps(str(repo / 'apps/mac/Packages/DeliaCore'))
    kit = json.dumps(str(repo / 'apps/mac/Packages/DeliaKit'))
    (package / 'Package.swift').write_text('''// swift-tools-version: 6.4
import PackageDescription
let package = Package(name: "CaptureControllerChecks", platforms: [.macOS(.v26)],
    dependencies: [.package(path: CORE), .package(path: KIT)],
    targets: [.testTarget(name: "CaptureControllerTests", dependencies: [
        .product(name: "DeliaCore", package: "DeliaCore"),
        .product(name: "DeliaAudio", package: "DeliaKit"),
        .product(name: "DeliaStore", package: "DeliaKit"),
        .product(name: "DeliaNotes", package: "DeliaKit"),
        .product(name: "DeliaSpeech", package: "DeliaKit")], path: "Tests")])
'''.replace('CORE', core).replace('KIT', kit))
    # Arguments go to swift test (a --filter); the opt-in hardware test reads the measured checkout's config.
    subprocess.run(['swift', 'test', '--package-path', str(package)] + sys.argv[1:], check=True,
                   env=dict(os.environ, DELIA_CHECKOUT=str(repo)))
