#!/bin/bash
# The UI check without desktop input (docs/platforms/mac.md, The UI check): isolated data, synthetic notes, the app's
# own actions, its own window image and accessibility tree. `scale` builds Release with the check (DELIA_UI_CHECK) into
# its own DerivedData folder and adds the 10,000-note list and two-hour note timings.
set -euo pipefail
cd "$(dirname "$0")/../../.."
if pgrep -x Delia > /dev/null; then echo "Close Delia before the UI check" >&2; exit 1; fi
mkdir -p _prive/capture/ui-check
run=$(mktemp -d "$PWD/_prive/capture/ui-check/run.XXXXXX")
app=apps/mac/DerivedData/Build/Products/Debug/Delia.app
scale=NO
if [ "${1:-}" = "scale" ]; then
    scale=YES
    xcodebuild -project apps/mac/Delia.xcodeproj -scheme Delia -configuration Release -destination 'platform=macOS,arch=arm64' \
        -derivedDataPath apps/mac/DerivedData/UICheck -clonedSourcePackagesDirPath apps/mac/DerivedData/SourcePackages -quiet build \
        OTHER_SWIFT_FLAGS='$(inherited) -DDELIA_UI_CHECK'
    app=apps/mac/DerivedData/UICheck/Build/Products/Release/Delia.app
fi
"$app/Contents/MacOS/Delia" -DeliaCheckData "$run/data" -DeliaUICheck "$run/reports" -DeliaUIScale "$scale" -DeliaRunCheck "$run/window.txt" 2>"$run/app.log" && status=0 || status=$?
cat "$run/app.log" >&2
if grep -Fq 'reentrant operation in its NSTableView delegate' "$run/app.log"; then
    echo "AppKit reentered the table while it was updating" >&2
    status=1
fi
cat "$run"/reports/*/result.txt
if [ -f "$run/reports/failed.txt" ]; then cat "$run/reports/failed.txt"; fi
if [ -f "$run/reports/plain.txt" ]; then cat "$run/reports/plain.txt"; fi
if [ -f "$run/reports/timings.json" ]; then cat "$run/reports/timings.json"; echo; fi
echo "$run/reports"
test "$status" -eq 0
