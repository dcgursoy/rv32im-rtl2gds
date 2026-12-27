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
( run python3 -c "$eat" 200 2 > /tmp/rvp_l1.$$ ) & ( run python3 -c "$eat" 200 2 > /tmp/rvp_l2.$$ ) & wait
want "two together above it: one is killed"    "$(sort -n /tmp/rvp_l1.$$ /tmp/rvp_l2.$$ | xargs)" "0 137"
else echo "NOT RUN: five checks of the ceiling, this machine has no systemd user manager"; fi
want "a process outside is not affected"       "$(python3 -c "$eat" 400 0; echo $?)" 0
want "off means off"                           "$(RVP_MEM_TOTAL=off run python3 -c "$eat" 400 0)" 0
want "nothing happens on a hosted runner"      "$(CI=true run python3 -c "$eat" 400 0)" 0
want "without a user manager the command runs" "$(XDG_RUNTIME_DIR=/nonexistent DBUS_SESSION_BUS_ADDRESS=unix:path=/nonexistent run true)" 0
# scripts/faults.py: runs that were killed do not count as a fault that was found.
judge() { echo "$1" > /tmp/rvp_l1.$$; (cd "$(dirname "$L")" && . ./paths.sh && export RVP_REPO RVP_WORK && python3 -B -c 'import faults, sys; print(faults.judged(0, "     log: " + sys.argv[1] + "\n", "")[0])' /tmp/rvp_l1.$$); }
want "a killed simulation finds no fault"      "$(judge "")" False
want "a reported mismatch does"                "$(judge "LOCKSTEP MISMATCH")" True
rm -f /tmp/rvp_l1.$$ /tmp/rvp_l2.$$
XDG_RUNTIME_DIR="${XDG_RUNTIME_DIR:-/run/user/$(id -u)}" systemctl --user stop rvptest.slice 2>/dev/null
exit $bad
