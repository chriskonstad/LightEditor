#!/bin/zsh
# The pre-merge check: everything, side by side, with a summary at the end.
#
#   1. performance budgets, alone first, since they time the GPU and need a quiet machine
#   2. memory budgets, alone too, since they read the whole process's footprint
#   3. then all at once:
#      - EditorCore unit tests, the real-RAW tests on Fixtures/ and the AI-model tests
#      - the same tests under the Thread Sanitizer, and under Address + UB Sanitizers
#      - the iOS device build (the simulator and Mac builds happen in the UI stages)
#      - iOS UI tests, sharded across simulators, with the thread checkers loaded
#      - the Mac UI tests (they take over the mouse and keyboard)
#
#   scripts/test-all.sh            the everyday check: iOS UI is the quick tier (default-size
#                                  audit, journeys, behavior, interruptions); aims at ~5 min
#   scripts/test-all.sh --full     also the landscape audits
#   scripts/test-all.sh --no-ui    skip the UI tests (no simulators, no Mac UI)
#   scripts/test-all.sh --ui-all   UI tests on every device size, not just the quick pair
#
# Every stage runs under a hang detector (scripts/lib/watchdog.sh): one whose log stops
# growing for its stall time, or that runs past its limit, is stopped and reported as
# HUNG with its last output, so a deadlock fails in minutes. Logs are in build/test-all/.
# See docs/TESTING.md.
set -uo pipefail
cd "$(dirname "$0")/.."
source scripts/lib/watchdog.sh
ui=1 ui_args=(--quick)
for arg in "$@"; do
    case $arg in
        --no-ui) ui=0 ;;
        --ui-all) ui_args+=(--all) ;;
        --full) ui_args=(${ui_args:#--quick}) ;;
        -h|--help) sed -n '2,19p' "$0"; exit 0 ;;
        *) echo "Unknown option $arg" >&2; exit 2 ;;
    esac
done
mkdir -p build/test-all
rm -f build/test-all/*.log(N) build/test-all/*.status(N)
started=$(date +%s)
names=()

# stage <name> <stall s> <limit s> <command…>: starts it in the background; its exit
# status and run time land in build/test-all/<name>.status.
stage() {
    local name=$1 stall=$2 limit=$3
    shift 3
    names+=$name
    local base=build/test-all/${name// /-}
    {
        local t0=$SECONDS
        watch_run $base.log $stall $limit "$@"
        echo "$? $(( SECONDS - t0 ))" > $base.status
    } &
    last_pid=$!
}

results=() failed=0
report() {
    local name=$1 base=build/test-all/${1// /-}
    local rc=1 dt=0
    [[ -f $base.status ]] && read rc dt < $base.status
    if (( rc == 0 )); then
        results+=("PASS  $(printf '%4d' $dt) s  $name")
    else
        local state=FAIL
        grep -q "^HUNG" $base.log 2>/dev/null && state=HUNG
        results+=("$state  $(printf '%4d' $dt) s  $name   ($base.log)")
        failed=1
        echo "── $state: $name"
        tail -25 $base.log 2>/dev/null | sed 's/^/    /'
    fi
}

echo "▶ performance budgets (alone)"
stage "performance budgets" 120 300 env EDITORCORE_RAW_FIXTURES=$PWD/Fixtures EDITORCORE_PERF_BUDGETS=1 scripts/test-fast.sh --filter PerformanceBudget
wait
report "performance budgets"

echo "▶ memory budgets (alone)"
stage "memory budgets" 120 300 env EDITORCORE_RAW_FIXTURES=$PWD/Fixtures EDITORCORE_MEMORY_BUDGETS=1 scripts/test-fast.sh --filter MemoryBudget
wait
report "memory budgets"

echo "▶ everything else, in parallel"
# The AI-model tests go quiet for minutes under this load, so the unit tests' own stall
# detector gets longer; the watchdog around the stage still catches real hangs.
early=()
stage "unit, RAW and models" 150 600 env EDITORCORE_RAW_FIXTURES=$PWD/Fixtures TEST_STALL_SECONDS=420 scripts/test-fast.sh --models
early+=$last_pid
stage "thread sanitizer" 180 600 scripts/test-sanitizers.sh --only thread
early+=$last_pid
stage "address and UB sanitizers" 180 600 scripts/test-sanitizers.sh --only address
early+=$last_pid
stage "iOS device build" 300 900 scripts/build.sh --ios-device
early+=$last_pid
if (( ui )); then
    stage "iOS UI tests" 300 1200 scripts/test-ui.sh $ui_args
    if automationmodetool 2>&1 | grep -q "requires user authentication"; then
        results+=("SKIP          Mac UI tests   (allow UI automation once: sudo automationmodetool enable-automationmode-without-authentication)")
    else
        # Bounded: the Mac UI tests start once the unit tests, sanitizers and build are done.
        # Beside all of them they ran 4-5 times slower and timed out.
        for pid in $early; do wait $pid; done
        stage "Mac UI tests" 300 900 scripts/test-mac-ui.sh
    fi
fi
wait
for name in ${names[3,-1]}; do report "$name"; done

echo
printf '%s\n' $results
grep -h "^BUDGET " build/test-all/performance*.log 2>/dev/null | sed 's/^/      /'
grep -h "^MEMORY " build/test-all/memory*.log 2>/dev/null | sed 's/^/      /'
grep -h "PERF " build/test-all/Mac-UI-tests.log 2>/dev/null | sed 's/^ */      /'
echo "Total $(( $(date +%s) - started )) s"
exit $failed
