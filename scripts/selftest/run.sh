#!/usr/bin/env bash
# Tool self-test: proves that the installed environment works end to end, not only that the
# binaries exist. Uses a small non-processor design (sv_subset.sv) and a 20-line program.
#
#   bash scripts/selftest/run.sh          run every step
#
# Writes results/env/selftest.txt and exits non-zero if any step fails.
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
. "$HERE/../env.sh"

# The body runs inside main(), called on the last line together with exit, so that the whole
# file is parsed before anything runs and an edit during a run cannot change the running copy.
main() {
WORK="$RVP_WORK/selftest"
OUT="$RVP_REPO/results/env/selftest.txt"
rm -rf "$WORK" && mkdir -p "$WORK" "$(dirname "$OUT")"
cp "$HERE"/sv_subset.sv "$HERE"/sv_subset_tb.sv "$HERE"/sv_subset.sby "$HERE"/hello.S "$HERE"/hello.ld "$HERE"/spike_step.cc "$WORK"/
cd "$WORK"

fail=0
rows=()
step() {  # step NAME COMMAND...   (output goes to NAME.log; a step passes on exit status 0)
  local name="$1"; shift
  if "$@" > "$name.log" 2>&1; then
    rows+=("$(printf '%-34s PASS' "$name")")
  else
    rows+=("$(printf '%-34s FAIL  (see %s)' "$name" "$WORK/$name.log")")
    fail=1
  fi
}
expect() {  # expect FILE PATTERN: succeed only if the pattern is in the file
  grep -q -- "$2" "$1"
}
formal() { bash "$HERE/../with-formal.sh" "$@"; }

# --- RTL tools on the SystemVerilog subset ------------------------------------------------------
# DECLFILENAME is switched off because this one file holds a package and two modules on
# purpose; the core RTL keeps one module per file and lints with that warning on.
step verilator-lint \
  verilator --lint-only -Wall -Wno-DECLFILENAME --top-module st_top sv_subset.sv

step verilator-build \
  verilator --binary --timing -Wall -Wno-fatal --top-module sv_subset_tb -Mdir vl_obj -o sv_subset_tb \
            sv_subset.sv sv_subset_tb.sv
step verilator-run  bash -c './vl_obj/sv_subset_tb > vl_run.txt 2>&1; grep -q "SELFTEST PASS" vl_run.txt'

step iverilog-build iverilog -g2012 -o sv_subset.vvp -s sv_subset_tb sv_subset.sv sv_subset_tb.sv
step iverilog-run   bash -c 'vvp sv_subset.vvp > iv_run.txt 2>&1; grep -q "SELFTEST PASS" iv_run.txt'

# Synthesis with the Yosys Verilog front end (the one riscv-formal and LibreLane use by default).
# The design must map to generic gates with flops only: no latches, no memories left over.
cat > synth.ys <<'EOF'
read_verilog -sv sv_subset.sv
synth -top st_top -flatten
select -assert-none t:$dlatch t:$_DLATCH_P_ t:$_DLATCH_N_
select -assert-none t:$mem t:$mem_v2
stat
EOF
step yosys-synth formal yosys -q -l yosys_synth.txt -s synth.ys
# The same script with the Yosys that LibreLane will synthesise with (a different build).
step yosys-synth-librelane bash "$HERE/../with-librelane.sh" "cd '$WORK' && yosys -q -l yosys_synth_ll.txt -s synth.ys"

# A real proof (k-induction), to check SBY, the solver and asynchronous-reset handling.
step sby-prove bash -c "bash '$HERE/../with-formal.sh' sby -f sv_subset.sby > sby.txt 2>&1; grep -q 'DONE (PASS' sby.txt"

# --- Compiler and reference models ------------------------------------------------------------
GCC="${RISCV_PREFIX}gcc"
step gcc-multilib-full bash -c "[ \"\$($GCC -march=rv32im_zicsr -mabi=ilp32 -print-multi-directory)\" = rv32im/ilp32 ]"
step gcc-multilib-tiny bash -c "[ \"\$($GCC -march=rv32e_zicsr -mabi=ilp32e -print-multi-directory)\" = rv32e/ilp32e ]"

CFLAGS_COMMON="-mcmodel=medany -nostdlib -nostartfiles -static -T hello.ld"
step gcc-build-full $GCC -march=rv32im_zicsr -mabi=ilp32  -DWITH_M $CFLAGS_COMMON -o hello_full.elf hello.S
step gcc-build-tiny $GCC -march=rv32e_zicsr  -mabi=ilp32e           $CFLAGS_COMMON -o hello_tiny.elf hello.S

SPIKE="$RVP_SPIKE_PREFIX/bin/spike"
step spike-run-full timeout 60 "$SPIKE" --isa=rv32im_zicsr_zifencei --priv=m -m0x80000000:0x100000 hello_full.elf
step spike-run-tiny timeout 60 "$SPIKE" --isa=rv32e_zicsr_zifencei  --priv=m -m0x80000000:0x100000 hello_tiny.elf

# Spike must be usable as a library: headers and pkg-config files are what the lockstep
# testbench will link against.
step spike-library bash -c "PKG_CONFIG_PATH='$RVP_SPIKE_PREFIX/lib/pkgconfig' pkg-config --cflags --libs riscv-riscv riscv-disasm riscv-fesvr && test -f '$RVP_SPIKE_PREFIX/include/riscv/processor.h'"

# Stepping Spike from our own code: one instruction per step, traps and injected interrupts
# taken in a step that retires nothing. Built against the pinned Spike install.
step spike-step-build bash -c "g++ -std=c++2a -O1 spike_step.cc \$(PKG_CONFIG_PATH='$RVP_SPIKE_PREFIX/lib/pkgconfig' pkg-config --cflags --libs riscv-riscv riscv-disasm riscv-fesvr) -I'$RVP_SPIKE_PREFIX/include/softfloat' -o spike_step"
step spike-step-full bash -c './spike_step rv32im_zicsr_zifencei > spike_step_full.txt 2>&1; grep -q "SPIKE STEPPING PASS" spike_step_full.txt'
step spike-step-tiny bash -c './spike_step rv32e_zicsr_zifencei > spike_step_tiny.txt 2>&1; grep -q "SPIKE STEPPING PASS" spike_step_tiny.txt'

step sail-run-full bash -c "timeout 60 ${SAIL_BINARY} --rv32 hello_full.elf > sail_run.txt 2>&1; grep -q -i 'SUCCESS' sail_run.txt"

# --- Place and route environment ---------------------------------------------------------------
step librelane-version bash -c "bash '$HERE/../with-librelane.sh' librelane --version | grep -q '$LIBRELANE_VERSION'"

{
  echo "# Tool self-test, scripts/selftest/run.sh"
  echo "# date: $(date -u +%Y-%m-%dT%H:%M:%SZ)"
  printf '%s\n' "${rows[@]}"
} | tee "$OUT"

[[ $fail -eq 0 ]] || { echo; echo "selftest: at least one step failed; logs are in $WORK" >&2; return 1; }
}

main "$@"; exit $?
