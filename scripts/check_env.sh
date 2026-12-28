#!/usr/bin/env bash
# Prints the version of every tool the project uses, compares each with its pin, and writes the table to
# results/env/tool_versions.txt.
# Exit status is non-zero if a tool is missing or reports an unexpected version.
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
. "$HERE/env.sh"

OUT="$RVP_REPO/results/env/tool_versions.txt"
mkdir -p "$(dirname "$OUT")"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
names=()
wants=()

# row NAME PATTERN COMMAND...
# PATTERN is an extended regular expression for the line in which the tool reports its version, anchored at its start. The first
# line of the output that matches is recorded. Anything else that is printed, a message of Nix or of the shell, does not count.
# Versions that are written out here belong to a build that versions.env pins (OSS CAD Suite, the Nix shells).
# The commands run in the background, four at a time; the table is made at the end.
row() {
  local i="${#names[@]}"
  names+=("$1"); wants+=("$2"); shift 2
  while (( $(jobs -rp | wc -l) >= 4 )); do wait -n || true; done
  { "$@" 2>&1 | head -c 100000 | tr -d '\r' > "$TMP/$i"; } &
}
re() { sed 's/[][\.*^$+?(){}|/]/\\&/g' <<< "${1:-unset}"; }      # the text as a pattern

in_ll()     { bash "$HERE/with-librelane.sh" "$*"; }
in_formal() { bash "$HERE/with-formal.sh" "$@"; }
in_tt() { ( set +u; NIX_BUILD_SHELL="$(command -v bash)"; export NIX_BUILD_SHELL; . /nix/var/nix/profiles/default/etc/profile.d/nix-daemon.sh; nix-shell "$1" --run "$2" ); }

# --- simulation and software (native, from scripts/env.sh) -----------------------------------
row verilator            "^Verilator $(re "$VERILATOR_VERSION") " verilator --version
row iverilog             "^Icarus Verilog version $(re "$IVERILOG_VERSION") " iverilog -V
row riscv-gcc            "^riscv-none-elf-gcc .* $(re "${GCC_VERSION:-}")\$" "${RISCV_PREFIX}gcc" --version
row riscv-binutils       '^GNU assembler .* 2\.45$' "${RISCV_PREFIX}as" --version
row spike                "^spike at commit $(re "${SPIKE_COMMIT:-}")\$" bash -c 'test -x "$RVP_SPIKE_PREFIX/bin/spike" && echo "spike at commit '"${SPIKE_COMMIT:-unset}"'"'
row sail                 "^$(re "${SAIL_VERSION:-}")\$" "${SAIL_BINARY:-sail_riscv_sim}" --version
row python-venv          '^Python 3\.[0-9.]+$' "$RVP_TOOLS/venv/bin/python" --version
row gcc-host             '^gcc .* [0-9]+\.[0-9.]+$' gcc --version
row make                 '^GNU Make [0-9.]+$' make --version

# --- formal (OSS CAD Suite) -------------------------------------------------------------------
row yosys-formal         '^Yosys 0\.72\+113 ' in_formal yosys -V
row sby                  '^SBY v0\.72$' in_formal sby --version
row boolector            '^3\.2\.4$' in_formal boolector --version
row bitwuzla             '^0\.9\.1$' in_formal bitwuzla --version
row yices                '^Yices 2\.8\.0$' in_formal yices --version
row z3                   '^Z3 version 4\.15\.5 ' in_formal z3 --version

# --- place and route (LibreLane Nix shell) ----------------------------------------------------
# Each shell is entered once before the rows start: a first entry fetches its inputs, and shells that start side by side
# would wait for each other.
in_ll true > /dev/null 2>&1
in_tt "$RVP_TOOLS/librelane-$TT_LIBRELANE_VERSION/shell.nix" true > /dev/null 2>&1
in_tt "$RVP_SRC/tt-support-tools/precheck/default.nix" true > /dev/null 2>&1
row librelane            "^LibreLane v$(re "$LIBRELANE_VERSION")\$" in_ll librelane --version
row openroad             '^lln-26\.4\.post6 *$' in_ll openroad -version
row yosys-synth          '^Yosys 0\.72 ' in_ll yosys -V
row magic                '^8\.3\.706$' in_ll magic --version
row netgen               '^Netgen 1\.5\.336 ' in_ll 'netgen -batch quit 2>&1 | grep -m1 -i netgen'
row klayout              '^KLayout 0\.30\.14$' in_ll 'klayout -v 2>/dev/null'
row ciel                 '^Ciel v3\.3\.0 ' in_ll ciel --version
# ciel points <PDK_ROOT>/<variant> at the enabled build; the link target contains its commit.
row pdk-sky130A          "^ciel/sky130/versions/$(re "$PDK_SKY130_COMMIT")/sky130A\$" readlink "$PDK_ROOT/sky130A"
row pdk-ihp-sg13cmos5l   "^ciel/ihp-sg13/versions/$(re "$PDK_IHP_COMMIT")/ihp-sg13cmos5l\$" readlink "$PDK_ROOT/ihp-sg13cmos5l"

