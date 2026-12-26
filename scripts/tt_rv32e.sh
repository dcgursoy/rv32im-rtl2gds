#!/usr/bin/env bash
# TINY from this repository to a checked layout (docs/tiny.md). Usage: scripts/tt_rv32e.sh [--save]
# Writes the Tiny Tapeout project, runs the shuttle's build steps on it, then the checks the shuttle
# does not make, then the netlist against the RTL. Nothing is submitted.
set -euo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
. "$HERE/env.sh"
bash "$HERE/tt_export.sh" "$RVP_WORK/tt-export/rv32e"
bash "$HERE/tt.sh" "$@" rv32e "$RVP_WORK/tt-export/rv32e"
bash "$HERE/tt_signoff.sh" "$@" rv32e
bash "$HERE/tt_gates.sh" "$@" rv32e
