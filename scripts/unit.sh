#!/usr/bin/env bash
# Unit tests: builds and runs every block test in tb/unit under Verilator and Icarus Verilog.
#
#   scripts/unit.sh            all tests
#   scripts/unit.sh alu        only tests whose name starts with "alu"
#
# A test passes when its log has a "UNIT PASS" line and no failed assertion (Icarus prints a
# failed assertion and still exits with status 0). Lines "MODEL ERROR" of the memory models are
# judged by the testbench. Exit status is non-zero if any test fails.
#
# A test whose name starts with "limit_" shows a documented limitation of the design. It has to end
# with "UNIT FAIL" and the given complaint; if it does not, the document is wrong and the script fails.
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
. "$HERE/env.sh"
ulimit -v 6000000     # kB per process: a compiler that runs away must not take the machine down

RTL="$RVP_REPO/rtl"
TB="$RVP_REPO/tb/unit"
OUT="$RVP_WORK/unit"
JOBS="${JOBS:-4}"

# The bridge's test needs the pin rules and the two memory models.
BRIDGE="../tb/bridge_pin_props.sv ../tb/models/spi_flash_model.sv ../tb/models/spi_psram_model.sv"

# name | top module | parameter settings | sources besides the package and the testbench | complaint of a limit_ test
TESTS=(
  "alu|alu_tb||rvp_alu.sv"
  "decode_full|decode_tb|RV32E=0 EXT_M=1|rvp_decode.sv"
  "decode_i|decode_tb|RV32E=0 EXT_M=0|rvp_decode.sv"
  "decode_tiny|decode_tb|RV32E=1 EXT_M=0|rvp_decode.sv"
  "decode_em|decode_tb|RV32E=1 EXT_M=1|rvp_decode.sv"
  "regfile_full|regfile_tb|RV32E=0 RF_RESET=0|rvp_regfile.sv"
  "regfile_tiny|regfile_tb|RV32E=1 RF_RESET=1|rvp_regfile.sv"
  "regfile_e_norst|regfile_tb|RV32E=1 RF_RESET=0|rvp_regfile.sv"
  "regfile_rst|regfile_tb|RV32E=0 RF_RESET=1|rvp_regfile.sv"
  "fetch_d1|fetch_tb|FETCH_DEPTH=1|rvp_fetch.sv ../tb/bus_checker.sv"
  "fetch_d2|fetch_tb|FETCH_DEPTH=2|rvp_fetch.sv ../tb/bus_checker.sv"
  "fetch_d3|fetch_tb|FETCH_DEPTH=3|rvp_fetch.sv ../tb/bus_checker.sv"
  "muldiv_w8_s1|muldiv_tb|MD_WIDTH=8 MUL_STEP=1|rvp_muldiv.sv"
  "muldiv_w8_s2|muldiv_tb|MD_WIDTH=8 MUL_STEP=2|rvp_muldiv.sv"
  "muldiv_w8_s4|muldiv_tb|MD_WIDTH=8 MUL_STEP=4|rvp_muldiv.sv"
  "muldiv_w8_s8|muldiv_tb|MD_WIDTH=8 MUL_STEP=8|rvp_muldiv.sv"
  "muldiv_w16_s4|muldiv_tb|MD_WIDTH=16 MUL_STEP=4|rvp_muldiv.sv"
  "muldiv_w16_s8|muldiv_tb|MD_WIDTH=16 MUL_STEP=8|rvp_muldiv.sv"
  "muldiv_w32_s1|muldiv_tb|MD_WIDTH=32 MUL_STEP=1|rvp_muldiv.sv"
  "muldiv_w32_s2|muldiv_tb|MD_WIDTH=32 MUL_STEP=2|rvp_muldiv.sv"
  "muldiv_w32_s4|muldiv_tb|MD_WIDTH=32 MUL_STEP=4|rvp_muldiv.sv"
  "muldiv_w32_s8|muldiv_tb|MD_WIDTH=32 MUL_STEP=8|rvp_muldiv.sv"
  "muldiv_w32_s16|muldiv_tb|MD_WIDTH=32 MUL_STEP=16|rvp_muldiv.sv"
  "muldiv_w32_s32|muldiv_tb|MD_WIDTH=32 MUL_STEP=32|rvp_muldiv.sv"
  "timer|timer_tb||rvp_timer.sv"
  "models|models_tb||../tb/models/spi_flash_model.sv ../tb/models/spi_psram_model.sv"
  "bridge_quad|bridge_tb||rvp_qspi_bridge.sv $BRIDGE"
  "bridge_late|bridge_tb|LATE=1 DELAY_NS=22|rvp_qspi_bridge.sv $BRIDGE"
  "bridge_single|bridge_tb|QUAD=0 REQUESTS=1500|rvp_qspi_bridge.sv $BRIDGE"
  "bridge_found|bridge_tb|FLASH_START=3 RAM_START=2 RESETS=25|rvp_qspi_bridge.sv $BRIDGE"
  "limit_wrap|bridge_tb|FLASH_WRAP=1|rvp_qspi_bridge.sv $BRIDGE|: instruction [0-9a-f]*, expected "    # docs/bridge.md section 8
)

