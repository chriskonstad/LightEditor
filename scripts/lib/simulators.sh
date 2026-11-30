# Simulators for the test scripts, from the machine-wide pool (scripts/lib/simpool.py).
# Source it from the repo root, then:
#
#   sims_lease <want> <min> <label>   waits for a turn, leases between min and want
#                                     simulator slots, sets $sim_slots; the slots are
#                                     released, and their simulators shut down, however
#                                     the script ends (even if killed: a guard watches it)
#   sims_device <type> <slot>         prints the UDID of that slot's simulator of <type>
#   sims_boot <udid>                  boots it and waits until it's ready
#   sims_shutdown <udid…>             shuts them down
#   sims_release                      releases early (the exit trap does it otherwise)
#   sims_lock <name> <label>          a machine-wide mutex (released with the slots)
#
# At most LIGHTEDITOR_SIM_SLOTS (3) LightEditor test simulators are booted at once,
# across every worktree and agent; a run waits its turn and says who it's waiting for.
# `just sims` shows the pool and `just sim-clean` deletes its idle simulators.
#
# A script that sources this must not set its own EXIT trap without calling
# sims_release from it; sims_on_exit adds a command to run at exit instead.

simpool=(python3 ${0:A:h}/simpool.py)
# ${0:A:h} is this file's folder when sourced by path; fall back to the repo layout.
[[ -f ${simpool[2]} ]] || simpool=(python3 $PWD/scripts/lib/simpool.py)
sim_slots=()
sims_exit_commands=()

sims_on_exit() { sims_exit_commands+=("$1"); }

sims_kill_tree() {
    local child
    for child in $(pgrep -P $1 2>/dev/null); do sims_kill_tree $child; done
    kill -TERM $1 2>/dev/null || true
}

sims_cleanup() {
    local cmd child
    # The script's own exit commands first (a screen recording finishes on SIGINT).
    for cmd in $sims_exit_commands; do eval "$cmd" || true; done
    # Workers still running (the script was interrupted) would keep testing on
    # simulators that are about to shut down.
    for child in $(pgrep -P $$ 2>/dev/null); do sims_kill_tree $child; done
    $simpool release --owner $$ 2>/dev/null || true
}
trap sims_cleanup EXIT
# EXIT traps don't run on a signal unless the signal ends the script through `exit`.
trap 'exit 130' INT
trap 'exit 143' TERM
trap 'exit 129' HUP

sims_lease() {
    local want=$1 min=$2 label=$3 granted
    # The guard releases the slots if this script dies without its EXIT trap (SIGKILL).
    $simpool guard --owner $$
    $simpool sweep || true
    granted=$($simpool acquire --owner $$ --want $want --min $min --label "$label") || return 1
    sim_slots=(${=granted})
}

sims_device() { $simpool device "$1" "$2"; }
sims_boot() { $simpool boot "$1"; }
sims_shutdown() { (( $# )) && $simpool shutdown "$@" || true; }
sims_release() { $simpool release --owner $$ 2>/dev/null || true; }
sims_lock() {
    $simpool guard --owner $$
    $simpool lock "$1" --owner $$ --label "$2"
}

# The newest iOS runtime's simulators are named "LightEditor UITest <type> · slot K";
# UITestConfig.deviceName drops everything from " · ".
sims_label() { echo "$1 ($(basename $PWD)${2:+, $2})"; }
