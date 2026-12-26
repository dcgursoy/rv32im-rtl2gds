#!/usr/bin/env bash
# Runs scripts/comb_paths.py with the pinned Yosys first on PATH. See there for the arguments.
set -euo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
. "$HERE/env.sh"
export RVP_REPO RVP_WORK
exec bash "$HERE/with-formal.sh" python3 "$HERE/comb_paths.py" "$@"
