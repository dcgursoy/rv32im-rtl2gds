#!/usr/bin/env bash
# Formal tool-chain check: run riscv-formal's own reference core (NERV, shipped in the
# riscv-formal repository) through the pinned Yosys, SBY and solvers, and count the results.
# Upstream CI reports every one of these checks passing at the pinned commit, so anything
# else here means the local tool chain differs. This says nothing about this project's core.
#
#   bash scripts/selftest/riscv_formal_smoke.sh
#
# Takes several minutes on eight cores. Writes results/env/riscv_formal_smoke.txt.
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
. "$HERE/../env.sh"

# The body runs inside main(), called on the last line together with exit, so that the whole
# file is parsed before anything runs and an edit during a run cannot change the running copy.
main() {
RF="$RVP_SRC/riscv-formal"
ROOT="$RVP_WORK/rf-smoke"
OUT="$RVP_REPO/results/env/riscv_formal_smoke.txt"
JOBS="${JOBS:-$(nproc)}"

# genchecks.py only works from <root>/cores/<core>/ with <root>/checks and <root>/insns
# beside it, so build that layout out of the tree with links to the pinned checkout.
rm -rf "$ROOT" && mkdir -p "$ROOT/cores" "$(dirname "$OUT")"
ln -s "$RF/checks" "$ROOT/checks"
ln -s "$RF/insns"  "$ROOT/insns"
cp -r "$RF/cores/nerv" "$ROOT/cores/nerv"
cd "$ROOT/cores/nerv"

start=$SECONDS
bash "$HERE/../with-formal.sh" python3 ../../checks/genchecks.py > genchecks.log 2>&1 \
  || { echo "genchecks failed, see $ROOT/cores/nerv/genchecks.log" >&2; return 1; }
# The generated makefile returns 0 even when a check fails (each .sby has "expect
# pass,fail"), so the verdict is taken from the marker files, never from make's exit code.
bash "$HERE/../with-formal.sh" make -C checks -j"$JOBS" -k > make.log 2>&1
elapsed=$((SECONDS - start))

total=$(find checks -maxdepth 1 -name '*.sby' | wc -l)
pass=$(find checks -mindepth 2 -maxdepth 2 -name PASS | wc -l)
failm=$(find checks -mindepth 2 -maxdepth 2 -name FAIL | wc -l)
other=$((total - pass - failm))

{
  echo "# riscv-formal reference core (NERV) on the pinned formal tools"
  echo "# riscv-formal commit: $(git -C "$RF" rev-parse HEAD)"
  echo "# yosys: $(bash "$HERE/../with-formal.sh" yosys -V)"
  echo "# date: $(date -u +%Y-%m-%dT%H:%M:%SZ), $JOBS jobs, ${elapsed} s"
  echo "checks generated : $total"
  echo "PASS             : $pass"
  echo "FAIL             : $failm"
  echo "no verdict       : $other"
  echo "# These are bounded checks of an upstream core, used here only to test the tools."
} | tee "$OUT"

[[ "$total" -gt 0 && "$pass" -eq "$total" ]]
}

main "$@"; exit $?
