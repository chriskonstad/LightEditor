#!/bin/zsh
# A scripted tour of recent features (UITests/FeatureTourTests.swift) in a throwaway
# simulator, with screenshots and a screen recording, to look at after a UI change.
#
#   scripts/ui-tour.sh                         the whole tour on an iPhone 18 Pro
#   scripts/ui-tour.sh --only testDepthMask    one demo: a FeatureTourTests method, or
#                                              Class/method for any UI test; repeatable
#   scripts/ui-tour.sh --device "iPad Pro 13-inch (M5)"
#   scripts/ui-tour.sh --landscape             turn the video upright for a demo held in
#                                              landscape left (the simulator records portrait)
#   scripts/ui-tour.sh --no-build              reuse the last UI test build
#
# Output: build/ui-tour/<device>/tour/NN-<step>.png and build/ui-tour/<device>/<name>.mp4,
# where the name is "tour" or the methods run. With ffmpeg installed, the video is scaled
# to 1280 px and compressed (about 1 MB a minute, small enough to watch on a phone). It is
# also copied to the main checkout's build/review/<branch>/, where it outlives the
# worktree, for review after the work is done.
# The simulator comes from the machine-wide pool (scripts/lib/simpool.py), never one
# of yours, and the app reads a copy of Fixtures/ as a folder library, never a Photos
# library.
set -euo pipefail
cd "$(dirname "$0")/.."
root=$PWD
source scripts/lib/simulators.sh

device="iPhone 18 Pro" build=1 only=() landscape=0
while (( $# )); do
    case $1 in
        --device) shift; device=$1 ;;
        --only) shift; only+=("$1") ;;
        --landscape) landscape=1 ;;
        --no-build) build=0 ;;
        -h|--help) sed -n '2,21p' "$0"; exit 0 ;;
        *) echo "Unknown option $1" >&2; exit 2 ;;
    esac
    shift
done

# The tests to run, and the video's name.
filter=() name=tour
for spec in $only; do
    [[ $spec == */* ]] || spec=FeatureTourTests/$spec
    filter+=(-only-testing:LightEditorUITests/$spec)
done
(( ${#filter} )) || filter=(-only-testing:LightEditorUITests/FeatureTourTests)
(( ${#only} )) && name=${(j:+:)${only##*/}}

derived=build/UITests
out=$root/build/ui-tour
dir=$out/${device// /-}
video=$dir/$name.mp4
rm -rf $video $out/tour.xcresult && mkdir -p $dir

if [[ ! -e Models ]]; then
    main=$(cd "$(git rev-parse --git-common-dir)/.." && pwd)
    [[ -d $main/Models ]] && ln -s "$main/Models" Models
fi

# What the simulator reads and writes stays in /private/tmp: the repo is usually in
# ~/Desktop, which macOS guards with a prompt a simulator waits on silently.
tmp=/private/tmp/LightEditorUITests-tour-$$
rm -rf $tmp && mkdir -p $tmp/library $tmp/fixtures $tmp/output
sims_on_exit "rm -rf $tmp"
library=$tmp/library
cp -c Fixtures/DSC04921.ARW Fixtures/DSCF2763.jpg $library/
cp -c Fixtures/DSC04921.ARW Fixtures/DSCF2030.raf UITests/Fixtures/watermark-logo.svg $tmp/fixtures/

recorder=""
sims_on_exit '[[ -n $recorder ]] && kill -INT $recorder 2>/dev/null && wait $recorder 2>/dev/null'

if (( build )); then
    echo "Building for testing…"
    xcodegen generate --quiet
    # Check xcodebuild's own status: after `| grep … || true`, $pipestatus is true's,
    # so a failed build used to fall through to testing the previous build.
    if ! xcodebuild build-for-testing -scheme LightEditorUITests -destination 'generic/platform=iOS Simulator' \
        -derivedDataPath $derived -quiet > build/ui-build.log 2>&1; then
        grep -E "error:" build/ui-build.log | grep -v DVTProvisioningProfileManager | sort -u | head -20
        echo "Build failed (build/ui-build.log)" >&2
        exit 1
    fi
fi

# A simulator from the machine-wide pool (waits its turn), shut down however this ends.
sims_lease 1 1 "$(sims_label ui-tour "$device")"
udid=$(sims_device "$device" ${sim_slots[1]})
sims_boot $udid >/dev/null
xcrun simctl io $udid recordVideo --codec h264 --force $video >/dev/null 2>&1 &
recorder=$!
sleep 1

echo "Touring on $device…"
set +e
TEST_RUNNER_UITEST_LIBRARY=$library \
TEST_RUNNER_UITEST_FIXTURES=$tmp/fixtures \
TEST_RUNNER_UITEST_OUTPUT=$tmp/output \
xcodebuild test-without-building -scheme LightEditorUITests -derivedDataPath $derived \
    -destination "id=$udid" $filter \
    -collect-test-diagnostics never -resultBundlePath $out/tour.xcresult -quiet > $out/last.log 2>&1
rc=$?
set -e
kill -INT $recorder 2>/dev/null; wait $recorder 2>/dev/null || true
recorder=""
cp -R $tmp/output/. $out/ 2>/dev/null || true

# Each failed assertion's message, from the result bundle.
xcrun xcresulttool get test-results tests --path $out/tour.xcresult 2>/dev/null | python3 -c "
import json, sys
def walk(node):
    if node.get('nodeType') == 'Failure Message': print('  ' + node.get('name', ''))
    for child in node.get('children', []): walk(child)
try:
    for root in json.load(sys.stdin).get('testNodes', []): walk(root)
except Exception: pass
" || true
# Smaller and upright for watching on a phone: the raw recording is full resolution at a
# high bit rate (67 MB for 80 s).
if [[ -s $video ]] && command -v ffmpeg >/dev/null; then
    filter_chain="scale='if(gt(iw,ih),1280,-2)':'if(gt(iw,ih),-2,1280)'"
    (( landscape )) && filter_chain="transpose=2,$filter_chain"
    if ffmpeg -v error -y -i $video -vf "$filter_chain" -c:v libx264 -crf 30 -preset veryfast \
        -pix_fmt yuv420p -an -movflags +faststart $video.small.mp4; then
        mv $video.small.mp4 $video
    else
        rm -f $video.small.mp4
    fi
fi

# A copy for review that outlives this worktree: the main checkout's build/review/<branch>/.
main=$(cd "$(git rev-parse --git-common-dir)/.." && pwd)
branch=$(git rev-parse --abbrev-ref HEAD)
review=$main/build/review/${branch//\//-}/${device// /-}-$name.mp4
if [[ -s $video ]] && mkdir -p ${review:h} 2>/dev/null && cp $video $review 2>/dev/null; then
    video=$review
fi
echo "Screenshots: ${dir#$root/}/tour/   Log: build/ui-tour/last.log"
echo "Video: $video"
echo "Tour $([[ $rc -eq 0 ]] && echo passed || echo FAILED)"
exit $rc
