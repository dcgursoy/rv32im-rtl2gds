# Serial memory models: sources, choices, answers

The models were written from the data sheets below, before and without a look at the controller
they are meant to test (`rtl/rvp_qspi_bridge.sv`) or at the section of the specification about it.

## Data sheets

| Tag | Document | Revision, date | From |
|---|---|---|---|
| M | Winbond W25Q128JV (ordering variants IQ, IN, JQ) | Revision M, December 24, 2024 | Digi-Key (mm.digikey.com) |
| D | Winbond W25Q128JV-DTR (ordering variants IM, JM) | Revision D, February 4, 2025 | winbond.com |
| R | AP Memory APS6404L-3SQR, "APM SPI 3V PSRAM Datasheet" | Rev. 2.7, January 5, 2024 | apmemory.com |

The board is the QSPI Pmod (github.com/mole99/qspi-pmod): one flash, two RAMs, shared SCK and
data lines. Its README does not state the ordering variants or the supply. The defaults assume
the IQ flash, the standard-grade RAM and 3.3 V.

## Use

- Load a program with `$readmemh("x.hex", dut.mem)`, `dut.poke(addr, byte)` or
  `dut.load_bin("x.bin", base)`. `dut.peek(addr)` reads back. In Icarus `mem` is an array of
  the first `MEM_BYTES` (default 1 MiB). Higher addresses need `poke` or `load_bin` and use a
  pool of `POOL_PAGES` 4 KiB pages. In Verilator `mem` is an associative array over the whole
  range. `BYTES` may be smaller than the part; the address then wraps at that size.
- Read `dut.errors` at the end. `dut.err_by[n]` counts per class (the `E_` constants).
  `dut.warnings` counts recommendations that were not followed and unclear cases. Up to
  `MAX_PRINT` (100) errors and `MAX_WARN` (5) warnings are printed, with separate counters.
- Start states: parameter `START_STATE`, plusargs `+flash_start=<n>` and `+psram_start=<n>`
  (they reach every instance), or `dut.set_state(n, wrap)` while the chip select is high.
  Flash: 0 power-up, 1 SPI ready, 2 QPI, 3 continuous read after EBh, 4 the same in QPI mode,
  5 power-down, 6 continuous read after BBh. RAM: 0 power-up, 1 SPI ready, 2 QPI ready.
- `dut.recovery = 1` while the controller runs a start-up sequence without knowing the mode
  of the part. Frames without effect are then counted in `ignored_frames` instead of reported.
- `dut.exec_overlong = 1` executes a one-byte command that is followed by extra clocks.
- Verilator: use `-fno-reorder`. Without it that pass took 4.3 s instead of 0.75 s for one
  flash and two RAMs, and more than 45 s for eleven instances.

## Flash: modelled behaviour

| Behaviour | Source |
|---|---|
| Clock modes 0 and 3; input on the rising, output on the falling edge | M, D 6.1 |
| 03h, 0Bh, 3Bh, 6Bh, BBh, EBh: lines, dummy clocks, address counts up | M 8.2.6 to 8.2.11; D 8.2.6, 8.2.7, 8.2.9 to 8.2.11, 8.2.13 |
| 03h limited to 50 MHz, the others to 133 MHz (3.0 to 3.6 V) | M, D 9.6 |
| Quad commands need QE = 1 | M 7.1.4, 8.2.9, 8.2.11; D 6.1.3 |
| 77h: 8/16/32/64-byte wrap for EBh in SPI mode | M 8.2.12, D 8.2.15 |
| M7-M0: Fxh on the IQ part, anything else is reported | M 8.2.10, 8.2.11, table 8.1.3 |
| M5-4 = 10 on the IM part: next frame starts with the address | D 8.2.11, 8.2.13 |
| 38h, FFh, QPI command set, two clocks per byte | D 6.1.4, 8.1.4, 8.2.38, 8.2.39 |
| C0h: 2/4/6/8 dummy clocks at 50/80/104/133 MHz, wrap length of 0Ch | D 8.2.35, 8.2.36 |
| Status registers, volatile and non-volatile write, WEL, BUSY for tW | M 7.1, 8.2.1 to 8.2.5; D same sections |
| Status write ignored unless it ends on a byte boundary | M, D 8.2.5 |
| /WP blocks status writes when SRP = 1 and QE = 0 | M, D 7.1 |
| /HOLD and /RESET on IO3 when QE = 0 | D 6.1.6, 6.1.7 |
| 9Fh: EF 40 18 (IQ), EF 70 18 (IM); ABh: 17 | M, D 8.1.1 |
| B9h, ABh, only ABh is recognised in power-down | M 8.2.21, 8.2.22; D 8.2.24, 8.2.25 |
| 66h then 99h: back to power-on state, tRST 30 us | M 6.4 and the 66h/99h section (page 59, no number); D 8.2.45 |
| tVSL 20 us before the first access, tPUW 5 ms before the first write | M, D 9.3 |
| All set-up, hold, chip-select and output times | M, D 9.6 |

