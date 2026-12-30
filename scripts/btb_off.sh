#!/usr/bin/env bash
# With BTB_ENTRIES = 0 the core is the one from before the branch target buffer existed (docs/predictor.md section 7).
#
#   btb_off.sh [--save]
#
# Takes rtl/ of the commit BASE, whose layout, proofs and measurements are in results/, and proves with Yosys that the
# FULL macro and the TINY system of today with their default parameters are the same circuits. Nets are paired by name.
# For every pair a SAT solver shows that the two are the same function of registers, inputs and other pairs. Registers
# are among the pairs with what they are loaded with, so this is an induction over time: no depth limit,
# and nothing is assumed about the environment. As a check of the check, one comparison in a copy of today's core is
# changed, and the proof must fail. --save writes results/predictor/off.txt.
set -euo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
. "$HERE/env.sh"
BASE=1660fde
OUT="$RVP_WORK/btb_off"; rm -rf "$OUT"; mkdir -p "$OUT/old" "$OUT/new" "$OUT/bad"
git -C "$RVP_REPO" archive "$BASE" rtl | tar -x -C "$OUT/old" --strip-components=1
cp "$RVP_REPO"/rtl/*.sv "$OUT/new"; cp "$RVP_REPO"/rtl/*.sv "$OUT/bad"
new=$(PYTHONPATH="$HERE" RVP_REPO="$RVP_REPO" python3 -c 'import provenance; print(provenance.rtl_tree())')
old=$(git -C "$RVP_REPO" rev-parse --short=12 "$BASE:rtl")
grep -q "assign out_room = out_q < CW'(FETCH_DEPTH);" "$OUT/bad/rvp_fetch.sv"
sed -i "s/assign out_room = out_q < CW'(FETCH_DEPTH);/assign out_room = out_q <= CW'(FETCH_DEPTH);/" "$OUT/bad/rvp_fetch.sv"

CORE="rvp_pkg rvp_alu rvp_decode rvp_regfile rvp_fetch rvp_muldiv rvp_csr rvp_core rvp_timer rvp_rst_sync rvp_sync2"

prove() {  # prove DIR NAME TOP FILES [-chparam NAME VALUE]: compares it with old/
  local dir=$1 name=$1-$2 top=$3 files="$CORE $4" side; shift 4
  {
    for side in gold gate; do
      if [[ $side == gold ]]; then printf 'read_verilog -sv'; printf ' old/%s.sv' $files
      else printf 'read_verilog -sv'; printf " $dir/%s.sv" $files rvp_btb; fi
      # The kinds of the registers are written down before asynchronous resets become a multiplexer for the solver.
      cat <<EOF

hierarchy -check -top $top $*
proc; flatten; memory_map; opt_expr; opt_clean -purge
tee -o $name.$side select -count t:\$dff
tee -a $name.$side select -count t:\$adff
tee -a $name.$side select -count t:\$dffe t:\$adffe t:\$sdff t:\$dlatch t:\$adlatch t:\$aldff
async2sync
rename -top $side
design -stash $side
EOF
    done
    cat <<EOF
design -copy-from gold -as gold gold
design -copy-from gate -as gate gate
equiv_make gold gate equiv
hierarchy -top equiv
opt_expr; opt_clean
tee -o $name.count select -count t:\$equiv
equiv_simple -undef
tee -o $name.status equiv_status
equiv_status -assert
EOF
  } > "$OUT/$name.ys"
  (cd "$OUT" && bash "$HERE/with-formal.sh" yosys -q "$name.ys" > "$name.log" 2>&1 && cmp -s "$name.gold" "$name.gate")
}
TINY="rvp_qspi_bridge rvp_tiny_sys"
prove new full rvp_full_top rvp_full_top & a=$!
(prove new tiny1 rvp_tiny_sys "$TINY" -chparam FETCH_DEPTH 1 && prove new tiny2 rvp_tiny_sys "$TINY" -chparam FETCH_DEPTH 2) & b=$!
if prove bad tiny2 rvp_tiny_sys "$TINY" -chparam FETCH_DEPTH 2; then echo "btb_off: the changed core was not found" >&2; exit 1; fi
grep -q "ERROR: Found .* unproven" "$OUT/bad-tiny2.log" || { echo "btb_off: the check of the check stopped for another reason, see $OUT/bad-tiny2.log" >&2; exit 1; }
wait $a || { echo "btb_off: FULL is not proven, see $OUT/new-full.log" >&2; exit 1; }
wait $b || { echo "btb_off: TINY is not proven, see $OUT/new-tiny*.log" >&2; exit 1; }
count() { grep -o "[0-9]*" "$OUT/new-$1.count" | head -1; }
text="With BTB_ENTRIES = 0 the circuits are those of rtl/ $old (commit $BASE).
git tree of rtl/ now: $new
  rvp_full_top                  $(count full) pairs of nets, all proven equal
  rvp_tiny_sys, FETCH_DEPTH 1   $(count tiny1) pairs of nets, all proven equal
  rvp_tiny_sys, FETCH_DEPTH 2   $(count tiny2) pairs of nets, all proven equal
Yosys equiv_make and equiv_simple; no assumption about the environment and no depth limit; the numbers and kinds of registers are equal too.
Check of the check: with one comparison changed in a copy of rvp_fetch the proof fails."
echo "$text"
if [[ "${1:-}" == --save ]]; then mkdir -p "$RVP_REPO/results/predictor"; echo "$text" > "$RVP_REPO/results/predictor/off.txt"; fi
