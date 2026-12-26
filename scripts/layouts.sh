#!/usr/bin/env bash
# Runs scripts/layouts.py with the project's environment. See there for the arguments.
set -euo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
. "$HERE/env.sh"
export RVP_REPO RVP_WORK RVP_SRC PDK_ROOT
exec python3 "$HERE/layouts.py" "$@"