Not modelled, and reported as such when used: program, erase, suspend, block locks, security
registers, SFDP, unique ID, 90h/92h/94h, DTR reads.

## Flash: what the sheets leave open

| Question | Choice |
|---|---|
| Frame that ends inside the instruction byte | No effect. Cancels a preceding 66h. Error. |
| One-byte command followed by extra clocks | Not executed, error. For B9h the sheet says this itself. |
| Read past the end of the array | Address wraps to 0. The sheets say only that one instruction can read the whole memory. |
| FFh on a part in SPI mode | No effect, no error. D recommends sending it, so it has to be harmless. |
| Continuous read on the IQ part | Not modelled by default. M describes no such mode, but calls M7-M0 "continuous read mode" bits in 8.2.24 and 8.2.25. `HAS_CRM = 1` gives the IQ part the mode. |
| Partly unknown M5-4 | The part stays in continuous read unless M4 = 1 or M5 = 0 is certain. |
| Dummy count after entering QPI without C0h | The default 2 is used, with a warning. D asks to set it again each time. |
| Quad read from an address that is not a multiple of four | Data correct, warning. The AC table gives its numbers for aligned addresses. |
| Read that ends inside a byte | Warning. D and M section 8 allow it. |
| Reset while BUSY = 1 | Accepted and reported. The sheets warn of corrupted contents. |
| Fourth and later bytes of 9Fh | Undefined. |
| Byte never written | FFh, the erased state. |
| /HOLD limits for the IQ part | Not applied: QE is fixed at 1, so the pin is IO3. |

## RAM: modelled behaviour

| Behaviour | Source |
|---|---|
| Command set in SPI and QPI mode, lines and wait cycles | R 9.5, 11, 13 |
| 03h and 9Fh up to 33 MHz, QPI 0Bh up to 66 MHz | R 9.5, table 10 |
| Linear burst up to 84 MHz, wrapped burst up to 109 MHz at 3.3 V (133 MHz at 3.0 V) | R 9.2, table 10 |
| Linear burst crosses a 1 KiB page at most once; C0h toggles to 32-byte wrap | R 9.2, 10 |
| 150 us after power-up with CLK low, CE# high, lines low, then the reset | R 8, figure 1 |
| 99h directly after 66h; back to SPI mode; 50 ns to the next command | R 14, figures 18 and 19 |
| CE# low for at most 8 us (extended grade 3 us), else memory failure | R 9.6, table 10 |
| 9Fh only directly after the reset; 0Dh, 5Dh, density 010 | R 12, table 3 |
| Input on the rising, output on the falling edge; all other times | R 11, 13, 15, table 10 |

## RAM: what the sheet leaves open

| Question | Choice |
|---|---|
| Frame that ends inside the command | No effect. Cancels a preceding 66h. Error. |
| One-byte command followed by extra clocks | Not executed, error. |
| Read or write that ends inside a byte | Error. A half-written byte becomes undefined, earlier bytes stay. |
| Does the reset restore the linear burst? | Yes by default, `RESET_CLEARS_WRAP = 0` for the other reading. The sheet speaks only of SPI standby. |
| Which bytes are lost when tCEM is exceeded? | All of them, at the moment the limit passes. |
| Does the reset keep the contents? | Yes. The sheet calls it a system reset and does not mention the contents. |
| Clock high when CE# falls (mode 3) | Error. The sheet draws only a low clock. |
| Does 84 MHz apply to a linear burst inside one page? | Yes. Section 9.2 can be read as limiting only bursts that cross a page. |
| Address bit 23 | Ignored, warning. The part uses A[22:0]. |
| Lines high during the 150 us | Warning, because the sheet says "should". CLK and CE# are errors. |
| EID bits 44 to 0 | Parameter, default 0. |
| Byte never written | X in Icarus, an address-dependent value in Verilator; counted in `uninit_reads`. |

The sheet recommends a CE# hold time longer than tACLK plus one clock period for the last data
of a read. The model does not check it, because it concerns the controller's own sampling.

## Points the bridge depends on

**(a) A two-clock command frame that ends early.** Neither maker describes it. In SPI mode an
instruction is eight bits, so after two clocks the part has no instruction, and both models
ignore the frame. For the flash this fits the rule that writes which do not end on a byte
boundary are not executed. So 66h and 99h in QPI framing should do nothing to a part in SPI
mode, but this is an inference. The IM flash with QE = 0 has a second effect: 6h drives
IO3 = 0, which is /HOLD.

**(b) Leaving a continuous read started by somebody else.** Only D describes the mode. It ends
with a frame whose M5-4 is not 10. D recommends ones on IO0: eight clocks (FFh) after EBh,
sixteen after BBh. Until then the part takes no commands. The first 66h does end the mode after
EBh, because its bit 1 lands on M4, but it is not taken as 66h, so the pair has to be sent
twice. In QPI mode, eight clocks with ones on all lines end the continuous read, then FFh or
66h and 99h in QPI framing end QPI mode.

