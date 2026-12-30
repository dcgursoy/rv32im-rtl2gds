#!/usr/bin/env bash
# Runs scripts/predictor.py with the project's tools on PATH. See there for the arguments.
set -euo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
. "$HERE/env.sh"
ulimit -v 6000000     # kB per process: a compiler that runs away must not take the machine down
export RVP_REPO RVP_WORK RVP_SRC
exec python3 "$HERE/predictor.py" "$@"
