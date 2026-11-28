#!/bin/zsh
# The pre-merge check: everything, side by side, with a summary at the end.
#
#   1. performance budgets, alone first, since they time the GPU and need a quiet machine
#   2. then all at once:
#      - EditorCore unit tests, the real-RAW tests on Fixtures/ and the AI-model tests
#      - the same tests under the Thread Sanitizer, and under Address + UB Sanitizers
#      - the iOS device build (the simulator and Mac builds happen in the UI stages)
#      - iOS UI tests, sharded across simulators, with the thread checkers loaded
#      - the Mac UI tests (they take over the mouse and keyboard)
#
#   scripts/test-all.sh            all of it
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
ui=1 ui_args=()
for arg in "$@"; do
    case $arg in
        --no-ui) ui=0 ;;
        --ui-all) ui_args+=(--all) ;;
        -h|--help) sed -n '2,19p' "$0"; exit 0 ;;
        *) echo "Unknown option $arg" >&2; exit 2 ;;
    esac
done
mkdir -p build/test-all
rm -f build/test-all/*.log
started=$(date +%s)
typeset -A pids starts limits
names=()

# stage <name> <stall s> <limit s> <command…>: starts it in the background.
stage() {
    local name=$1 stall=$2 limit=$3
    shift 3
    names+=$name
    starts[$name]=$(date +%s)
    watch_run build/test-all/${name// /-}.log $stall $limit "$@" &
    pids[$name]=$!
}

results=() failed=0
finish() {
    local name=$1
    wait ${pids[$name]}
    local rc=$? log=build/test-all/${name// /-}.log
    local dt=$(( $(date +%s) - starts[$name] ))
    if (( rc == 0 )); then
        results+=("PASS  $(printf '%4d' $dt) s  $name")
    else
        local state=FAIL
        grep -q "^HUNG" $log && state=HUNG
        results+=("$state  $(printf '%4d' $dt) s  $name   ($log)")
        failed=1
        echo "── $state: $name"
        tail -25 $log | sed 's/^/    /'
    fi
}

echo "▶ performance budgets (alone)"
stage "performance budgets" 120 300 env EDITORCORE_RAW_FIXTURES=$PWD/Fixtures EDITORCORE_PERF_BUDGETS=1 scripts/test-fast.sh --filter PerformanceBudget
finish "performance budgets"

echo "▶ everything else, in parallel"
stage "unit, RAW and models" 150 600 env EDITORCORE_RAW_FIXTURES=$PWD/Fixtures TEST_STALL_SECONDS=120 scripts/test-fast.sh --models
stage "thread sanitizer" 180 600 scripts/test-sanitizers.sh --only thread
stage "address and UB sanitizers" 180 600 scripts/test-sanitizers.sh --only address
stage "iOS device build" 300 900 scripts/build.sh --ios-device
if (( ui )); then
    stage "iOS UI tests" 300 1200 scripts/test-ui.sh $ui_args
    if automationmodetool 2>&1 | grep -q "requires user authentication"; then
        results+=("SKIP          Mac UI tests   (allow UI automation once: sudo automationmodetool enable-automationmode-without-authentication)")
    else
        stage "Mac UI tests" 300 900 scripts/test-mac-ui.sh
    fi
fi
for name in ${names[2,-1]}; do finish "$name"; done

echo
printf '%s\n' $results
grep -h "^BUDGET " build/test-all/performance*.log 2>/dev/null | sed 's/^/      /'
grep -h "PERF " build/test-all/Mac-UI-tests.log 2>/dev/null | sed 's/^ */      /'
echo "Total $(( $(date +%s) - started )) s"
exit $failed