Two side effects follow from the frame format. After BBh, and in QPI mode with two dummy
clocks, the falling edge after the last clock already launches data while the controller still
drives. Raising /CS while the clock is high avoids it. The model reports this as contention,
or as a warning when `recovery = 1`. Also, a flash left in power-down reacts only to ABh; none
of these sequences wakes it.

**(c) Clocks between the last address bit and the first data bit of EBh.**

| Part and mode | Clocks between | Of these |
|---|---|---|
| Flash, SPI mode | 6 | 2 for M7-M0, 4 dummy |
| Flash IM, QPI mode | 2, 4, 6 or 8 (C0h, default 2) | the first 2 carry M7-M0 |
| RAM, SPI and QPI mode | 6 | all wait cycles |

**(d) Edges.** Both parts sample on the rising edge of SCK and launch on the falling edge. The
first data bit is launched by the falling edge that follows the rising edge of the last dummy
or wait clock, or of the last address clock for 03h. It is valid at most 6 ns later (flash,
tCLQV) or 5.5 ns later (RAM, tACLK) and is meant for the next rising edge. The old value holds
for 1.5 ns.

**(e) RAM initialisation.** Keep CLK low, CE# high and the data lines low until 150 us after
the supply is stable. Then send 66h and 99h as consecutive commands and wait 50 ns. The part is
then in SPI mode with linear burst. SCK is shared on the Pmod, so reading the flash during
the 150 us breaks the "CLK low" condition; the RAM model reports it.

## What a controller should know

A frame of eight clocks with ones does not end every mode another user may have left. The
table was measured in the models. Where the sheets are silent it shows the model's choice.

| State of the part | Eight clocks, FFh on IO0 or on all lines | What the sheet offers |
|---|---|---|
| Flash, continuous read after EBh, SPI mode | ended | D 8.2.13 recommends this frame |
| Flash, continuous read after BBh | **stays**: the frame ends inside the address | sixteen clocks of ones, D 8.2.11 |
| Flash, continuous read after EBh, QPI mode | continuous read ended, **QPI stays** | then FFh, or 66h and 99h, in two clocks each |
| Flash, QPI mode | **stays**: FFh is complete after two clocks, six more follow | FFh, or 66h and 99h, in two clocks each |
| Flash, power-down | **stays** | only ABh, then 3 us |
| RAM, QPI mode | **stays**: FFh is no command of this part | F5h, or 66h and 99h, in two clocks each |

- For the flash in QPI mode the sheet does not say whether FFh counts when more clocks follow.
  The model says no. With `exec_overlong = 1` the frame ends QPI mode if all four lines are
  driven; with IO0 alone it does not. A two-clock FFh does not depend on that question, but it
  ends neither kind of continuous read.
- FFh is not a RAM command. The RAM sheet does not say what an unknown command does; the model
  ignores it.
- On the IM flash with QE = 0, IO3 is /HOLD and IO2 is /WP in SPI mode. Both must be driven or
  pulled high there, and quad commands are ignored until QE is set.
- 66h and 99h do not cancel power-down of the flash.
- After its reset the flash accepts nothing for 30 us, the RAM for 50 ns.
- The RAM allows 8 us of CE# low (3 us in the extended grade), which limits the length of a
  burst. A stalled or very slow SCK inside a RAM frame loses the contents.
- One reset pair sent to both RAMs in SPI framing does not reach a RAM in QPI mode, and the
  other way round. C0h toggles the burst mode, so its result depends on the state before; the
  model's reset restores the linear burst, but the sheet does not promise that.
- Lines have to be released before the falling edge that launches the first data. For 03h that
  is the falling edge after the last address clock.

## What the simulators can show

| Check | Icarus | Verilator |
|---|---|---|
| Unknown or floating level at a sampling edge, on SCK or chip select | yes | no, two-valued signals |
| Output undefined between the hold and the valid time | X | the complement of the coming value |
| Controller still driving at the start of the data phase | yes, by drive strength; a pull-up does not count | only where a 1 meets a 0 of the memory |
| Contention during the data | yes | only where a 1 meets a 0 of the memory |

A released line reads 0 in Verilator. With QE = 0 the flash model then sees /HOLD low.

## Memory of a build

Peak resident memory, measured with `/usr/bin/time`. The size of the part makes no difference
to the build, because nothing loops over the array.

| Build | iverilog | vvp run | Verilator build | Verilator run |
|---|---|---|---|---|
| Flash, 16 MiB | 10 MB | 41 MB | 303 MB | 4 MB |
| RAM, 8 MiB | 9 MB | 41 MB | 299 MB | 4 MB |
| One flash and two RAMs, full size | 12 MB | 107 MB | 304 MB | 5 MB |
| `tb/unit/models_tb.sv` | 20 MB | 65 MB | 506 MB | 6 MB |

Most of the 300 MB is the C++ compiler on Verilator's own runtime. In Verilator an image takes
about 47 bytes of memory per byte loaded: 102 MB in total for 2 MiB. A completely filled
16 MiB flash would need roughly 0.8 GB (calculated, not run).
