#!/bin/bash
# Every Mac check, before every pull request (docs/operations/build.md): the shared checks, the tests of both Swift
# packages, then the Xcode project generated and the app built. It stops at the first that fails.
set -euo pipefail
cd "$(dirname "$0")/../../.."

xcodegen_version=2.46.0 # docs/architecture/dependencies.md

# A package that passed no test fails too, so deleting its tests cannot leave the run green.
swift_test() {
    swift test --package-path "$1" 2>&1 | tee /dev/stderr | grep -E "Test run with [1-9][0-9]* tests? .*passed" > /dev/null
}

python3 -m unittest discover -s tools/tests
python3 tools/delia.py check
swift_test apps/mac/Packages/DeliaCore
swift_test apps/mac/Packages/DeliaKit
if [ "$(xcodegen --version)" != "Version: $xcodegen_version" ]; then
    echo "check-all.sh: XcodeGen $xcodegen_version is needed; docs/operations/build.md says how to install it" >&2
    exit 1
fi
xcodegen --spec apps/mac/project.yml
xcodebuild -project apps/mac/Delia.xcodeproj -scheme Delia -configuration Debug -destination 'platform=macOS,arch=arm64' -derivedDataPath apps/mac/DerivedData -quiet build