run_one() {  # run_one SIM SPEC
  local sim="$1" name top params srcs want dir files=() args=() p s
  IFS='|' read -r name top params srcs want <<<"$2"
  dir="$OUT/$sim/$name"
  rm -rf "$dir" && mkdir -p "$dir"
  files=("$RTL/rvp_pkg.sv")
  for s in $srcs; do files+=("$RTL/$s"); done
  files+=("$TB/$top.sv")
  if [[ $sim == verilator ]]; then
    for p in $params; do args+=("-G$p"); done
    [[ $top != models_tb ]] || args+=(-fno-reorder)       # minutes with eleven memories on their buses
    verilator --binary --timing --assert -DRVP_ASSERT -Wall -Wno-fatal -Werror-USERERROR \
      -O1 --top-module "$top" "${args[@]}" -Mdir "$dir/obj" -o sim "${files[@]}" \
      > "$dir/build.log" 2>&1 && cd "$dir" && obj/sim > "$dir/run.log" 2>&1
  else
    for p in $params; do args+=("-P$top.$p"); done
    iverilog -g2012 -DRVP_ASSERT -s "$top" "${args[@]}" -o "$dir/sim.vvp" "${files[@]}" \
      > "$dir/build.log" 2>&1 && cd "$dir" && vvp sim.vvp > "$dir/run.log" 2>&1
  fi
  if [[ $name == limit_* ]]; then
    if grep -q "^UNIT FAIL.*$want" "$dir/run.log" 2>/dev/null; then
      printf '%-10s %-18s LIMITATION SHOWN: %s\n' "$sim" "$name" "$(grep -m1 "^UNIT FAIL.*$want" "$dir/run.log" | cut -d' ' -f3-)"
    else
      printf '%-10s %-18s UNIT FAIL (see %s)\n' "$sim" "$name" "$dir"
    fi
  elif grep -q '^UNIT PASS' "$dir/run.log" 2>/dev/null &&
     ! grep -qE 'UNIT FAIL|^ERROR|%Error|Assertion failed' "$dir/run.log"; then
    printf '%-10s %-18s %s\n' "$sim" "$name" "$(grep -m1 '^UNIT PASS' "$dir/run.log")"
  else
    printf '%-10s %-18s UNIT FAIL (see %s)\n' "$sim" "$name" "$dir"
  fi
}

main() {
  local t sim res
  mkdir -p "$OUT"
  res="$OUT/summary.txt"; : > "$res"
  for t in "${TESTS[@]}"; do
    [[ -z "${1:-}" || "$t" == "$1"* ]] || continue
    for sim in verilator iverilog; do
      while (( $(jobs -rp | wc -l) >= JOBS )); do wait -n; done
      run_one "$sim" "$t" >> "$res" &
    done
  done
  wait
  sort "$res"
  if [[ ! -s "$res" ]] || grep -q 'UNIT FAIL' "$res"; then
    # On a hosted runner the logs are gone afterwards, so show the end of each.
    for t in $(sed -n 's/.*UNIT FAIL (see \(.*\))$/\1/p' "$res"); do
      echo "--- $t"; tail -qn 5 "$t/build.log" "$t/run.log" 2>/dev/null
    done
    echo "unit: FAILED" >&2; return 1
  fi
  echo "documented limitations shown: $(grep -c 'LIMITATION SHOWN' "$res") runs"
  echo "unit: $(grep -vc 'LIMITATION SHOWN' "$res") runs, all pass"
}
main "$@"; exit $?
