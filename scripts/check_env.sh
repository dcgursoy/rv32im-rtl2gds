#!/usr/bin/env bash
# Prints the version of every tool the project uses, compares each with its pin in
# versions.env, and writes the table to results/env/tool_versions.txt.
# Exit status is non-zero if a tool is missing or reports an unexpected version.
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
. "$HERE/env.sh"

OUT="$RVP_REPO/results/env/tool_versions.txt"
mkdir -p "$(dirname "$OUT")"
fail=0
rows=()

# row NAME EXPECTED-SUBSTRING COMMAND...   (first line of the command's output is recorded)
row() {
  local name="$1" want="$2"; shift 2
  local got status
  got="$("$@" 2>&1 | head -n1 | tr -d '\r')" || true
  if [[ -z "$got" ]]; then
    status="MISSING"; fail=1
  elif [[ -n "$want" && "$got" != *"$want"* ]]; then
    status="MISMATCH (want $want)"; fail=1
  else
    status="ok"
  fi
  rows+=("$(printf '%-22s %-28s %s' "$name" "$status" "$got")")
}

in_ll()     { bash "$HERE/with-librelane.sh" "$*"; }
in_formal() { bash "$HERE/with-formal.sh" "$@"; }

# --- simulation and software (native, from scripts/env.sh) -----------------------------------
row verilator        "$VERILATOR_VERSION"        verilator --version
row iverilog         "$IVERILOG_VERSION"         iverilog -V
row riscv-gcc        "${GCC_VERSION:-}"          "${RISCV_PREFIX}gcc" --version
row riscv-binutils   ""                          "${RISCV_PREFIX}as" --version
row spike            ""                          bash -c 'test -x "$RVP_SPIKE_PREFIX/bin/spike" && echo "spike at commit '"${SPIKE_COMMIT:-unset}"'"'
row sail             "${SAIL_VERSION:-}"         "${SAIL_BINARY:-sail_riscv_sim}" --version
row python-venv      ""                          "$RVP_TOOLS/venv/bin/python" --version
row gcc-host         ""                          gcc --version
row make             ""                          make --version

# --- formal (OSS CAD Suite) -------------------------------------------------------------------
row yosys-formal     ""                          in_formal yosys -V
row sby              ""                          in_formal sby --version
row boolector        ""                          in_formal boolector --version
row bitwuzla         ""                          in_formal bitwuzla --version
row yices            ""                          in_formal yices --version
row z3               ""                          in_formal z3 --version

# --- place and route (LibreLane Nix shell) ----------------------------------------------------
row librelane        "$LIBRELANE_VERSION"        in_ll librelane --version
row openroad         ""                          in_ll openroad -version
row yosys-synth      ""                          in_ll yosys -V
row magic            ""                          in_ll magic --version
row netgen           ""                          in_ll 'netgen -batch quit 2>&1 | grep -m1 -i netgen'
row klayout          ""                          in_ll klayout -v
row ciel             ""                          in_ll ciel --version
# ciel points <PDK_ROOT>/<variant> at the enabled build; the link target contains its commit.
row pdk-sky130A        "$PDK_SKY130_COMMIT"      readlink "$PDK_ROOT/sky130A"
row pdk-ihp-sg13cmos5l "$PDK_IHP_COMMIT"         readlink "$PDK_ROOT/ihp-sg13cmos5l"

# --- pinned sources ---------------------------------------------------------------------------
src() { # NAME DIR COMMIT
  row "$1" "$3" git -C "$RVP_SRC/$2" rev-parse HEAD
}
src riscv-formal     riscv-formal     "$RISCV_FORMAL_COMMIT"
src riscv-arch-test  riscv-arch-test  "${ARCH_TEST_COMMIT:-unset}"
src arch-test-act3   riscv-arch-test-act3 "${ARCH_TEST_ACT3_COMMIT:-unset}"
src riscv-tests      riscv-tests      "${RISCV_TESTS_COMMIT:-unset}"
src riscv-test-env   riscv-tests/env  "${RISCV_TEST_ENV_COMMIT:-unset}"
src coremark         coremark         "${COREMARK_COMMIT:-unset}"
# Dhrystone is not a git checkout: it is extracted from the netlib archive, checked by hash.
row dhrystone-archive "${DHRYSTONE_SHA256:-unset}" bash -c 'sha256sum "$RVP_TOOLS/dl/dhry-c.shar" | cut -d" " -f1'
row dhrystone-files   "3"                         bash -c 'ls "$RVP_SRC/dhrystone"/dhry.h "$RVP_SRC/dhrystone"/dhry_1.c "$RVP_SRC/dhrystone"/dhry_2.c 2>/dev/null | wc -l'
row act-python        ""                          bash -c 'cd "$RVP_SRC/riscv-arch-test" && "$RVP_TOOLS/venv/bin/uv" run --frozen python --version'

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
