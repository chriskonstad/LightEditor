#!/bin/zsh
# App Store screenshots for iPhone 6.9", iPad 13" (landscape) and the Mac, from a
# folder library of the two fixtures without people in them. See
# docs/app-store/screenshots.md for the set and the sizes.
#
#   scripts/app-store-screenshots.sh              all three
#   scripts/app-store-screenshots.sh --ios        iPhone and iPad only
#   scripts/app-store-screenshots.sh --mac        Mac only
#   scripts/app-store-screenshots.sh --no-build   reuse the last builds
#   scripts/app-store-screenshots.sh --duo        iPhone Duo too (asks you to unfold it)
#
# Output: build/screenshots/{iphone,ipad,mac}/NN-<screen>.png. iOS shots come from
# AppStoreScreenshotTests in throwaway simulators with a clean status bar; Mac shots
# from one Debug launch each with -SnapshotTo. Never touches a Photos library.
set -euo pipefail
cd "$(dirname "$0")/.."
root=$PWD
source scripts/lib/simulators.sh

ios=1 mac=1 build=1 duo=0
while (( $# )); do
    case $1 in
        --ios) mac=0 ;;
        --mac) ios=0 ;;
        --duo) duo=1 ;;
        --no-build) build=0 ;;
        -h|--help) sed -n '2,14p' "$0"; exit 0 ;;
        *) echo "Unknown option $1" >&2; exit 2 ;;
    esac
    shift
done

out=$root/build/screenshots
photos=(Fixtures/DSCF2030.raf Fixtures/DSC04921.ARW)
# Simulators read and write here, not in the repo: it's usually in ~/Desktop, which macOS
# guards with a prompt a simulator waits on silently.
work=/private/tmp/LightEditorUITests-shots-$$
rm -rf $work && mkdir -p $work
sims_on_exit "rm -rf $work"

