#!/bin/zsh
# EditorCore's tests under the sanitizers: Thread Sanitizer (data races), then
# Address and Undefined Behavior Sanitizers (memory errors, overflow, misaligned
# access). Swift 6's checks catch most races at compile time, but not inside
# `@unchecked Sendable` types, locks and callbacks, which this catches at run time.
#
#   scripts/test-sanitizers.sh            both, side by side, without the AI-model tests (~1 min)
#   scripts/test-sanitizers.sh --models   with the LaMa, diffusion and depth tests too (+2 min)
#   scripts/test-sanitizers.sh --only thread     one of them (thread, or address for address+UB)
#
# Each builds into its own folder (.build-thread, .build-address), so they can run beside
# each other and beside the plain test run without fighting over one build.
#
# Fails on any sanitizer report, even if every test passes.
set -uo pipefail
cd "$(dirname "$0")/.."
skip=(--skip "InpaintTests|DiffusionInpaintTests|DepthModelTests")
kinds=("thread" "address undefined")
while (( $# )); do
    case $1 in
        --models) skip=() ;;
        --only) shift; [[ $1 == thread ]] && kinds=("thread") || kinds=("address undefined") ;;
    esac
    shift
done
mkdir -p build/sanitizers
failed=0
run() {
    local sanitizers=$1 name=${1// /+} flags=()
    for s in ${=sanitizers}; do flags+=(--sanitize=$s); done
    # Tests with a wall-clock limit loosen it under a sanitizer, which runs code several times slower.
    EDITORCORE_SANITIZER=$name swift test --package-path Packages/EditorCore --scratch-path Packages/EditorCore/.build-${name%%+*} $flags $skip \
        > build/sanitizers/$name.log 2>&1
}
pids=()
for sanitizers in $kinds; do run "$sanitizers" & pids+=$!; done
for i in {1..${#kinds}}; do
    sanitizers=${kinds[$i]}
    name=${sanitizers// /+}
    log=build/sanitizers/$name.log
    echo "▶ $sanitizers"
    wait ${pids[$i]}
    rc=$?
    reports=$(grep -c -E "WARNING: ThreadSanitizer|ERROR: AddressSanitizer|runtime error:" $log)
    summary=$(grep -E "Test run with .* (passed|failed)" $log | tail -1 | sed 's/^.*Test run/Test run/')
    if (( rc != 0 || reports > 0 )); then
        echo "  FAILED: $reports reports, $summary ($log)"
        grep -E -A12 "WARNING: ThreadSanitizer|ERROR: AddressSanitizer|runtime error:" $log | head -60
        failed=1
    else
        echo "  clean: $summary"
    fi
done
exit $failed
