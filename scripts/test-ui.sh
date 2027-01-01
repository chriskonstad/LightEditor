#!/bin/zsh
# UI tests in iOS simulators, sharded so they run side by side: each screen-audit
# configuration (default text size, landscape),
# the journeys, the behavior, interruption and Gray interface tests, and the recovery tests are a shard each. The app
# runs with the Main Thread Checker and the Thread Performance Checker loaded, and
# any report from our code fails the run.
#
#   scripts/test-ui.sh                   iPhone SE (smallest screen) and iPad mini
#   scripts/test-ui.sh --quick           only the default-size audit, journeys, behavior and
#                                        interruptions (scripts/test-all.sh's default)
#   scripts/test-ui.sh --all             ...plus iPhone 18 Pro Max and iPad Pro 13-inch
#   scripts/test-ui.sh --devices "iPhone 17e,iPad Air 11-inch (M4)"
#   scripts/test-ui.sh --only testScreensAtLargestAccessibilityTextSize
#                                        the largest-text audit: not run by default, since the
#                                        accessibility text sizes aren't a layout target
#   scripts/test-ui.sh --only testScreensAtDefaultTextSize     one test method
#   scripts/test-ui.sh --only JourneyTests                     one class (or Class/method);
#                                        repeat --only for several, each a shard of its own
#   scripts/test-ui.sh --gray            run the audits with the Gray interface (-interfaceTheme gray)
#   scripts/test-ui.sh --interface <dark|gray>
#   scripts/test-ui.sh --no-build        reuse the last build
#   scripts/test-ui.sh --report-only     write the audit without failing on it
#   scripts/test-ui.sh --record-baseline accept this run's findings into UITests/audit-baseline.txt
#
# Screenshots and audit.txt land in build/ui-screenshots/<device>/<orientation>-<size>/.
# Simulators come from the machine-wide pool (scripts/lib/simpool.py): at most
# LIGHTEDITOR_SIM_SLOTS (3) are booted at once across every worktree, so a run may
# wait its turn. This run asks for up to UI_SIMS (3) and starts with whatever it gets
# (at least one); each simulator works through the shards, longest first, switching
# device type when its own run out. Each shard's log is build/ui-results/shard-N.log. A
# shard with no output for UI_STALL_SECONDS (120) or running past UI_SHARD_LIMIT (900)
# is stopped as hung; a single test past its time allowance fails on its own. The
# simulators are shut down however the run ends, and the app reads a copy of Fixtures/
# as a folder library, never a Photos library.
set -euo pipefail
cd "$(dirname "$0")/.."
root=$PWD
source scripts/lib/watchdog.sh
source scripts/lib/simulators.sh

devices=("iPhone SE (3rd generation)" "iPad mini (A17 Pro)")
custom_devices=0
build=1 only=() strict=1 record=0 quick=0 interface_theme=""
while (( $# )); do
    case $1 in
        --all) devices=("iPhone SE (3rd generation)" "iPad mini (A17 Pro)" "iPhone 18 Pro Max" "iPad Pro 13-inch (M5)") ;;
        --devices) shift; devices=("${(@s:,:)1}"); custom_devices=1 ;;
        --only) shift; only+=("$1") ;;
        --gray) interface_theme="gray" ;;
        --interface) shift; interface_theme="$1" ;;
        --keep) ;;  # Accepted for old habits; simulators are per run now.
        --no-build) build=0 ;;
        --quick) quick=1 ;;
        --report-only) strict=0 ;;
        --record-baseline) strict=0 record=1 ;;
        -h|--help) sed -n '2,29p' "$0"; exit 0 ;;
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
# One folder per run: runs from other worktrees go on at the same time.
work=/private/tmp/LightEditorUITests-ios-$$
rm -rf $work && mkdir -p $work/library $work/fixtures $work/output
sims_on_exit "rm -rf $work"
library=$work/library
cp -c Fixtures/DSC04921.ARW Fixtures/DSCF2763.jpg $library/
cp -c Fixtures/DSC04921.ARW Fixtures/DSCF2030.raf UITests/Fixtures/watermark-logo.svg $work/fixtures/
cp UITests/audit-baseline.txt $work/baseline.txt