if (( ios )); then
    devices=("iPhone 18 Pro Max" "iPad Pro 13-inch (M5)")
    folders=(iphone ipad)
    # The Duo boots folded, and nothing scriptable unfolds it (no simctl or XCTest
    # command): it needs Device Hub's Open pose button, once per simulator.
    if (( duo )); then devices+=("iPhone Duo"); folders+=(duo); fi
    derived=build/UITests
    library=$work/library
    mkdir -p $library && cp -c $photos $library/

    typeset -A udids
    # The status bar override stays with a pool simulator unless cleared.
    sims_on_exit 'for udid in ${(v)udids}; do xcrun simctl status_bar $udid clear >/dev/null 2>&1; done'

    if (( build )); then
        echo "Building for testing…"
        xcodegen generate --quiet
        set +e
        xcodebuild build-for-testing -scheme LightEditorUITests -destination 'generic/platform=iOS Simulator' \
            -derivedDataPath $derived -quiet > build/ui-build.log 2>&1
        rc=$?
        set -e
        (( rc == 0 )) || { grep -E "error:" build/ui-build.log | head -20; echo "Build failed (build/ui-build.log)" >&2; exit 1; }
    fi

    destinations=()
    # One simulator per device, all at once, from the machine-wide pool (waits its turn).
    sims_lease ${#devices} ${#devices} "$(sims_label app-store-screenshots)"
    (( ${#sim_slots} == ${#devices} )) || { echo "Needs ${#devices} simulator slots; LIGHTEDITOR_SIM_SLOTS allows ${#sim_slots}" >&2; exit 1; }
    for i in {1..${#devices}}; do
        device=${devices[$i]}
        udid=$(sims_device "$device" ${sim_slots[$i]})
        udids[$device]=$udid
        sims_boot $udid >/dev/null
        xcrun simctl status_bar $udid override --time 9:41 --batteryState charged --batteryLevel 100 \
            --cellularBars 4 --wifiBars 3 --dataNetwork wifi
        destinations+=(-destination "id=$udid")
    done
    if (( duo )); then
        # Nothing scriptable unfolds the Duo: simctl has no pose command, and
        # Device Hub's Open pose button can only be reached through Accessibility,
        # which a terminal usually isn't granted. So ask, then watch the screen
        # size instead of waiting on Return — the unfolded screen is much wider,
        # and this way the run carries on by itself whenever the button is pressed.
        open -a DeviceHub --args -CurrentDeviceUDID ${udids[iPhone Duo]} 2>/dev/null || open -a DeviceHub
        echo "In Device Hub, unfold \"LightEditor UITest iPhone Duo · slot ${sim_slots[3]}\" with the Open pose button. Waiting…"
        unfolded=0
        for attempt in {1..120}; do
            shot=$work/duo-pose.png
            if xcrun simctl io ${udids[iPhone Duo]} screenshot $shot >/dev/null 2>&1; then
                width=$(sips -g pixelWidth $shot 2>/dev/null | awk '/pixelWidth/ {print $2}')
                if [[ -n $width ]] && (( width >= 1800 )); then unfolded=1; echo "Unfolded ($width px wide)."; break; fi
            fi
            sleep 5
        done
        (( unfolded )) || { echo "The Duo never unfolded (10 minutes). Capturing the others." >&2; devices=(${devices[1,2]}); folders=(${folders[1,2]}); destinations=(${destinations[1,4]}); }
    fi

    echo "Capturing on: ${(j:, :)devices}"
    set +e
    TEST_RUNNER_UITEST_LIBRARY=$library \
    TEST_RUNNER_UITEST_OUTPUT=$work/ios \
    xcodebuild test-without-building -scheme LightEditorUITests -derivedDataPath $derived \
        $destinations -only-testing:LightEditorUITests/AppStoreScreenshotTests \
        -maximum-concurrent-test-simulator-destinations ${#devices} \
        -collect-test-diagnostics never -quiet > $work/ios.log 2>&1
    rc=$?
    set -e
    grep -E "error:|\[FAIL\]" $work/ios.log | sed 's/^.*: error: /error: /' | sort -u | head -20 || true
    (( rc == 0 )) || { echo "iOS capture failed ($work/ios.log)" >&2; exit 1; }

    for i in {1..${#devices}}; do
        dest=$out/${folders[$i]}
        rm -rf $dest && mkdir -p $dest
        cp $work/ios/${devices[$i]// /-}/app-store/*.png $dest/
    done
fi

if (( mac )); then
    container=$HOME/Library/Containers/com.chriskonstad.lighteditor/Data
    app=build/DerivedData/Build/Products/Debug/LightEditor.app
    if (( build )); then
        echo "Building the Mac app…"
        xcodegen generate --quiet
        xcodebuild -scheme LightEditor -destination 'platform=macOS' -derivedDataPath build/DerivedData build -quiet \
            2>&1 | grep -E "error:" | head -20 || true
    fi
    [[ -d $app ]] || { echo "No Mac build at $app" >&2; exit 1; }
    # A sandboxed app reads only its own container. The terminal needs App Management
    # or Full Disk Access to write there (System Settings › Privacy & Security).
    library=$container/Shots
    { rm -rf $library && mkdir -p $library && cp $photos $library/; } || {
        echo "Couldn't copy into $library. Allow your terminal App Management or Full Disk Access." >&2
        exit 1
    }
    dest=$out/mac
    rm -rf $dest && mkdir -p $dest

    # name, then the launch arguments (the same set as AppStoreScreenshotTests).
    shots=(
        "01-light|-OpenAsset DSCF2030.raf -AutoTone YES -EditorTab light"
        "02-color|-OpenAsset DSC04921.ARW -EditorTab color -ScrollTo section.hsl -SetParams color.hsl.red.hue=12,color.hsl.red.saturation=-18,color.hsl.red.luminance=10,color.hsl.orange.saturation=25,color.vibrance=15"
        "03-grading|-OpenAsset DSCF2030.raf -ApplyPreset TealAndOrange -EditorTab color -ScrollTo section.grading -OpenWheel shadows"
        "04-presets|-OpenAsset DSCF2030.raf -ApplyPreset Velvia -AutoTone YES -EditorTab presets"
        "05-effects|-OpenAsset DSC04921.ARW -ApplyPreset BlackAndWhite -EditorTab effects -SetParams effects.vignette.amount=-35,effects.grain.amount=30"
        "06-masks|-OpenAsset DSCF2030.raf -AutoTone YES -EditorTab masks"
        "07-finish|-OpenAsset DSC04921.ARW -ApplyPreset ClassicChrome -EditorTab finish -SetParams finish.border.width=5,finish.border.bottom=12"
    )
    for shot in $shots; do
        name=${shot%%|*}
        args=(${(z)${shot#*|}})
        # Preset names are written above without spaces, and without "&",
        # which (z) would lex into a token of its own and drop from the name.
        args=(${args//TealAndOrange/Teal & orange})
        args=(${args//BlackAndWhite/B&W})
        args=(${args//ClassicChrome/Classic Chrome})
        snaps=$container/tmp/snaps-$name
        rm -rf $snaps && mkdir -p $snaps
        echo "Mac: $name"
        $app/Contents/MacOS/LightEditor -FixtureLibrary $library -ResetState YES -ApplePersistenceIgnoreState YES \
            -SnapshotTo $snaps -HideSidebar YES $args >/dev/null 2>&1 &
        pid=$!
        sleep 25
        kill $pid 2>/dev/null; wait $pid 2>/dev/null || true
        # (N) so a shot that wrote nothing is reported and the rest still run,
        # instead of zsh aborting the whole set on the unmatched glob.
        latest=$(ls -t $snaps/snapshot-*.png(N) 2>/dev/null | head -1)
        [[ -n $latest ]] && cp $latest $dest/$name.png || echo "  no snapshot for $name" >&2
    done
fi

rm -rf $work
echo "Screenshots: ${out#$root/}/"
for dir in $out/*(/); do
    for png in $dir/*.png(N); do
        printf '  %s  %s\n' "${png#$root/}" "$(sips -g pixelWidth -g pixelHeight $png | awk '/pixel/ {printf "%s ", $2}')"
    done
done
