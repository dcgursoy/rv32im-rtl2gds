# The core on an Artix-7

`rvp_full_top`, the RV32IM macro of this repository, as it is in [`rtl/`](../rtl), with block RAM and a serial
port around it. The target is the Digilent Arty A7-35T; the Nexys A7-100T builds from the same files.

**Status: built and simulated, not yet run on a board.** The clock is Vivado's timing analysis after place and route.
The CoreMark score is a simulation of the same memory image that goes into the bitstream.

| Arty A7-35T (`xc7a35ticsg324-1L`), Vivado 2025.2.1 | | Where |
|---|---|---|
| Clock | 107.5 MHz meets timing with 0.070 ns of setup slack, 110 MHz misses by 0.006 ns; one layout at each clock | [`arty_a7_35.txt`](../results/fpga/arty_a7_35.txt) |
| Size at 107.5 MHz, with memory and serial port | 3,497 LUTs (17 %), 2,182 flops (5 %), 32 block RAMs (64 %), no DSP | the same |
| CoreMark at 107.5 MHz, simulated | 254.70 iterations per second, 2.37 CoreMark/MHz, valid run of 10.99 s with 2,800 iterations; 422,067 cycles per iteration against 422,095 for the core alone | [`coremark_sim.txt`](../results/fpga/coremark_sim.txt) |
| The routed self-test, simulated with the delays of the layout | passes in the slow and in the fast corner, the whole 5 ms, with no setup or hold violation. With a clock that is a quarter too fast, the control run reports violations at the flops and at the block RAMs | [`routed_simulation.txt`](../results/fpga/arty_a7_35/routed_simulation.txt) |
| Faults put into this system | 13 of 13 noticed, 4 of them only by rules of the test bench that a board does not have (length of a bit on the serial line, order of bus and reset) | [`faults.txt`](../results/fpga/faults.txt) |

On the Nexys A7-100T (`xc7a100tcsg324-1`) the same files meet 105 MHz and miss 107.5 MHz ([`nexys_a7_100.txt`](../results/fpga/nexys_a7_100.txt)).

The multiplier takes no DSP block, because it is the one of the chip: 8 bits per cycle, written as adders. Vivado's timing analysis covers the slow and the fast corner of
the part. The margin at 107.5 MHz is small, and another version of Vivado can give another layout. The layouts for 95 to 105 MHz have even less (0.001 to 0.062 ns). For a first try with
more margin take 75, 90 or 92.5 MHz (1.33, 0.25 and 0.32 ns), for example `bash scripts/fpga.sh run arty_a7_35 selftest 75`.

Vivado's own checks leave no error and these warnings, in the [reports of the build](../results/fpga/arty_a7_35):

- `REQP-1839`: registers with an asynchronous reset drive addresses of the block RAM. The report stops at 20 of them, so there are more. This is the danger that the order of bus and reset below
  avoids; the warning looks at the wires only and stays.
- `SYNTH-6` and `SYNTH-15`, 32 each: the block RAMs have no output register and are not split by bytes. The first would cost a cycle on every read; both are about speed.
- `PLBUFGOPT-1`: one clock buffer drives another. The timing analysis includes it.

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

- **Same timing as in the benchmarks.** Both ports take a request in every cycle and answer in the next one. So CoreMark
  takes the same number of cycles as in [`results/bench/`](../results/bench) within 0.01 % (422,067 and 422,095 per iteration), and only the clock is new.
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
  see: byte lanes and address lines of the RAM, the address decode and its access faults, the serial port, the LED register, and that the
  variables have their initial values again after the reset button. It also repeats, on this memory, three things that the core's own
  tests cover: multiply and divide, code written by the program itself, and a timer interrupt.
  A failed check prints `check N FAILED` with its number in [`sw/selftest.c`](sw/selftest.c), and the run ends with `self-test FAILED`. An
  unexpected trap prints `unexpected trap, self-test FAILED` without a number, and a program that hangs prints nothing more.
