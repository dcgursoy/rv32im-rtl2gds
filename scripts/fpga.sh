#!/usr/bin/env bash
# Runs scripts/fpga.py with the project's tools on PATH. See there for the arguments.
set -euo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
. "$HERE/env.sh"
export RVP_REPO RVP_WORK RVP_SRC
exec python3 "$HERE/fpga.py" "$@"
