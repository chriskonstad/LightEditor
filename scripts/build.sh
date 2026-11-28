#!/bin/zsh
# Regenerates the Xcode project and builds the app for iOS (device and simulator) and macOS.
#   scripts/build.sh               all three
#   scripts/build.sh --ios-device  only the iOS device build (scripts/test-all.sh: the UI
#                                  stages build for the simulator and the Mac already)
set -euo pipefail
cd "$(dirname "$0")/.."
if [[ ${1:-} == --ios-device ]]; then
    # Its own derived data, so it can run beside the UI stages' builds.
    xcodebuild -scheme LightEditor -destination 'generic/platform=iOS' -derivedDataPath build/DeviceCheck build -quiet CODE_SIGNING_ALLOWED=NO
    echo "Build OK"
    exit 0
fi
xcodegen generate
xcodebuild -scheme LightEditor -destination 'platform=macOS' -derivedDataPath build/DerivedData build -quiet
xcodebuild -scheme LightEditor -destination 'generic/platform=iOS Simulator' -derivedDataPath build/DerivedData build -quiet
# Device builds need a signing team; this only checks that the code compiles.
xcodebuild -scheme LightEditor -destination 'generic/platform=iOS' -derivedDataPath build/DerivedData build -quiet CODE_SIGNING_ALLOWED=NO
echo "Build OK"
