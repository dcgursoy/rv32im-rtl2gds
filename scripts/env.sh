# Source this file to get the project's simulation tools on PATH:
#
#   . scripts/env.sh
#
# It adds the pinned Verilator, Icarus Verilog, RISC-V GCC, Spike, Sail and the Python venv.
# The formal tools and the place-and-route tools are deliberately NOT added here, because each
# brings its own Yosys, Verilator and Python that would shadow the pinned ones:
#
#   scripts/with-formal.sh    CMD...   runs CMD with the OSS CAD Suite first on PATH
#   scripts/with-librelane.sh CMD...   runs CMD inside the pinned LibreLane Nix shell

_rvp_here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
. "$_rvp_here/paths.sh"
. "$_rvp_here/versions.env"

# Always returns 0: this file is sourced by scripts that run with "set -e", and a tool that
# is not installed yet must not abort them.
_rvp_add() {
  if [ -d "$1" ]; then
    case ":$PATH:" in *":$1:"*) ;; *) PATH="$1:$PATH" ;; esac
  fi
  return 0
}

_rvp_add "$RVP_TOOLS/venv/bin"
_rvp_add "$RVP_TOOLS/sail-riscv-${SAIL_VERSION:-none}/bin"
_rvp_add "$RVP_TOOLS/spike-${SPIKE_COMMIT:0:10}/bin"
_rvp_add "$RVP_TOOLS/xpack-riscv-none-elf-gcc-${GCC_XPACK_VERSION:-none}/bin"
_rvp_add "$RVP_TOOLS/iverilog-$IVERILOG_VERSION/bin"
_rvp_add "$RVP_TOOLS/verilator-$VERILATOR_VERSION/bin"
export PATH

export RVP_SPIKE_PREFIX="$RVP_TOOLS/spike-${SPIKE_COMMIT:0:10}"
export RVP_OSSCAD="$RVP_TOOLS/oss-cad-suite-$OSSCAD_DATE"
export RVP_LIBRELANE="$RVP_TOOLS/librelane-$LIBRELANE_VERSION"
export RISCV_PREFIX="riscv-none-elf-"

unset -f _rvp_add
. "$_rvp_here/limit.sh"     # the memory of all jobs together
unset _rvp_here
