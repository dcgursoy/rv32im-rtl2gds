# The core on an Artix-7

`rvp_full_top`, the RV32IM macro of this repository, as it is in [`rtl/`](../rtl), with block RAM and a serial
port around it. The target is the Digilent Arty A7-35T; the Nexys A7-100T builds from the same files.

**Status: built and simulated, not yet run on a board.** The clock is Vivado's timing analysis after place and route.
The CoreMark score is a simulation of the same memory image that goes into the bitstream.

The Vivado results are being recorded and will be under `results/fpga/`.

## The system

```
 100 MHz ──> MMCM ──> clk ──────────────┬──────────────┬─────────────┐
 button ──┐    │ locked                 │              │             │
          └─ and ──> rvp_fpga_start ──> rvp_full_top ──┤ fetch port  ├──> block RAM, port A ┐ 128 KiB,
                     reset and          core and timer │             │                       │ program
                     bus enable                        └ data port ──┼──> block RAM, port B ┘ and data
                                                                     ├──> serial transmitter ──> USB
                                                                     └──> four LEDs, clock register
```

| Address | What | Access |
|---|---|---|
| `0x8000_0000` | RAM, 128 KiB. The first 96 KiB hold the program image, the rest variables, heap and stack | fetch, load, store |
| `0x0200_0000` | timer, inside `rvp_full_top` (spec section 5.13) | load, store |
| `0x1000_0000` | serial port, 115,200 baud, 8N1: a store sends its lowest byte, a load gives 1 while a byte is being sent | load, store |
| `0x1000_0004` | LEDs: bit 0 running, bit 1 passed, bit 2 failed | load, store |
| `0x1000_0008` | clock frequency in Hz | load |
| anything else | access fault | |

- **Same timing as in the benchmarks.** Both ports take a request in every cycle and answer in the next one. So the cycle
  counts are those of [`results/bench/`](../results/bench), and only the clock is new.
- **Reset without damage to the RAM.** The core has asynchronous resets. When one is asserted, the addresses at the block RAM
  change in the middle of a cycle, and a 7-series block RAM that is enabled at that moment can lose its contents. The
  program would then be broken after a press of the reset button, some of the time. `rvp_fpga_start` therefore stops the bus first,
  which also takes the enable away from the RAM, and asserts the reset seven cycles later. The test bench checks the order.
- **A store and a fetch of the same word.** The specification orders the two only with FENCE.I, so without it the fetch may
  see the old or the new word. The block RAM gives the old one if the writing port is in its read-first mode, and an undefined one
  otherwise. `build.tcl` fails if Vivado chose another mode.
- **Restart.** The start-up code copies the initialised variables out of the program image, so the button starts a program from the
  beginning without loading the FPGA again.
- **Serial port.** It only sends. A byte that is stored while another is being sent is lost, so the software waits for the busy bit.

## Programs

- `selftest`: what a new board should run first, about 5 ms. It tests what the verification of the core does not
  see: byte lanes and address lines of the RAM, the address decode and its access faults, and the serial port. It also repeats, on
  this memory, two things that the core's own tests cover: code written by the program itself, and a timer interrupt.
  A failure names the number of the check in [`sw/selftest.c`](sw/selftest.c).
- `coremark`: the benchmark with the port of [`sw/bench`](../sw/bench), and enough iterations for the ten seconds that a valid result needs.
  Its seconds come from the clock register, so they are real ones on a board.

## Commands

| | |
|---|---|
| `make fpga-sim` | Lint, and the self-test under Verilator: once from start to end, and 25 times with the reset button pressed, 23 of them at moments spread over the run. Part of `make test` and of CI |
| `make fpga` | Everything under [`results/fpga/`](../results/fpga): the self-test on copies of the system with one fault each, the clock sweeps, the final build with the simulation of its routed netlist, CoreMark. Needs Vivado 2025.2.1, whose free edition covers both boards; `VIVADO` names its program if it is not in the default place |
| `scripts/fpga.sh run BOARD PROGRAM MHZ` | One build. It prints where the bitstream is. There is none if the clock is missed |

Vivado runs on Windows here, called from WSL. It works in the folder `rvp-fpga` of the Windows temporary folder (`RVP_VIVADO_WORK` for another one).

## On a board

1. Connect the USB cable and open the board's serial port at 115,200 baud, 8N1.
2. Load `results/fpga/arty_a7_35/selftest.bit` with Vivado's hardware manager. The program starts at once. The second LED means passed, the third
   failed. The reset button runs it again.
3. `scripts/fpga.sh run arty_a7_35 coremark MHZ`, and load the `rvp.bit` that it names. CoreMark prints a line at once and the result after about
   eleven seconds. Here the second LED only means that the program has ended: a valid run prints "Correct operation validated".

The reset button is the one marked RESET on the Arty and CPU RESET on the Nexys.
