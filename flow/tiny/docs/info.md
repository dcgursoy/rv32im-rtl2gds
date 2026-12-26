<!-- Data-sheet text of the Tiny Tapeout project. Written for scripts/tt_export.sh. -->

## How it works

A five-stage pipelined RISC-V core (RV32E, machine mode with traps, interrupts, `mcycle` and
`minstret`) runs a program in place from the flash of the QSPI Pmod and keeps its data in one of
the Pmod's two RAMs. A bridge serves instruction fetches and data accesses from the one serial
port, a data access first, and goes on with an open flash read when the next instruction follows
the last one. A timer (`mtime`, `mtimecmp`, `msip`) and eight GPIO outputs and inputs are memory
mapped.

| Region | Addresses |
|---|---|
| Flash (code, constants) | `0x0000_0000` to `0x00FF_FFFF`, reset address 0 |
| RAM A | `0x0100_0000` to `0x017F_FFFF` |
| Timer | `0x0200_0000` (`msip`), `0x0200_4000` (`mtimecmp`), `0x0200_BFF8` (`mtime`) |
| GPIO | `0x0300_0000` outputs, `0x0300_0004` inputs |

Any other address, a write to the flash and an instruction outside the flash take an access-fault
exception. `ui_in[6]` is also the external interrupt, level sensitive. `ui_in[7]` is read once at
start-up: high selects a read sample point one clock period later, for boards with a long round
trip.

After reset the chip waits 150 us, resets both RAMs, reads the flash's quad-enable bit and uses
quad reads if it is set, single-bit reads if not. An instruction then costs about 17 clock cycles in
straight-line code and about 58 after a jump; a load or store about 100 to 120.

The clock must be between 7.2 MHz (the RAM's limit on its chip-select time) and the frequency
in the project information.

## How to test

Put the QSPI Pmod on the bidirectional pins and program the flash while the chip is in reset: all
eight pins are released then. The chip does not reset the flash. If another project may have left it in QPI mode,
in continuous dual read, in power-down or with burst wrap on (`77h`), cycle the power of the
board before the chip leaves reset. Otherwise the core can execute wrong words.

The self-test firmware (`test/selftest.hex`, source in the core's
repository) checks memory accesses of every kind, the error responses, both interrupts, calls
with a stack in the RAM and a sort. It shows on `uo_out`:

| Output | Meaning |
|---|---|
| `ui_in[5:0]` | the inputs, copied once |
| `0x2A` | raise `ui_in[6]` and hold it |
| `0x40` | the interrupt was taken: lower `ui_in[6]` |
| `0xA5` | all checks passed |
| `0xC0` + n | check n failed |

## External hardware

The QSPI Pmod (16 MB flash, two 8 MB RAMs) on `uio[7:0]`.
