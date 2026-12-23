# Runs a command with a hang detector. Source this file, then:
#
#   watch_run <log> <stall seconds> <limit seconds> <command…>
#
# The command's output goes to <log>. It counts as stuck when, for <stall seconds>,
# its log hasn't grown AND its whole process tree has used no CPU: a deadlocked test
# sits at 0% CPU, while a quiet build or a long test keeps working. Stuck, or past
# <limit seconds>, it's stopped along with every process it started, and the function
# returns 124 after writing HUNG and the reason to the log, so a deadlock fails in
# minutes instead of holding a run for an hour. Otherwise it returns the command's status.
#
# With WATCH_SAMPLE set to a `pgrep -f` pattern, a hang first samples every matching
# process (`sample`, 3 s) into <log>.sample-<pid>.txt: a UI test that stops answering
# is usually the app's main thread stuck, and the sample shows where.

# Stops a process and all its descendants, children first.
kill_tree() {
    local pid=$1 child
    for child in $(pgrep -P $pid 2>/dev/null); do kill_tree $child; done
    kill -TERM $pid 2>/dev/null
}

# CPU seconds used so far by a process and all its descendants.
tree_cpu() {
    ps -A -o pid=,ppid=,time= | python3 -c "
import sys
root = int(sys.argv[1])
children, cpu = {}, {}
for line in sys.stdin:
    pid, ppid, t = line.split()
    children.setdefault(int(ppid), []).append(int(pid))
    parts = [float(p) for p in t.replace('-', ':').split(':')]
    seconds = 0.0
    for p in parts: seconds = seconds * 60 + p
    cpu[int(pid)] = seconds
total, stack = 0.0, [root]
while stack:
    p = stack.pop()
    total += cpu.get(p, 0)
    stack += children.get(p, [])
print(int(total))
" $1
}

watch_run() {
    local log=$1 stall=$2 limit=$3
    shift 3
    : > $log
    "$@" >> $log 2>&1 &
    local pid=$! started=$SECONDS last_size=-1 last_cpu=-1 last_change=$SECONDS reason="" size cpu
    while kill -0 $pid 2>/dev/null; do
        sleep 10
        size=$(stat -f %z $log 2>/dev/null || echo 0)
        cpu=$(tree_cpu $pid 2>/dev/null || echo 0)
        # Progress: new output, or a different CPU total than at the last look. The total
        # counts running processes only, so it drops when one finishes: comparing with the
        # highest so far called a run hung once its busy build steps had exited.
        if (( size != last_size || cpu != last_cpu )); then
            last_size=$size
            last_cpu=$cpu
            last_change=$SECONDS
        fi
        if (( SECONDS - last_change >= stall )); then
            reason="no output and no CPU use for $stall s"
        elif (( SECONDS - started >= limit )); then
            reason="still running after $limit s"
        fi
        if [[ -n $reason ]]; then
            if [[ -n ${WATCH_SAMPLE:-} ]]; then
                local stuck
                for stuck in $(pgrep -f "$WATCH_SAMPLE" 2>/dev/null); do
                    sample $stuck 3 -file $log.sample-$stuck.txt >/dev/null 2>&1
                    printf '\nSampled stuck process %s: %s\n' $stuck $log.sample-$stuck.txt >> $log
                done
            fi
            kill_tree $pid
            sleep 3
            kill -KILL $pid 2>/dev/null
            wait $pid 2>/dev/null
            printf '\nHUNG: %s; stopped.\n' "$reason" >> $log
            return 124
        fi
    done
    wait $pid
}
