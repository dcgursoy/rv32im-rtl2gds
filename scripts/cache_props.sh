#!/usr/bin/env bash
# Runs scripts/cache_props.py with the pinned formal tools first on PATH. See there for the arguments.
set -euo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
. "$HERE/env.sh"
export RVP_REPO RVP_WORK RVP_SRC
exec bash "$HERE/with-formal.sh" python3 "$HERE/cache_props.py" "$@"
