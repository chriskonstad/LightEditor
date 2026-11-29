#!/bin/zsh
# Regenerates the Xcode project and builds the app for iOS (device and simulator) and macOS.
#   scripts/build.sh                  all three
#   scripts/build.sh --ios-device     only the iOS device build (scripts/test-all.sh: the UI
#                                     stages build for the simulator and the Mac already)
#   scripts/build.sh --ios-simulator  only the iOS Simulator build, in the UI tests' derived
#                                     data so either reuses the other's work
#   scripts/build.sh --mac            only the Mac build
# A single-platform build prints only errors (full log: build/build-<platform>.log).
set -euo pipefail
cd "$(dirname "$0")/.."
one() {
    local name=$1 destination=$2 derived=$3
    shift 3
    xcodegen generate --quiet
    if ! xcodebuild -scheme LightEditor -destination "$destination" -derivedDataPath $derived build -quiet "$@" \
        > build/build-$name.log 2>&1; then
        grep -E "error:" build/build-$name.log | grep -v DVTProvisioningProfileManager | sort -u | head -30
        echo "Build failed (build/build-$name.log)" >&2
        exit 1
    fi
    echo "Build OK ($name)"
    exit 0
}
mkdir -p build
case ${1:-} in
    # Its own derived data, so it can run beside the UI stages' builds.
    --ios-device) one ios-device 'generic/platform=iOS' build/DeviceCheck CODE_SIGNING_ALLOWED=NO ;;
    --ios-simulator) one ios-simulator 'generic/platform=iOS Simulator' build/UITests ;;
    --mac) one mac 'platform=macOS' build/DerivedData ;;
esac
xcodegen generate
xcodebuild -scheme LightEditor -destination 'platform=macOS' -derivedDataPath build/DerivedData build -quiet
xcodebuild -scheme LightEditor -destination 'generic/platform=iOS Simulator' -derivedDataPath build/DerivedData build -quiet
# Device builds need a signing team; this only checks that the code compiles.
xcodebuild -scheme LightEditor -destination 'generic/platform=iOS' -derivedDataPath build/DerivedData build -quiet CODE_SIGNING_ALLOWED=NO
echo "Build OK"