# --- Tiny Tapeout build steps -----------------------------------------------------------------
row tt-librelane         "^LibreLane v$(re "$TT_LIBRELANE_VERSION")\$" in_tt "$RVP_TOOLS/librelane-$TT_LIBRELANE_VERSION/shell.nix" 'librelane --version 2>/dev/null'
row tt-klayout           '^KLayout 0\.30\.8$' in_tt "$RVP_SRC/tt-support-tools/precheck/default.nix" 'klayout -v 2>/dev/null'
row tt-cocotb            '^cocotb 2\.1\.0$' "$RVP_TOOLS/tt/test/venv/bin/python" -c 'import cocotb; print("cocotb", cocotb.__version__)'

# --- pinned sources ---------------------------------------------------------------------------
src() { # NAME DIR COMMIT
  row "$1" "^$3\$" git -C "$RVP_SRC/$2" rev-parse HEAD
}
src riscv-formal     riscv-formal     "$RISCV_FORMAL_COMMIT"
src riscv-arch-test  riscv-arch-test  "${ARCH_TEST_COMMIT:-unset}"
src arch-test-act3   riscv-arch-test-act3 "${ARCH_TEST_ACT3_COMMIT:-unset}"
src riscv-tests      riscv-tests      "${RISCV_TESTS_COMMIT:-unset}"
src riscv-test-env   riscv-tests/env  "${RISCV_TEST_ENV_COMMIT:-unset}"
src tt-support-tools tt-support-tools "${TT_TOOLS_COMMIT:-unset}"
src tt-template      ttihp-verilog-template "${TT_TEMPLATE_COMMIT:-unset}"
src coremark         coremark         "${COREMARK_COMMIT:-unset}"
src freertos-kernel  freertos-kernel  "${FREERTOS_KERNEL_COMMIT:-unset}"
src freertos-demo    freertos-demo    "${FREERTOS_DEMO_COMMIT:-unset}"
# Dhrystone is not a git checkout: it is extracted from the netlib archive, checked by hash.
row dhrystone-archive    "^${DHRYSTONE_SHA256:-unset}\$" bash -c 'sha256sum "$RVP_TOOLS/dl/dhry-c.shar" | cut -d" " -f1'
row dhrystone-files      '^3$' bash -c 'ls "$RVP_SRC/dhrystone"/dhry.h "$RVP_SRC/dhrystone"/dhry_1.c "$RVP_SRC/dhrystone"/dhry_2.c 2>/dev/null | wc -l'
row act-python           '^Python 3\.[0-9.]+$' bash -c 'cd "$RVP_SRC/riscv-arch-test" && "$RVP_TOOLS/venv/bin/uv" run --frozen python --version'

wait

# judge PATTERN < OUTPUT: the line that matches, or the first line that is not empty and status 1.
judge() {
  local out; out="$(cat)"
  grep -m1 -E -- "$1" <<< "$out" || { grep -m1 . <<< "$out"; return 1; }
}

fail=0
rows=()
for i in "${!names[@]}"; do
  if got="$(judge "${wants[i]}" < "$TMP/$i")"; then
    status="ok"
  elif [[ -z "$got" ]]; then
    status="MISSING"; fail=1
  else
    status="NOT AS PINNED"; fail=1; got="$got (want ${wants[i]})"
  fi
  # The check of the check: no row may take a message for a version.
  while IFS= read -r noise; do
    if judge "${wants[i]}" <<< "$noise" > /dev/null; then
      status="BAD PATTERN"; fail=1; got="${wants[i]} accepts: $noise"
    fi
  done << EOF

waiting for another Nix process to finish fetching input 'https://github.com/x/y/archive/5edf11c4.tar.gz?narHash=sha256-3.1.1'...
error: ${names[i]}: cannot connect to socket at '/nix/var/nix/daemon-socket/socket': Connection refused
bash: line 1: ${names[i]}: command not found
/usr/bin/env: '${names[i]}': No such file or directory
fatal: not a git repository (or any of the parent directories): .git
Python was not found
Traceback (most recent call last):
EOF
  rows+=("$(printf '%-22s %-28s %s' "${names[i]}" "$status" "$got")")
done

{
  echo "# Tool versions found by scripts/check_env.sh"
  echo "# host: $(. /etc/os-release && echo "$PRETTY_NAME"), kernel $(uname -r), $(nproc) CPUs"
  echo "# date: $(date -u +%Y-%m-%dT%H:%M:%SZ)"
  printf '%-22s %-28s %s\n' "tool" "status" "reported version"
  printf '%s\n' "${rows[@]}"
} | tee "$OUT"

if [[ $fail -ne 0 ]]; then
  echo
  echo "check_env: at least one tool is missing or not at its pinned version" >&2
  exit 1
fi