# The shards: (device, tests). Both iPhone and iPad run the landscape screen audit.
shards=()
base_devices=("${devices[@]}")
devices=()
add_shard() {
    shards+=("$1|$2")
    (( ${devices[(Ie)$1]} )) || devices+=("$1")
}
if (( ${#only} )); then
    for spec in $only; do
        if [[ $spec == *"|"* ]]; then
            add_shard "${spec%%|*}" "${spec#*|}"
        else
            test_spec=$([[ $spec == */* || $spec == *Tests ]] && echo "$spec" || echo "ScreenAuditTests/$spec")
            for device in $base_devices; do
                add_shard $device "$test_spec"
            done
        fi
    done
else
    for device in $base_devices; do
        # Longest first, so the pool finishes together.
        (( quick )) || add_shard $device "ScreenAuditTests/testScreensInLandscape"
        add_shard $device "JourneyTests"
        add_shard $device "ScreenAuditTests/testScreensAtDefaultTextSize"
        add_shard $device "EditorBehaviorTests InterruptionTests GrayInterfaceTests"
        add_shard $device "RecoveryTests"
    done
    # Always cover a 390 pt iPhone with Accessibility › Button Shapes enabled (issue #7).
    (( custom_devices )) || add_shard "iPhone 12 Pro" "ScreenAuditTests/testEditorWithButtonShapes"
fi

# Simulators: leased from the machine-wide pool and booted while the app builds. Each
# slot starts on the device type with the most shards still unassigned.
want=${UI_SIMS:-3}
(( want > ${#shards} )) && want=${#shards}
lease=$results/lease
{
    sims_lease $want 1 "$(sims_label "test-ui" "${(j:, :)only:-all}")" || exit 1
    print -l $sim_slots > $lease.granted
    typeset -A left
    for shard in $shards; do left[${shard%%|*}]=$(( ${left[${shard%%|*}]:-0} + 1 )); done
    for slot in $sim_slots; do
        best="" most=-1
        for device in $devices; do
            (( ${left[$device]:-0} > most )) && { best=$device; most=${left[$device]:-0}; }
        done
        left[$best]=$(( ${left[$best]} - 1 ))
        { udid=$(sims_device "$best" $slot) && sims_boot $udid >/dev/null && echo "$slot|$best|$udid" >> $lease.booted; } &
    done
    wait
    print -l $sim_slots > $lease
} > $results/lease.log 2>&1 &
leasing=$!

if (( build )); then
    echo "Building for testing (simulators boot meanwhile, as the pool allows)…"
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
# Waiting for slots says who holds them (the lease log), once a minute.
if kill -0 $leasing 2>/dev/null && [[ ! -s $lease.granted ]]; then
    echo "Getting simulators from the machine-wide pool (it says who holds them while it waits; \`just sims\` too)…"
    tail -f $results/lease.log 2>/dev/null & tailer=$!
    wait $leasing || true
    kill $tailer 2>/dev/null || true
else
    wait $leasing || true
fi
[[ -s $lease ]] || { cat $results/lease.log >&2; echo "Couldn't lease simulators" >&2; exit 1; }
booted=(${(f)"$(cat $lease.booted 2>/dev/null)"})
(( ${#booted} )) || { cat $results/lease.log >&2; echo "No simulator booted" >&2; exit 1; }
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

# Memory alarms from the app (`MemoryAlarm`: a frame far bigger than it shows, memory
# climbing fast beyond what jobs reserved, a job past its reservation). Any fails the
# run, whatever test raised it, so every UI test also checks memory.
alarms() {
    xcrun simctl spawn $1 log show --style compact --start "$2" \
        --predicate 'process == "LightEditor" AND subsystem == "com.chriskonstad.lighteditor" AND category == "alarm"' 2>/dev/null \
        | grep "ALARM" || true
}

# Prove both checkers and the memory alarms report before trusting a clean run: the
# app breaks each rule once on purpose (-DebugCheckerViolation, -DebugMemoryAlarm).
canary=${${booted[1]}##*|}
xcrun simctl install $canary "$app"
since=$(date "+%Y-%m-%d %H:%M:%S")
SIMCTL_CHILD_DYLD_INSERT_LIBRARIES=/usr/lib/libMainThreadChecker.dylib:/usr/lib/libRPAC.dylib SIMCTL_CHILD_MTC_LOG_REPORTS_TO_OS_LOG=1 \
    xcrun simctl launch $canary com.chriskonstad.lighteditor -FixtureLibrary $library -ResetState YES -DebugCheckerViolation YES -DebugMemoryAlarm YES >/dev/null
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
if ! alarms $canary "$since" | grep -q "test alarm"; then
    echo "The deliberate memory alarm wasn't found in the simulator's log, so a clean run would mean nothing." >&2
    exit 1
fi

# The shards through the simulators, each watched for hangs.
since=$(date "+%Y-%m-%d %H:%M:%S")
echo "Testing ${#shards} shards on ${#booted} simulator(s): ${(j:, :)devices}"
stall=${UI_STALL_SECONDS:-120} limit=${UI_SHARD_LIMIT:-900}
run_shard() {
    local n=$1 udid=$2 tests=$3 filter=() shapes=0 rc=0
    for t in ${=tests}; do filter+=(-only-testing:"LightEditorUITests/$t"); done
    if [[ $tests == *ButtonShapes* ]]; then
        shapes=1
        xcrun simctl spawn $udid defaults write com.apple.Accessibility ButtonShapesEnabled -bool true
    fi
    TEST_RUNNER_UITEST_LIBRARY=$library \
    TEST_RUNNER_UITEST_FIXTURES=$work/fixtures \
    TEST_RUNNER_UITEST_BASELINE=$work/baseline.txt \
    TEST_RUNNER_UITEST_OUTPUT=$work/output \
    TEST_RUNNER_UITEST_STRICT=$strict \
    TEST_RUNNER_UITEST_CHECKERS=1 \
    TEST_RUNNER_UITEST_INTERFACE_THEME=$interface_theme \
    WATCH_SAMPLE="Devices/$udid/.*/LightEditor.app/LightEditor" \
    watch_run $results/shard-$n.log $stall $limit \
        xcodebuild test-without-building -xctestrun $xctestrun -destination "id=$udid" $filter \
            -test-timeouts-enabled YES -default-test-execution-time-allowance 540 -maximum-test-execution-time-allowance 600 \
            -collect-test-diagnostics never -resultBundlePath $results/shard-$n.xcresult || rc=$?
    if (( shapes )); then
        xcrun simctl spawn $udid defaults delete com.apple.Accessibility ButtonShapesEnabled 2>/dev/null || true
    fi
    return $rc
}
# A simulator's checker reports are read before it shuts down (log show needs it booted).
retire() {
    reports $1 "$since" >> $results/checker-reports.raw 2>/dev/null || true
    alarms $1 "$since" >> $results/memory-alarms.raw 2>/dev/null || true
    sims_shutdown $1 >/dev/null 2>&1 || true
}
# The next shard for a simulator of this type: its own type's first, else any.
next_shard() {
    local type=$1 n
    for n in {1..${#shards}}; do
        [[ -e $results/claim-$n || ${shards[$n]%%|*} != $type ]] || { echo $n; return; }
    done
    for n in {1..${#shards}}; do [[ -e $results/claim-$n ]] || { echo $n; return; }; done
}
# One worker per simulator. mkdir is atomic, so each shard is claimed once.
worker() {
    local slot=$1 type=$2 udid=$3 n shard_rc
    while n=$(next_shard "$type") && [[ -n $n ]]; do
        mkdir $results/claim-$n 2>/dev/null || continue
        if [[ ${shards[$n]%%|*} != $type ]]; then
            retire $udid
            type=${shards[$n]%%|*}
            if ! { udid=$(sims_device "$type" $slot) && sims_boot $udid >/dev/null; }; then
                echo "Couldn't boot $type for shard $n" > $results/shard-$n.log
                echo 1 > $results/shard-$n.status
                continue
            fi
        fi
        echo "$slot" > $results/shard-$n.slot
        # "|| …": under set -e a failing shard would otherwise end this worker early.
        shard_rc=0
        run_shard $n $udid "${shards[$n]#*|}" || shard_rc=$?
        echo $shard_rc > $results/shard-$n.status
    done
    retire $udid
}
pids=()
for entry in $booted; do
    parts=("${(@s:|:)entry}")
    worker ${parts[1]} "${parts[2]}" ${parts[3]} &
    pids+=$!
done
for pid in $pids; do wait $pid || true; done
# A shard that failed or hung gets one more try, alone, once the machine is calmer: under
# full load XCUITest's accessibility queries sometimes stop answering. Retries are reported.
retried=()
slot=${${(@s:|:)booted[1]}[1]}
retry_udid="" retry_type=""
for n in {1..${#shards}}; do
    [[ $(cat $results/shard-$n.status 2>/dev/null || echo 1) == 0 ]] && continue
    device=${shards[$n]%%|*}
    if [[ $device != $retry_type ]]; then
        [[ -n $retry_udid ]] && retire $retry_udid
        retry_type=$device
        if ! { retry_udid=$(sims_device "$device" $slot) && sims_boot $retry_udid >/dev/null; }; then
            retry_udid="" retry_type=""
            continue
        fi
    fi
    mv $results/shard-$n.log $results/shard-$n.first-try.log 2>/dev/null
    rm -rf $results/shard-$n.xcresult
    echo "Retrying shard $n (${shards[$n]#*|} on $device)…"
    shard_rc=0
    run_shard $n $retry_udid "${shards[$n]#*|}" || shard_rc=$?
    echo $shard_rc > $results/shard-$n.status
    retried+=$n
done
[[ -n $retry_udid ]] && retire $retry_udid
sims_release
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

# Checker reports, collected from each simulator as it shut down.
grep . $results/checker-reports.raw > $results/checker-reports.txt 2>/dev/null || true
internal=$(grep -c "\[Internal\]" $results/checker-reports.txt || true)
ours=$(grep -v "\[Internal\]" $results/checker-reports.txt | grep . || true)
(( internal > 0 )) && echo "$internal checker reports inside Apple's frameworks (build/ui-results/checker-reports.txt), not failing"
if [[ -n $ours ]]; then
    echo "Checker reports in our code (build/ui-results/checker-reports.txt):"
    sed -E 's/^.*(Main Thread Checker:|\[com\.apple\.runtime-issues:Hang Risk\])/\1/' <<< "$ours" | sort | uniq -c | sort -rn | head -10
    rc=1
fi
grep . $results/memory-alarms.raw > $results/memory-alarms.txt 2>/dev/null || true
if [[ -s $results/memory-alarms.txt ]]; then
    echo "Memory alarms from the app (build/ui-results/memory-alarms.txt; the shard logs' times say which test):"
    sed -E 's/^([0-9-]+ [0-9:.]+).*ALARM /\1 ALARM /' $results/memory-alarms.txt | head -10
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
