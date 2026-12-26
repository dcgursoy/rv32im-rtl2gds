#!/usr/bin/env bash
# Runs scripts/tt_signoff.py with the project's environment. See there for the arguments.
set -euo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
. "$HERE/env.sh"
export RVP_REPO RVP_WORK RVP_SRC RVP_TOOLS PDK_ROOT TT_PDK TT_LIBRELANE_VERSION
command -v nix-shell >/dev/null 2>&1 || . /nix/var/nix/profiles/default/etc/profile.d/nix-daemon.sh
NIX_BUILD_SHELL="$(command -v bash)"; export NIX_BUILD_SHELL
exec python3 "$HERE/tt_signoff.py" "$@"
