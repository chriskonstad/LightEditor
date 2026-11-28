#!/bin/zsh
# UI tests in iOS simulators, sharded so they run side by side: each screen-audit
# configuration (default text size, the largest accessibility size, iPad landscape),
# the journeys, and the behavior and interruption tests each get a simulator of
# their own. The app runs with the Main Thread Checker and the Thread Performance
# Checker loaded, and any report from our code fails the run.
#
#   scripts/test-ui.sh                   iPhone SE (smallest screen) and iPad mini
#   scripts/test-ui.sh --quick           only the default-size audit, journeys, behavior and
#                                        interruptions (scripts/test-all.sh's default)
#   scripts/test-ui.sh --all             ...plus iPhone 18 Pro Max and iPad Pro 13-inch
#   scripts/test-ui.sh --devices "iPhone 17e,iPad Air 11-inch (M4)"
#   scripts/test-ui.sh --only testScreensAtDefaultTextSize     one test method
#   scripts/test-ui.sh --only JourneyTests                     one class (or Class/method)
#   scripts/test-ui.sh --no-build        reuse the last build
#   scripts/test-ui.sh --report-only     write the audit without failing on it
#   scripts/test-ui.sh --record-baseline accept this run's findings into UITests/audit-baseline.txt
#
# Screenshots and audit.txt land in build/ui-screenshots/<device>/<orientation>-<size>/.
# Each device gets a small pool of simulators (UI_SIMS_PER_DEVICE, 3), and its shards
# run through the pool longest first. Each shard's log is build/ui-results/shard-N.log. A shard with no output for
# UI_STALL_SECONDS (120) or running past UI_SHARD_LIMIT (900) is stopped as hung; a
# single test past its time allowance fails on its own. The simulators are the run's
# own ("LightEditor UITest …"), deleted afterwards, and the app reads a copy of
# Fixtures/ as a folder library, never a Photos library.
set -euo pipefail
cd "$(dirname "$0")/.."
root=$PWD
source scripts/lib/watchdog.sh

devices=("iPhone SE (3rd generation)" "iPad mini (A17 Pro)")
build=1 only="" strict=1 record=0 quick=0
while (( $# )); do
    case $1 in
        --all) devices=("iPhone SE (3rd generation)" "iPad mini (A17 Pro)" "iPhone 18 Pro Max" "iPad Pro 13-inch (M5)") ;;
        --devices) shift; devices=("${(@s:,:)1}") ;;
        --only) shift; only=$1 ;;
        --keep) ;;  # Accepted for old habits; simulators are per run now.
        --no-build) build=0 ;;
        --quick) quick=1 ;;
        --report-only) strict=0 ;;
        --record-baseline) strict=0 record=1 ;;
        -h|--help) sed -n '2,22p' "$0"; exit 0 ;;
        *) echo "Unknown option $1" >&2; exit 2 ;;
    esac
    shift
done

started=$(date +%s)
derived=build/UITests
results=build/ui-results
rm -rf $results build/ui-screenshots && mkdir -p $results

# A worktree has no Models/ (not in git); borrow the main checkout's so the project builds.
if [[ ! -e Models ]]; then
    main=$(cd "$(git rev-parse --git-common-dir)/.." && pwd)
    if [[ -d $main/Models ]]; then ln -s "$main/Models" Models; echo "Linked Models/ from $main"; fi
fi

# Everything a simulator reads or writes lives in /private/tmp, not the repo: the repo is
# usually in ~/Desktop, which macOS guards with a privacy prompt that a simulator waits
# on silently (the library came up empty and the run stalled). Results are copied back.
work=/private/tmp/LightEditorUITests-ios
rm -rf $work && mkdir -p $work/library $work/fixtures $work/output
library=$work/library
cp -c Fixtures/DSC04921.ARW Fixtures/DSCF2763.jpg $library/
cp -c Fixtures/DSC04921.ARW Fixtures/DSCF2030.raf UITests/Fixtures/watermark-logo.svg $work/fixtures/
cp UITests/audit-baseline.txt $work/baseline.txt

