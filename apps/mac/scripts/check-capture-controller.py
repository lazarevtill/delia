#!/usr/bin/env python3
"""Run the app controller against its real packages with injected devices, without launching AppKit."""
import json
from pathlib import Path
import shutil
import subprocess
import tempfile

repo = Path(__file__).resolve().parents[3]
with tempfile.TemporaryDirectory(prefix='delia-controller-') as temporary:
    package = Path(temporary)
    tests = package / 'Tests'; tests.mkdir()
    for relative in ['apps/mac/App/RecordingController.swift', 'apps/mac/App/PermissionController.swift',
                     'apps/mac/App/SetupController.swift', 'apps/mac/App/CaptureRunCheck.swift', 'apps/mac/App/SetupModelBridge.swift',
                     'apps/mac/App/Mascot/MascotArt.swift', 'apps/mac/App/Mascot/MascotMotion.swift', 'apps/mac/App/Presence.swift',
                     'apps/mac/App/StartupChecks.swift', 'apps/mac/App/AppSettings.swift', 'apps/mac/App/HotKey.swift',
                     'apps/mac/App/LaunchAtLogin.swift', 'apps/mac/AppTests/TranscriptionIntegrationTests.swift',
                     'apps/mac/AppTests/IntegrationTests.swift',
                     'apps/mac/App/Generated/Strings.swift', 'apps/mac/AppTests/RecordingControllerTests.swift',
                     'apps/mac/AppTests/CaptureRunCheckTests.swift', 'apps/mac/AppTests/MascotArtTests.swift',
                     'apps/mac/AppTests/MascotResourcesTests.swift', 'apps/mac/AppTests/MascotMotionTests.swift',
                     'apps/mac/AppTests/AppSettingsTests.swift', 'apps/mac/AppTests/LaunchAtLoginTests.swift']:
        shutil.copyfile(repo / relative, tests / Path(relative).name)
    # The tests read these from the package root, as they read them from the checkout.
    for relative in ['shared/config/recording.json', 'shared/config/presence.json', 'shared/brand/tokens/delia-colours.json',
                     'shared/brand/mascot/delia-base.svg', 'shared/brand/mascot/delia-recording.svg', 'shared/brand/mascot/delia-ready.svg']:
        (package / relative).parent.mkdir(parents=True, exist_ok=True)
        shutil.copyfile(repo / relative, package / relative)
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
    # One test at a time: the probe tests have a 0.2 s window, and a hot-key or settings test holding the main actor
    # in parallel made them miss it.
    subprocess.run(['swift', 'test', '--no-parallel', '--package-path', str(package)], check=True)
