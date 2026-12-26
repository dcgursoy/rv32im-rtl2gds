#!/usr/bin/env bash
# Builds the self-test firmware of the TINY system (sw/tiny/selftest.S) into DIR: selftest.elf,
# selftest.hex (32-bit words from address 0) and selftest.args. Usage: scripts/tiny_fw.sh DIR
set -euo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
. "$HERE/env.sh"
OUT="$(cd "$1" && pwd)"
cd "$RVP_REPO"
"${RISCV_PREFIX}gcc" -march=rv32e_zicsr_zifencei -mabi=ilp32e -mcmodel=medany -mno-relax -nostdlib -nostartfiles \
  -static -Wl,--no-warn-rwx-segments -Wl,--build-id=none -T sw/common/tiny_sys.ld -Wl,--defsym=COPY_DATA=1 \
  -Wl,--defsym=tohost=0x03000000 sw/tiny/selftest.S -o "$OUT/selftest.elf"
python3 -I scripts/elf2hex.py "$OUT/selftest.elf" "$OUT/selftest.hex" --flat