# The shards: (device, tests). iPhones are portrait-only, so no landscape shard.
shards=()
add_shard() { shards+=("$1|$2"); }
for device in $devices; do
    if [[ -n $only ]]; then
        [[ $only == */* || $only == *Tests ]] && add_shard $device "$only" || add_shard $device "ScreenAuditTests/$only"
        continue
    fi
    # Longest first, so the pool finishes together.
    (( quick )) || [[ $device != iPad* ]] || add_shard $device "ScreenAuditTests/testScreensInLandscape"
    add_shard $device "JourneyTests"
    add_shard $device "ScreenAuditTests/testScreensAtDefaultTextSize"
    add_shard $device "EditorBehaviorTests InterruptionTests"
    (( quick )) || add_shard $device "ScreenAuditTests/testScreensAtLargestAccessibilityTextSize"
done

# A pool of simulators per device, created and booted while the app builds. Each
# installs the app with its models (about 1.5 GB), hence a bounded pool, not one each.
runtime_for() {
    xcrun simctl list runtimes -j | python3 -c "
import json, sys
device = sys.argv[1]
runtimes = [r for r in json.load(sys.stdin)['runtimes']
            if r['platform'] == 'iOS' and r['isAvailable'] and any(t['name'] == device for t in r['supportedDeviceTypes'])]
print(max(runtimes, key=lambda r: [int(p) for p in r['version'].split('.')])['identifier'] if runtimes else '')
" "$1"
}
typeset -A runtimes
udids=()
sims_per_device=${UI_SIMS_PER_DEVICE:-3}
cleanup() {
    for udid in $udids; do
        xcrun simctl shutdown $udid >/dev/null 2>&1 || true
        xcrun simctl delete $udid >/dev/null 2>&1 || true
    done
}
trap cleanup EXIT
# pool[device] is that device's simulators; slot N's shards run one after another.
typeset -A pool
index=0
for device in $devices; do
    count=0
    for shard in $shards; do [[ ${shard%%|*} == $device ]] && count=$(( count + 1 )); done
    (( count > sims_per_device )) && count=$sims_per_device
    runtimes[$device]=$(runtime_for "$device")
    [[ -n ${runtimes[$device]} ]] || { echo "No iOS runtime supports \"$device\"" >&2; exit 1; }
    for i in {1..$count}; do
        index=$(( index + 1 ))
        # "· N" keeps the pool's simulators apart; UITestConfig.deviceName drops it.
        udid=$(xcrun simctl create "LightEditor UITest $device · $index" "$device" "${runtimes[$device]}")
        udids+=$udid
        pool[$device]="${pool[$device]:-} $udid"
    done
done
boots=()
for udid in $udids; do
    { xcrun simctl boot $udid && xcrun simctl bootstatus $udid >/dev/null; } >/dev/null 2>&1 &
    boots+=$!
done

if (( build )); then
    echo "Building for testing (${#udids} simulators booting meanwhile)…"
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
for pid in $boots; do wait $pid || true; done
xctestrun=$(ls -t $derived/Build/Products/*.xctestrun 2>/dev/null | head -1)
[[ -n $xctestrun ]] || { echo "No test build in $derived; run without --no-build" >&2; exit 1; }
app=$(find $derived/Build/Products/Debug-iphonesimulator -maxdepth 1 -name "LightEditor.app" | head -1)

# Checker reports from the app in one simulator's log since a moment. "[Internal]"
# ones are waits inside Apple's frameworks: listed, not failing.
reports() {
    xcrun simctl spawn $1 log show --style compact --start "$2" \
        --predicate 'process == "LightEditor" AND (subsystem == "com.apple.MainThreadChecker" OR subsystem == "com.apple.runtime-issues")' 2>/dev/null \
        | grep -E "Main Thread Checker:|Hang Risk" || true
}

# Prove both checkers report before trusting a clean run: the app breaks each rule
# once on purpose (-DebugCheckerViolation).
canary=${udids[1]}
xcrun simctl install $canary "$app"
since=$(date "+%Y-%m-%d %H:%M:%S")
SIMCTL_CHILD_DYLD_INSERT_LIBRARIES=/usr/lib/libMainThreadChecker.dylib:/usr/lib/libRPAC.dylib SIMCTL_CHILD_MTC_LOG_REPORTS_TO_OS_LOG=1 \
    xcrun simctl launch $canary com.chriskonstad.lighteditor -FixtureLibrary $library -ResetState YES -DebugCheckerViolation YES >/dev/null
# A freshly booted simulator under load can take a while; wait for both reports.
found=""
for _ in {1..12}; do
    sleep 5
    found=$(reports $canary "$since")
    grep -q "Main Thread Checker:" <<< "$found" && grep -q "Hang Risk" <<< "$found" && break
done
xcrun simctl terminate $canary com.chriskonstad.lighteditor >/dev/null 2>&1 || true
if ! grep -q "Main Thread Checker:" <<< "$found" || ! grep -q "Hang Risk" <<< "$found"; then
    echo "The checkers didn't report the deliberate violations, so a clean run would mean nothing." >&2
    exit 1
fi

# The shards through each device's pool, each watched for hangs.
since=$(date "+%Y-%m-%d %H:%M:%S")
echo "Testing ${#shards} shards on ${#udids} simulators: ${(j:, :)devices}"
stall=${UI_STALL_SECONDS:-120} limit=${UI_SHARD_LIMIT:-900}
run_shard() {
    local n=$1 udid=$2 tests=$3 filter=()
    for t in ${=tests}; do filter+=(-only-testing:"LightEditorUITests/$t"); done
    TEST_RUNNER_UITEST_LIBRARY=$library \
    TEST_RUNNER_UITEST_FIXTURES=$work/fixtures \
    TEST_RUNNER_UITEST_BASELINE=$work/baseline.txt \
    TEST_RUNNER_UITEST_OUTPUT=$work/output \
    TEST_RUNNER_UITEST_STRICT=$strict \
    TEST_RUNNER_UITEST_CHECKERS=1 \
    WATCH_SAMPLE="Devices/$udid/.*/LightEditor.app/LightEditor" \
    watch_run $results/shard-$n.log $stall $limit \
        xcodebuild test-without-building -xctestrun $xctestrun -destination "id=$udid" $filter \
            -test-timeouts-enabled YES -default-test-execution-time-allowance 420 -maximum-test-execution-time-allowance 600 \
            -collect-test-diagnostics never -resultBundlePath $results/shard-$n.xcresult
}
# One worker per simulator: it takes every k-th shard of its device, in order.
worker() {
    local udid=$1 slot=$2 size=$3 device=$4 seen=0
    for n in {1..${#shards}}; do
        [[ ${shards[$n]%%|*} == $device ]] || continue
        seen=$(( seen + 1 ))
        (( (seen - 1) % size == slot )) || continue
        # "|| …": under set -e a failing shard would otherwise end this worker early.
        local shard_rc=0
        run_shard $n $udid "${shards[$n]#*|}" || shard_rc=$?
        echo $shard_rc > $results/shard-$n.status
    done
}
pids=()
for device in $devices; do
    sims=(${=pool[$device]})
    for slot in {1..${#sims}}; do
        worker ${sims[$slot]} $(( slot - 1 )) ${#sims} "$device" &
        pids+=$!
    done
done
for pid in $pids; do wait $pid || true; done
# A shard that failed or hung gets one more try, alone, once the machine is calmer: under
# full load XCUITest's accessibility queries sometimes stop answering. Retries are reported.
retried=()
for n in {1..${#shards}}; do
    [[ $(cat $results/shard-$n.status 2>/dev/null || echo 1) == 0 ]] && continue
    device=${shards[$n]%%|*}
    udid=${${=pool[$device]}[1]}
    mv $results/shard-$n.log $results/shard-$n.first-try.log 2>/dev/null
    rm -rf $results/shard-$n.xcresult
    echo "Retrying shard $n (${shards[$n]#*|} on $device)…"
    shard_rc=0
    run_shard $n $udid "${shards[$n]#*|}" || shard_rc=$?
    echo $shard_rc > $results/shard-$n.status
    retried+=$n
done
rc=0
typeset -A shard_status
for n in {1..${#shards}}; do
    shard_status[$n]=$(cat $results/shard-$n.status 2>/dev/null || echo 1)
    [[ ${shard_status[$n]} == 0 ]] || rc=1
done
# The screenshots and audits back into the repo.
mkdir -p build/ui-screenshots && cp -R $work/output/. build/ui-screenshots/ 2>/dev/null || true

echo
for n in {1..${#shards}}; do
    shard=${shards[$n]}
    log=$results/shard-$n.log
    summary=$(xcrun xcresulttool get test-results summary --path $results/shard-$n.xcresult 2>/dev/null | python3 -c "
import json, sys
s = json.load(sys.stdin)
print(f\"{s.get('passedTests', 0)} passed, {s.get('failedTests', 0)} failed, {s.get('skippedTests', 0)} skipped\")" 2>/dev/null || echo "no results")
    state=$([[ ${shard_status[$n]} == 0 ]] && echo "PASS" || { grep -q "^HUNG" $log && echo "HUNG" || echo "FAIL"; })
    (( ${retried[(Ie)$n]} )) && summary+=" (retried; first try in shard-$n.first-try.log)"
    printf "%-5s %-28s %-58s %s\n" $state "${shard%%|*}" "${shard#*|}" "$summary"
    if [[ $state != PASS ]]; then
        grep -E "error:|\[FAIL\]|^HUNG" $log | grep -v DVTProvisioningProfileManager | sed 's/^.*: error: /    error: /' | sort -u | head -12
        [[ $state == HUNG ]] && grep -E "^\s+t = " $log | tail -5 | sed 's/^/    /'
    fi
done

# Checker reports from every simulator.
all=""
for udid in $udids; do all+=$(reports $udid "$since")$'\n'; done
echo "$all" | grep . > $results/checker-reports.txt || true
internal=$(grep -c "\[Internal\]" $results/checker-reports.txt || true)
ours=$(grep -v "\[Internal\]" $results/checker-reports.txt | grep . || true)
(( internal > 0 )) && echo "$internal checker reports inside Apple's frameworks (build/ui-results/checker-reports.txt), not failing"
if [[ -n $ours ]]; then
    echo "Checker reports in our code (build/ui-results/checker-reports.txt):"
    sed -E 's/^.*(Main Thread Checker:|\[com\.apple\.runtime-issues:Hang Risk\])/\1/' <<< "$ours" | sort | uniq -c | sort -rn | head -10
    rc=1
fi
echo

if (( record )); then
    # Replace the baseline's lines for each device and configuration that ran.
    python3 - UITests/audit-baseline.txt build/ui-screenshots/*/*/baseline.txt(N) <<'PY'
import sys
target, runs = sys.argv[1], sys.argv[2:]
try:
    lines = open(target).read().splitlines()
except FileNotFoundError:
    lines = []
header = [l for l in lines if l.startswith("#")]
entries = {l for l in lines if l and not l.startswith("#")}
for run in runs:
    run_lines = open(run).read().splitlines()
    prefix = run_lines[0].removeprefix("# prefix: ")
    current = {l for l in run_lines[1:] if l}
    entries = {e for e in entries if not e.startswith(prefix)} | current
open(target, "w").write("\n".join(header + sorted(entries)) + "\n")
print(f"Recorded {len(entries)} known findings in {target}")
PY
fi

for report in build/ui-screenshots/*/*/audit.txt(N); do
    printf "%-60s %s\n" "${report#build/ui-screenshots/}" "$(sed -n 3p $report)"
done
echo
echo "Screenshots: build/ui-screenshots/   Logs and results: $results/"
echo "UI tests $([[ $rc -eq 0 ]] && echo passed || echo FAILED) in $(( $(date +%s) - started )) s"
exit $rc
