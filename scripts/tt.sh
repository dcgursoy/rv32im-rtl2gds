#!/usr/bin/env bash
# Runs a Tiny Tapeout project through the shuttle's own build steps on this machine, without a
# container runtime: harden, submission package, gate-level test, precheck (docs/tiny.md).
#
#   scripts/tt.sh [--save] [NAME DIR]     default: template, the unmodified project template
#
# The steps, their order and their options are those of the shuttle's build action
# (tt-gds-action, tag ttihp27a). Two things differ: LibreLane runs from its Nix flake at the
# action's version instead of from the container image of that version, and no picture and no
# data sheet are made. Work happens in a copy under $RVP_WORK/tt/NAME. Nothing is submitted.
# --save writes results/tiny/NAME.txt.
set -euo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
. "$HERE/env.sh"
SAVE=0; [[ "${1:-}" == "--save" ]] && { SAVE=1; shift; }
NAME="${1:-template}" DIR="${2:-$RVP_SRC/ttihp-verilog-template}"
TOOLS="$RVP_SRC/tt-support-tools" VENVS="$RVP_TOOLS/tt"
P="$RVP_WORK/tt/$NAME" LOG="$RVP_WORK/tt/$NAME.log.d"
export PDK_ROOT PDK="$TT_PDK"

PROF=/nix/var/nix/profiles/default/etc/profile.d/nix-daemon.sh
command -v nix-shell >/dev/null 2>&1 || . "$PROF"
NIX_BUILD_SHELL="$(command -v bash)"; export NIX_BUILD_SHELL

rm -rf "$P" "$LOG"; mkdir -p "$P" "$LOG"
cp -r "$DIR/." "$P/"; rm -rf "$P/.git"
# The template leaves three text fields of info.yaml empty, and the tools refuse a project
# without them. They go into the data sheet only.
if [[ "$NAME" == template ]]; then
  sed -i -E 's/^(  title: +)""/\1"Template"/; s/^(  author: +)""/\1"none"/; s/^(  description: +)""/\1"Unmodified project template"/' "$P/info.yaml"
fi
# The tools want a git repository (they record its commit) with their own checkout in tt/.
git -C "$P" init -q
git -C "$P" add -A
git -C "$P" -c user.name=local -c user.email=local@localhost commit -qm "Local build of $NAME"
git clone -q "$TOOLS" "$P/tt"
git -C "$P/tt" -c advice.detachedHead=false checkout -q "$TT_TOOLS_COMMIT"

step() { # NAME CMD...: runs a step, keeps its log, stops at the first failure
  local name="$1" start=$SECONDS; shift
  if "$@" > "$LOG/$name.log" 2>&1; then
    printf '%-12s ok    %5d s\n' "$name" $((SECONDS - start)) | tee -a "$LOG/summary"
  else
    printf '%-12s FAIL  %5d s  %s\n' "$name" $((SECONDS - start)) "$LOG/$name.log" | tee -a "$LOG/summary"
    tail -n 20 "$LOG/$name.log" >&2; exit 1
  fi
}

# tt_tool.py runs from its own venv, LibreLane from the Python of the Nix shell: --no-venv
# takes every */venv/* directory out of PATH before it starts "python -m librelane". The Nix
# shell's PYTHONPATH must not reach tt_tool.py, so a small "python" in front of the shell's own
# puts it back for LibreLane.
in_tt() {
  local py="$RVP_WORK/tt/$NAME.python"
  mkdir -p "$py"
  nix-shell "$RVP_TOOLS/librelane-$TT_LIBRELANE_VERSION/shell.nix" --run "
    set -e
    printf '#!/bin/sh\nPYTHONPATH=\"%s\" exec %s \"\$@\"\n' \"\${PYTHONPATH:-}\" \"\$(command -v python3)\" > '$py/python'
    chmod +x '$py/python'
    unset PYTHONPATH
    export PATH='$VENVS/tools/venv/bin':'$py':\"\$PATH\"
    cd '$P' && $*"
}
tt() { in_tt "python ./tt/tt_tool.py --pdk $PDK $*"; }

gl_test() (
  # Like the gate-level test action: the netlist of the submission package, the shuttle's
  # cell models, the project's own cocotb test.
  cd "$P/test"
  cp ../tt_submission/*.v gate_level_netlist.v
  export PATH="$VENVS/test/venv/bin:$PATH"
  rm -f results.xml
  make "$@"
  python -m cocotb_tools.check_results results.xml
)

precheck() (
  cd "$P/tt/precheck"
  local gds; gds="$(ls "$P"/tt_submission/*.gds)"
  nix-shell default.nix --run "
    unset PYTHONPATH
    export PATH='$VENVS/precheck/venv/bin':\"\$PATH\"
    python precheck.py --gds '$gds' --tech '$PDK'"
)

step config    tt --create-user-config
step rtl-test  bash -c "cd '$P/test' && export PATH='$VENVS/test/venv/bin':\"\$PATH\" && make && python -m cocotb_tools.check_results results.xml"
step harden    tt --harden --no-docker --no-venv
step warnings  tt --print-warnings
step stats     tt --print-stats
step package   tt --create-tt-submission
step gl-test   gl_test GATES=yes
step precheck  precheck

if [[ $SAVE -eq 1 ]]; then
  mkdir -p "$RVP_REPO/results/tiny"
  {
    where="locally"; [ -z "${GITHUB_ACTIONS:-}" ] || where="on a hosted runner, by this script and not by the shuttle's action"
    echo "# Written by scripts/tt.sh. Tiny Tapeout build steps for project '$NAME', run $where."
    echo "# LibreLane $TT_LIBRELANE_VERSION (Nix), $PDK at ${PDK_IHP_COMMIT:0:12}, tt-support-tools ${TT_TOOLS_COMMIT:0:12}"
    [[ "$NAME" != template ]] || echo "# ttihp-verilog-template ${TT_TEMPLATE_COMMIT:0:12}, unmodified except for the empty text fields of info.yaml"
    cat "$LOG/summary"
    grep -h "TESTS=" "$LOG/rtl-test.log" "$LOG/gl-test.log" | sed 's/^[ *]*/# /; s/[ *]*$//' || true
  } > "$RVP_REPO/results/tiny/$NAME.txt"
fi
