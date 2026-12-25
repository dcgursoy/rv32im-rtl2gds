#!/usr/bin/env bash
# Runs a command with the pinned OSS CAD Suite (Yosys, SBY, solvers) first on PATH.
#   scripts/with-formal.sh sby -f check.sby
set -euo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
. "$HERE/env.sh"
[[ -x "$RVP_OSSCAD/bin/sby" ]] || { echo "OSS CAD Suite not found at $RVP_OSSCAD (run scripts/setup.sh osscad)" >&2; exit 1; }
export PATH="$RVP_OSSCAD/bin:$PATH"
exec "$@"
