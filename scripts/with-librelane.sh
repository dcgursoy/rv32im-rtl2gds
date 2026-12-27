#!/usr/bin/env bash
# Runs a command line inside the pinned LibreLane Nix shell (OpenROAD, Yosys, Magic, Netgen,
# KLayout, ciel).
#   scripts/with-librelane.sh librelane --version
#   scripts/with-librelane.sh 'cd flow/full && librelane config.json'
set -euo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
. "$HERE/paths.sh"
. "$HERE/versions.env"
. "$HERE/limit.sh"
PROF=/nix/var/nix/profiles/default/etc/profile.d/nix-daemon.sh
if ! command -v nix-shell >/dev/null 2>&1 && [[ -e "$PROF" ]]; then
  # shellcheck disable=SC1090
  . "$PROF"
fi
command -v nix-shell >/dev/null 2>&1 || { echo "nix is not installed (run scripts/setup.sh nix)" >&2; exit 1; }
SHELL_NIX="$RVP_TOOLS/librelane-$LIBRELANE_VERSION/shell.nix"
[[ -e "$SHELL_NIX" ]] || { echo "LibreLane checkout not found (run scripts/setup.sh librelane)" >&2; exit 1; }
# Without this, nix-shell looks for <nixpkgs> to find a bash, fails (no channel is configured
# on purpose: everything comes from the pinned flake) and prints a long harmless error.
export NIX_BUILD_SHELL="${NIX_BUILD_SHELL:-$(command -v bash)}"
exec nix-shell "$SHELL_NIX" --run "$*"
