#!/usr/bin/env bash
# Writes the Tiny Tapeout project of TINY (docs/tiny.md): the shuttle's file layout, filled from
# this repository. Nothing is submitted. Usage:
#
#   scripts/tt_export.sh [--tiles WxH] [--depth 1|2] [--clock MHZ] [--density PCT] DIR
#
# DIR is replaced. Run it through the shuttle's steps with  scripts/tt.sh rv32e DIR.
set -euo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
. "$HERE/env.sh"
TILES=6x2 DEPTH=2 CLOCK=25 DENSITY=60
while [[ "${1:-}" == --* ]]; do
  case "$1" in
    --tiles) TILES="$2" ;; --depth) DEPTH="$2" ;; --clock) CLOCK="$2" ;; --density) DENSITY="$2" ;;
    *) echo "tt_export.sh: unknown option $1" >&2; exit 2 ;;
  esac
  shift 2
done
OUT="${1:?usage: scripts/tt_export.sh [options] DIR}"
HZ="$(python3 -c "print(round(float('$CLOCK') * 1e6))")"
PERIOD="$(python3 -c "print(round(1000 / float('$CLOCK'), 3))")"

rm -rf "$OUT"; mkdir -p "$OUT/src" "$OUT/test" "$OUT/docs"
cd "$RVP_REPO"

# --- Sources: the RTL of TINY and the wrapper
RTL=(rvp_pkg rvp_alu rvp_regfile rvp_decode rvp_btb rvp_fetch rvp_csr rvp_core rvp_rst_sync rvp_sync2 rvp_timer
     rvp_qspi_bridge rvp_tiny_sys)
SOURCES=""
for m in "${RTL[@]}"; do
  cp "rtl/$m.sv" "$OUT/src/"
  SOURCES+="    - \"$m.sv\"\n"
done
cp flow/tiny/src/project.v flow/tiny/src/*.sdc "$OUT/src/"
sed -i "s/@DEPTH@/$DEPTH/; s/@CLOCK_HZ@/$HZ/" "$OUT/src/project.v"
SOURCES+="    - \"project.v\""
sed "s/@DENSITY@/$DENSITY/; s/@PERIOD@/$PERIOD/" flow/tiny/src/config.json > "$OUT/src/config.json"
sed "s/@CLOCK_HZ@/$HZ/; s/@TILES@/$TILES/; s/@SOURCES@/$SOURCES/" flow/tiny/info.yaml > "$OUT/info.yaml"
cp flow/tiny/docs/* "$OUT/docs/"
cp LICENSE "$OUT/"

# --- Test: the board with the memory models, and the firmware
cp flow/tiny/test/* tb/models/spi_flash_model.sv tb/models/spi_psram_model.sv "$OUT/test/"
bash "$HERE/tiny_fw.sh" "$OUT/test"
! grep -rn "@[A-Z_]*@" "$OUT/src" "$OUT/info.yaml" || { echo "tt_export.sh: a placeholder is left" >&2; exit 1; }
echo "tt_export.sh: $OUT ($TILES tiles, FETCH_DEPTH $DEPTH, $CLOCK MHz, density $DENSITY %)"
