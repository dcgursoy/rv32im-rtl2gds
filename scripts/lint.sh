#!/usr/bin/env bash
# Lint of the RTL (docs/spec.md section 7, rule 1), for every legal combination of the
# parameters that change the structure:
#   - Verilator --lint-only -Wall with no warning switched off, with and without the trace port;
#   - the same with RVP_ASSERT, where SYNCASYNCNET is off because assertion blocks read rst_ni;
#   - the parameter checks of section 2: an illegal value must stop elaboration;
#   - Icarus Verilog -Wall: no message except its note about wider sensitivity lists.
# Yosys reads the RTL in the formal and synthesis runs, which check its warnings themselves.
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
. "$HERE/env.sh"
ulimit -v 6000000     # kB per process: a compiler that runs away must not take the machine down
OUT="$RVP_WORK/lint"; rm -rf "$OUT"; mkdir -p "$OUT"
JOBS="${JOBS:-4}"

cd "$RVP_REPO/rtl"
SRC=(rvp_pkg.sv rvp_alu.sv rvp_decode.sv rvp_regfile.sv rvp_btb.sv rvp_fetch.sv rvp_muldiv.sv rvp_csr.sv
     rvp_rvfi.sv rvp_core.sv rvp_timer.sv rvp_rst_sync.sv rvp_sync2.sv rvp_full_top.sv)

lint_one() {  # lint_one NAME DEFINES... -- PARAMS...
  local name="$1"; shift
  if verilator --lint-only -Wall -Werror-USERERROR --top-module rvp_full_top "$@" "${SRC[@]}" \
       > "$OUT/$name.log" 2>&1 && ! grep -q '^%' "$OUT/$name.log"; then
    echo pass >> "$OUT/pass"
  else
    echo "$name" >> "$OUT/fail"
  fi
}

throttle() { while (( $(jobs -rp | wc -l) >= JOBS )); do wait -n; done; }

for d in 1 2 3; do for e in 0 1; do for r in 0 1; do for m in 0 1; do
  P=(-GFETCH_DEPTH=$d -GRV32E=$e -GRF_RESET=$r -GEXT_M=$m)
  for v in plain rvfi assert both; do
    case $v in
      plain)  D=();;
      rvfi)   D=(-DRVP_RVFI);;
      assert) D=(-DRVP_ASSERT -Wno-SYNCASYNCNET);;
      both)   D=(-DRVP_RVFI -DRVP_ASSERT -Wno-SYNCASYNCNET);;
    esac
    throttle; lint_one "d$d-e$e-r$r-m$m-$v" "${D[@]}" "${P[@]}" &
  done
done; done; done; done

# The branch target buffer, which exists with a FETCH_DEPTH of 3 only.
for b in 4 8 16 32 64; do for v in plain rvfi assert both; do
  case $v in
    plain)  D=();;
    rvfi)   D=(-DRVP_RVFI);;
    assert) D=(-DRVP_ASSERT -Wno-SYNCASYNCNET);;
    both)   D=(-DRVP_RVFI -DRVP_ASSERT -Wno-SYNCASYNCNET);;
  esac
  throttle; lint_one "btb$b-$v" "${D[@]}" -GBTB_ENTRIES=$b &
done; done

# Illegal parameter values. Each must be rejected with the message of the check itself.
reject() {  # reject NAME MESSAGE PARAM...
  local name="$1" msg="$2"; shift 2
  verilator --lint-only -Wno-fatal -Werror-USERERROR --top-module rvp_full_top "$@" "${SRC[@]}" > "$OUT/$name.log" 2>&1
  if [[ $? -ne 0 ]] && grep -q "$msg" "$OUT/$name.log"; then echo pass >> "$OUT/pass"; else echo "$name" >> "$OUT/fail"; fi
}
throttle; reject bad-depth0 "FETCH_DEPTH must be" -GEXT_M=0 -GFETCH_DEPTH=0 &
throttle; reject bad-depth4 "FETCH_DEPTH must be" -GEXT_M=0 -GFETCH_DEPTH=4 &
throttle; reject bad-btb-depth "needs a FETCH_DEPTH of 3" -GFETCH_DEPTH=2 -GBTB_ENTRIES=16 &
for b in 1 2 12 128; do throttle; reject bad-btb$b "ENTRIES must be" -GBTB_ENTRIES=$b & done
throttle; reject bad-resetpc "RESET_PC must have" -GEXT_M=0 "-GRESET_PC=32'h2" &
throttle; reject bad-timerbase "TIMER_BASE must have" "-GTIMER_BASE=32'h0200_0004" &
throttle; reject bad-rv32e "RV32E must be" -GRV32E=2 &
throttle; reject bad-extm "EXT_M must be" -GEXT_M=2 &
throttle; reject bad-rfreset "RF_RESET must be" -GRF_RESET=2 &
throttle; reject bad-mulstep "MUL_STEP must be" -GEXT_M=1 -GMUL_STEP=3 &

# The TINY system: core, serial-memory bridge, GPIO and decode.
SYS=("${SRC[@]/rvp_full_top.sv/}"); SYS=(${SYS[@]} rvp_qspi_bridge.sv rvp_tiny_sys.sv)
for d in 1 2; do for v in plain rvfi assert; do
  case $v in
    plain)  D=();;
    rvfi)   D=(-DRVP_RVFI);;
    assert) D=(-DRVP_RVFI -DRVP_ASSERT -Wno-SYNCASYNCNET);;
  esac
  throttle
  { if verilator --lint-only -Wall -Werror-USERERROR --top-module rvp_tiny_sys -GFETCH_DEPTH=$d "${D[@]}" "${SYS[@]}" \
         > "$OUT/tiny-d$d-$v.log" 2>&1 && ! grep -q '^%' "$OUT/tiny-d$d-$v.log"; then
      echo pass >> "$OUT/pass"; else echo "tiny-d$d-$v" >> "$OUT/fail"; fi; } &
done; done
throttle
{ if verilator --lint-only -Wno-fatal -Werror-USERERROR --top-module rvp_qspi_bridge -GSTARTUP_CYCLES=1 rvp_qspi_bridge.sv \
       > "$OUT/bad-startup.log" 2>&1 || ! grep -q "start-up wait must be" "$OUT/bad-startup.log"; then
    echo bad-startup >> "$OUT/fail"; else echo pass >> "$OUT/pass"; fi; } &

for d in 1 2 3; do
  throttle
  { iverilog -g2012 -Wall -DRVP_RVFI -DRVP_ASSERT -s rvp_full_top -Prvp_full_top.FETCH_DEPTH=$d \
      -o /dev/null "${SRC[@]}" > "$OUT/iverilog-d$d.log" 2>&1
    if [[ $? -eq 0 ]] && ! grep -v "constant selects in always_\* processes" "$OUT/iverilog-d$d.log" | grep -q .; then
      echo pass >> "$OUT/pass"; else echo "iverilog-d$d" >> "$OUT/fail"; fi; } &
done
wait
if [[ -s "$OUT/fail" ]]; then
  echo "lint: FAILED: $(tr '\n' ' ' < "$OUT/fail")(logs in $OUT)" >&2; exit 1
fi
echo "lint: $(wc -l < "$OUT/pass") runs, all clean"