- `coremark`: the benchmark with the port of [`sw/bench`](../sw/bench), and enough iterations for the ten seconds that a valid result needs.
  Its seconds come from the clock register, so they are real ones on a board.

## Commands

They run in Ubuntu 24.04, here under WSL. A build needs the RISC-V compiler and, for CoreMark and FreeRTOS, their sources; `make fpga` and `make fpga-sim` also need Verilator.
`bash scripts/setup.sh apt gcc verilator sources freertos` installs them. Loading the ready `selftest.bit` needs only Vivado.

| | |
|---|---|
| `make fpga-sim` | Lint, and the self-test under Verilator: once from start to end, and 25 times with the reset button pressed, 23 of them at moments spread over the run. Part of `make test` and of CI |
| `make fpga` | Everything under [`results/fpga/`](../results/fpga): the self-test on copies of the system with one fault each, the clock sweeps, the final build with the simulation of its routed netlist, CoreMark. Also the 15 builds that show what the branch target buffer costs here (`results/predictor/arty*.txt`). Takes about fifteen hours, five of them for that simulation and five for those builds. Needs Vivado 2025.2.1, whose free edition covers both boards. `VIVADO` is the full path of its program, by default `/mnt/c/AMDDesignTools/2025.2.1/Vivado/bin/vivado.bat`. The script also takes the path of a Linux installation, but that has not been tried |
| `bash scripts/fpga.sh run BOARD PROGRAM MHZ` | One build. It prints where the bitstream is. There is none if the clock is missed |

The routed netlist is not simulated as Vivado writes it. Vivado's simulator reads the delay file without a complaint and does not use all of it: wires into bus pins, most
paths of the carry chains and several checks are left out or wrong ([bug 19](../docs/bugs.md)). [`tb/explicit_delays.py`](tb/explicit_delays.py) moves the wires,
the paths of the carry chains and the checks at the bus pins of the block RAMs into the netlist itself, and corrects the other checks in the delay file. A control run with a clock that
is a quarter too fast shows that the checks report something when they should.

Vivado runs on Windows here, called from WSL. It works in the folder `rvp-fpga` of the Windows temporary folder (`RVP_VIVADO_WORK` for another one).

## On a board

Nobody has done this yet. The steps follow from the design and from Digilent's documents.

1. Connect the USB cable and open the board's serial port at 115,200 baud, 8N1, without flow control. On the Arty, jumper JP2 connects the DTR signal of the USB
   serial port to the net of the reset button. If it is fitted, take it off or switch DTR off in the terminal; otherwise the open port can reset the system or
   hold it in reset.
2. Load `results/fpga/arty_a7_35/selftest.bit`, the build for 107.5 MHz, with Vivado's hardware manager. The program starts at once and is done after about 5 ms. The serial port shows
   `rvp self-test, clock 107500000 Hz` and `self-test passed`. The reset button runs it again.
3. The state is also on the four single-colour LEDs: LD4 to LD7 on the Arty (LD0 to LD3 there are the RGB LEDs and stay dark), LD0 to LD3 on the Nexys. The first
   one means running, the second passed, the third failed, and only one is on at a time. If the first one stays on, the program hangs.
4. `bash scripts/fpga.sh run arty_a7_35 coremark 107.5`, and load the `rvp.bit` that it names. CoreMark prints a line at once and the result after about
   eleven seconds. Here the second LED only means that the program has ended: a valid run prints "Correct operation validated".

5. `bash scripts/fpga.sh run arty_a7_35 freertos 107.5` builds the FreeRTOS kernel test ([docs/freertos.md](../docs/freertos.md)). It takes about half a second and prints
   what a task switch costs and `kernel test passed`. In simulation it has done that on this system. A build with an earlier version of the test met the timing; it has not run on a board, and its reports are not among the results.

The reset button is the one marked RESET on the Arty and CPU RESET on the Nexys.
