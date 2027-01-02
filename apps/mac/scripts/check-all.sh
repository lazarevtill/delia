#!/bin/bash
# Every Mac check, before every pull request (docs/operations/build.md): the shared checks, the diarizer's framework,
# llama.cpp's server, the tests of both Swift packages, the real-time object allowlist/self-tests, controller checks,
# privacy resources, then the Xcode project, Debug/Release startup tests and both app builds, each with its helper for AI
# apps and its llama.cpp server. It stops at the first failure.
set -euo pipefail
cd "$(dirname "$0")/../../.."

xcodegen_version=2.49.1 # docs/architecture/dependencies.md

# Each pass must run tests, including the timing check when run separately.
swift_test() {
    swift test "$@" 2>&1 | tee /dev/stderr | grep -E "Test run with [1-9][0-9]* tests? .*passed" > /dev/null
}

python3 -m unittest discover -s tools/tests
python3 tools/delia.py check
# The diarizer's sherpa-onnx framework, before SwiftPM resolves it: built once from the pinned release, then verified.
python3 apps/mac/scripts/build-sherpa-diarizer.py "$PWD" "$PWD/_prive/sherpa-diarizer-build"
# llama.cpp's server, before XcodeGen names its files: staged once from the pinned release, then verified.
python3 -I apps/mac/scripts/fetch-llama-server.py "$PWD" "$PWD/_prive/llama-server-build"
# Contention with the rest of DeliaCore can double the list parser's CPU time. Keep its original budget.
list_timing=aHundredThousandItemListIsReadAtOnce
swift_test --package-path apps/mac/Packages/DeliaCore --skip "$list_timing"
swift_test --package-path apps/mac/Packages/DeliaCore --filter "$list_timing"
swift_test --package-path apps/mac/Packages/DeliaKit
python3 apps/mac/scripts/check-audio-rt.py --self-test
# The tests that time the main actor, catch an animation frame or wait for one layout's callback or a view's teardown run alone, after the rest:
# beside them, the other tests hold the main actor and they miss their moment. Both passes use one build.
# The rest run at most 8 at a time: a test's time limit counts from its start, and over a thousand started at once wait their turn on
# the one main actor longer than that.
timing='leavingOrCoveringTheIslandWhileItSpringsOpenEndsItsWork|theRestingIslandTakesOnlyThePointerOverItsShape|settingsSavesRunOffTheMainActorInOrder|theRestingCardsMicrophoneReadEndsWithTheCard|aPlanAcrossThreeHundredCallsIsTimed|searchingALargeLibraryNeverHoldsTheMainActor|renderedTranscriptMeasuresItsLazyRows|aTranscriptViewTakenDownIsFreed'
# A test process that ends early, also with status 0, prints no run summary, so each pass's summary is required too.
passed=$(python3 apps/mac/scripts/check-capture-controller.py --experimental-maximum-parallelization-width 8 --skip "$timing" --then --filter "$timing" 2>&1 | tee /dev/stderr \
    | grep -cE "Test run with [1-9][0-9]* tests? .*passed" || true)
test "$passed" -eq 2
if [ "$(xcodegen --version)" != "Version: $xcodegen_version" ]; then
    echo "check-all.sh: XcodeGen $xcodegen_version is needed; docs/operations/build.md says how to install it" >&2
    exit 1
fi
python3 apps/mac/scripts/privacy-strings.py
xcodegen --spec apps/mac/project.yml
xcodebuild -project apps/mac/Delia.xcodeproj -scheme Delia -configuration Debug -destination 'platform=macOS,arch=arm64' -derivedDataPath apps/mac/DerivedData -quiet build
# The helper for AI apps inside each build, run only over a check folder (docs/specs/mcp.md R2).
python3 apps/mac/scripts/check-mcp-helper.py Debug
python3 -I tools/check-mcp-stream.py apps/mac/DerivedData/Build/Products/Debug/Delia.app/Contents/MacOS/delia-mcp
python3 apps/mac/scripts/check-llama-server.py Debug
# Startup isolation and error reporting compile and run in both configurations, without launching the app.
for configuration in Debug Release; do
    xcodebuild -project apps/mac/Delia.xcodeproj -scheme StartupTests -configuration "$configuration" -destination 'platform=macOS,arch=arm64' -derivedDataPath apps/mac/DerivedData -quiet build-for-testing
    xcrun xctest "apps/mac/DerivedData/Build/Products/$configuration/StartupTests.xctest" 2>&1 | tee /dev/stderr | grep -E "Test run with [1-9][0-9]* tests? .*passed" > /dev/null
done
xcodebuild -project apps/mac/Delia.xcodeproj -scheme Delia -configuration Release -destination 'platform=macOS,arch=arm64' -derivedDataPath apps/mac/DerivedData -quiet build
python3 apps/mac/scripts/check-mcp-helper.py Release
python3 apps/mac/scripts/check-llama-server.py Release
