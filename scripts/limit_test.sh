#!/usr/bin/env bash
# Tests scripts/limit.sh with small numbers, in a control group of its own, so that running jobs are not touched.
set -uo pipefail
L="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/limit.sh"
unset CI; export RVP_SLICE=rvptest.slice RVP_MEM_TOTAL=300M
eat='import sys,time; b=bytearray(int(sys.argv[1])<<20); time.sleep(float(sys.argv[2]))'
bad=0
want() { if [[ "$2" == "$3" ]]; then echo "ok    $1"; else echo "WRONG $1: $2, expected $3"; bad=1; fi; }
run() { ( bash "$L" "$@" ) >/dev/null 2>&1; echo $?; }
if XDG_RUNTIME_DIR="${XDG_RUNTIME_DIR:-/run/user/$(id -u)}" systemctl --user show-environment >/dev/null 2>&1; then
want "a small command runs"                    "$(run python3 -c "$eat" 100 0)" 0
want "one above the ceiling is killed"         "$(run python3 -c "$eat" 400 0)" 137
want "the exit status passes through"          "$(run bash -c 'exit 7')" 7
want "a sourcing script outlives its child"    "$(bash -euc '. "$1"; r=0; python3 -c "$2" 400 0 || r=$?; echo $r' _ "$L" "$eat" 2>/dev/null)" 137
# The ceiling is on the sum. Which processes the kernel kills when the sum goes over is its choice: some kernels kill a second one of
# the same size before the memory of the first is back (docs/bugs.md, entry 17). Both then count as not run.
pair() { ( run python3 -c "$eat" "$1" 2 > /tmp/rvp_l1.$$ ) & ( run python3 -c "$eat" "$1" 2 > /tmp/rvp_l2.$$ ) & wait; sort -n /tmp/rvp_l1.$$ /tmp/rvp_l2.$$ | xargs; }
want "two together below it both run"          "$(pair 100)" "0 0"
two="$(pair 200)"; echo "      two together above it: exit status $two"
want "two together above it: at least one is killed, nothing else happens" "$([[ "$two" == "0 137" || "$two" == "137 137" ]] && echo yes || echo "$two")" yes
hold='import sys,time; b=bytearray(int(sys.argv[1])<<20); open(sys.argv[2],"w").close(); time.sleep(4)'
rm -f /tmp/rvp_up.$$; ( run python3 -c "$hold" 60 /tmp/rvp_up.$$ > /tmp/rvp_l1.$$ ) & for _ in $(seq 100); do [[ -e /tmp/rvp_up.$$ ]] && break; sleep 0.05; done
large="$(run python3 -c "$eat" 400 0)"; wait
want "a small one beside a large one goes on"  "$(cat /tmp/rvp_l1.$$) $large" "0 137"
else echo "NOT RUN: seven checks of the ceiling, this machine has no systemd user manager"; fi
want "a process outside is not affected"       "$(python3 -c "$eat" 400 0; echo $?)" 0
want "off means off"                           "$(RVP_MEM_TOTAL=off run python3 -c "$eat" 400 0)" 0
want "nothing happens on a hosted runner"      "$(CI=true run python3 -c "$eat" 400 0)" 0
want "without a user manager the command runs" "$(XDG_RUNTIME_DIR=/nonexistent DBUS_SESSION_BUS_ADDRESS=unix:path=/nonexistent run true)" 0
# scripts/faults.py: runs that were killed do not count as a fault that was found.
judge() { echo "$1" > /tmp/rvp_l1.$$; (cd "$(dirname "$L")" && . ./paths.sh && export RVP_REPO RVP_WORK && python3 -B -c 'import faults, sys; print(faults.judged(0, "     log: " + sys.argv[1] + "\n", "")[0])' /tmp/rvp_l1.$$); }
want "a killed simulation finds no fault"      "$(judge "")" False
want "a reported mismatch does"                "$(judge "LOCKSTEP MISMATCH")" True
rm -f /tmp/rvp_l1.$$ /tmp/rvp_l2.$$ /tmp/rvp_up.$$
XDG_RUNTIME_DIR="${XDG_RUNTIME_DIR:-/run/user/$(id -u)}" systemctl --user stop rvptest.slice 2>/dev/null
exit $bad
