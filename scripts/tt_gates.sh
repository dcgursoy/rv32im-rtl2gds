#!/usr/bin/env bash
# The netlist of a Tiny Tapeout layout against its RTL (docs/spec.md section 9.2). Usage:
#
#   scripts/tt_gates.sh [--save] [NAME]     NAME: a project that scripts/tt.sh has built, default rv32e
#
# Runs the project's cocotb test three times: on the RTL, on the final netlist without delays, and on
# the netlist with the delays of the layout (SDF, typical corner; Icarus makes no setup and hold
# checks). Every delay in the file has to find its place, every run has to pass by itself, and the chip's
# outputs in the middle of every clock cycle have to be the same in all three. --save writes results/tiny/NAME_gates.txt.
set -euo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
. "$HERE/env.sh"
SAVE=0; [[ "${1:-}" == "--save" ]] && { SAVE=1; shift; }
NAME="${1:-rv32e}"; P="$RVP_WORK/tt/$NAME"; G="$P/gates"
export PDK_ROOT PDK="$TT_PDK" PATH="$RVP_TOOLS/tt/test/venv/bin:$PATH"

rm -rf "$G"; mkdir -p "$G"
cp "$P"/test/*.{sv,v,py,hex} "$G/"; cp "$RVP_REPO/flow/tiny/test/Makefile" "$G/"
cp "$P"/tt_submission/*.v "$G/gate_level_netlist.v"
ln -s "$P/src" "$G/src"; cp "$P/info.yaml" "$G/"      # the Makefile looks for them in the parent directory
# The header gives voltage and temperature without a typical value, which the simulator reports as an
# error. It uses neither, so they are left out, and every error that is reported counts.
SDF="$G/layout.sdf"
grep -Ev '^ *\((VOLTAGE|PROCESS|TEMPERATURE) ' "$P"/runs/wokwi/final/sdf/nom_typ_*/*.sdf > "$SDF"

run() ( # NAME OPTION...
  local name="$1"; shift
  mkdir "$G/$name"; cd "$G/$name"; cp ../*.{sv,v,py,hex} ../Makefile .
  make "$@" PLUSARGS="+pins=$G/$name.pins" > "$G/$name.log" 2>&1 || true
  python -m cocotb_tools.check_results results.xml >> "$G/$name.log" 2>&1
)
status=0
run rtl & a=$!; run gates GATES=yes & b=$!; run sdf GATES=yes "SDF=$SDF" & c=$!
for p in $a $b $c; do wait $p || status=1; done

# The pins of a run: one line per clock cycle. A run without a record, or with a shorter one, is a failure.
pins() { [[ -f "$G/$1.pins" ]] && grep '^[01]' "$G/$1.pins" || true; }
report() {
  local n lines want
  want="$(pins rtl | wc -l)"
  echo "delays: $(grep -c '(INTERCONNECT ' "$SDF") of wires and $(grep -c '(IOPATH ' "$SDF") of cells in the file, $(grep -aoE 'SDF ERROR|Could not find' "$G/sdf.log" | wc -l) error messages from reading it"
  for n in rtl gates sdf; do
    lines="$(pins $n | wc -l)"
    echo "$n: $(grep -h 'TESTS=' "$G/$n.log" | sed 's/.*\(TESTS=[^*]*SKIP=[0-9]*\).*/\1/' | tail -n 1), $lines cycles, $(pins $n | grep -ci '[xz]' || true) with an undefined output"
    if [[ $lines -eq 0 ]]; then echo "$n: NO RECORD of the outputs"
    elif [[ $n != rtl ]]; then
      if [[ $lines -eq $want ]] && cmp -s <(pins rtl) <(pins $n); then echo "$n: the same outputs as the RTL in every cycle"
      else echo "$n: OUTPUTS DIFFER, first line: $(cmp <(pins rtl) <(pins $n) | sed 's/.*line //')"; fi
    fi
  done
}
OUT="$(report)"; echo "$OUT"
grep -q "DIFFER\|NO RECORD\|FAIL=[1-9]" <<< "$OUT" && status=1
grep -q "^delays: [1-9][0-9]* of wires and [1-9][0-9]* of cells in the file, 0 error" <<< "$OUT" || status=1
if [[ $SAVE -eq 1 ]]; then
  { echo "# Written by scripts/tt_gates.sh: the firmware test on the RTL, on the netlist of the layout of '$NAME',"
    echo "# and on that netlist with the delays of the layout (typical corner). Outputs sampled at the falling clock edge."
    echo "$OUT"; } > "$RVP_REPO/results/tiny/${NAME}_gates.txt"
fi
exit $status
