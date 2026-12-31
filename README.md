# rv32im-rtl2gds

A five-stage RV32IM RISC-V core written from scratch in SystemVerilog, verified in lockstep against
Spike and with formal proofs, and taken from RTL to GDS with open-source tools. One code base gives two
layouts: **FULL**, an RV32IM macro on sky130, and **TINY**, an RV32E system with a serial-memory bridge
that fits a Tiny Tapeout block on IHP's 130 nm process.

![Block diagram of the pipeline](docs/img/pipeline.svg)

| | FULL | TINY |
|---|---|---|
| ISA | RV32IM, Zicsr, Zifencei, machine mode | RV32E, Zicsr, Zifencei, machine mode |
| Memory | two valid/ready ports, response after one cycle or more | serial flash and a serial RAM behind a bridge |
| Technology | SkyWater 130 nm, `sky130_fd_sc_hd` | IHP `sg13cmos5l`, 6x2 Tiny Tapeout tiles |
| Size | die 551 x 562 µm, 19,371 cells on 0.170 mm² | 1289 x 314 µm, 1,548 flops, 66 % of the area used |
| Clock at the slowest corner | 62.5 MHz | 25 MHz, with 21 of the 40 ns to spare |
| Signoff | clean: DRC, LVS, antenna, setup, hold, slew, capacitance | the same, and all build steps of the shuttle |

![The reported layout, every cell coloured by the block it belongs to](docs/img/layout.png)

Blue: register file. Red: multiplier and divider. Green: CSRs. Brown: timer. Orange: fetch unit. Teal: pipeline
registers, ALU and control. Purple: clock tree and reset. White: fill and tap cells.

## Results

Every number comes from a file in [results/](results). Scripts write these files, except for the account of the timing changes.
A file names the RTL it belongs to, or a file next to it does.

| | | Where |
|---|---|---|
| CoreMark | 2.37 per MHz at `-O2`, 2.51 with tuned options | [`bench/scores.txt`](results/bench/scores.txt) |
| Dhrystone | 1.21 and 1.23 DMIPS/MHz | the same |
| Cycles per instruction, CoreMark `-O2` | 1.458, every gap explained by the cost table | [`bench/cpi.txt`](results/bench/cpi.txt) |
| FULL, clock | signed off at 16 ns, 62.5 MHz | [`full/final/`](results/full/final) |
| FULL, power | 14.9 mW on CoreMark at 16 ns, 1.80 V, 25 °C | [`full/final/power.txt`](results/full/final/power.txt) |
| Clock gained by changes to the RTL | 21 % asked for 16 ns, 26 % asked for 17 ns, medians of five layouts, at the same number of cycles | [`full/improvements.md`](results/full/improvements.md) |
| TINY, clock and power | 25 MHz; 3.4 mW at the typical corner, estimated without activity | [`tiny/`](results/tiny) |
| FreeRTOS V11.3.3, simulated | runs on the unchanged core: 24 of its standard test modules at once and a kernel test of this project, in lockstep with Spike; a task switch takes 231 cycles | [`freertos/`](results/freertos) |
| CoreMark with memory 20 cycles away, simulated | 2.38 per MHz with tuned options and two 4 KiB caches and an AXI4 port around the unchanged core, 7.4 times faster than without them | [`cache/speed.txt`](results/cache/speed.txt) |
| CoreMark with the optional branch target buffer of 16 entries, simulated | 2.71 per MHz at `-O2`, 2.80 with tuned options, 1.14 and 1.12 times the scores without it. The median clock of eight layouts is 4 % lower and the cells take 12 % more area, so 1.10 times the CoreMark per second is left at `-O2` and 1.08 times with tuned options | [`predictor/`](results/predictor) |
| FULL on an Artix-7 (Arty A7-35T), not yet run on a board | 107.5 MHz after place and route, 3,497 LUTs, 2,182 flops, 32 block RAMs, with memory and serial port | [`fpga/`](results/fpga) |

The benchmarks are simulated, where nothing else is said with a memory that answers in one cycle.

**The clock.** The frequency of FULL is post-route, at the slowest of nine corners (slow transistors, 1.60 V,
100 °C, largest wire capacitance), with 0.25 ns of clock uncertainty and 5 % derating.
The slowest path between registers needs 15.82 ns, the slowest one with a pin 14.83 ns, with 20 % of the period left to
the outside. Five equivalent layouts of the same RTL, this one included, needed 15.81 to 16.28 ns, and two of them miss 16 ns, so there is no margin
in this number.

**What the layout reports changed.** Seven changes to the RTL, in six steps, came out of the slowest paths. Each step was judged on
five layouts before and five after, at 17 and at 16 ns, and on two of each at 20 ns. Together they brought the period from 22.28 to 17.70 ns (medians of the layouts asked for 17 ns). The first one, carry-save adders in the multiplier, made most of that
and is the only one whose gain shows at all three clocks that were tried. The other six moved the limit from one path to the next, one of
them was a loss, and their net effect is inside the scatter. The scatter itself is larger than these clusters show, because all layouts of a version came from one result of synthesis. The project's own rule for a gain asks for separate ranges and for a slowest path with fewer
levels of logic. Two of the seven meet it; the plan had asked for three. [`improvements.md`](results/full/improvements.md) has every step with its numbers.

## What was checked, and what was not

- **Lockstep.** The retired instructions are compared with Spike one by one: directed tests for each row of the hazard table, random programs with
  several memory timings, riscv-tests, the architecture tests, CoreMark and Dhrystone. 51 million instructions over all configurations, no difference left (FreeRTOS, below, not counted).
  Nine tests of CSRs in which the specification differs from Spike by design run without it and check themselves.
- **Proven, without a bound.** Forwarding, holds, flushes, traps, the CSRs, the bus protocol, the interrupt latency and that the core never
  stops, by induction, partly under stated assumptions on the memories; the bound on the latency also assumes that no multiply or divide is running. So is the effect of every
  instruction: the 37 of RV32I that riscv-formal has a model for against that model, multiply and divide as well but without their 32-bit arithmetic, and
  the CSR, FENCE and system instructions against the project's own model.
- **Bounded.** 260 riscv-formal checks over four configurations, 69 of them on RV32IM and 69 on RV32IM with a branch target buffer, each with its depth.
- **The checks themselves.** 91 faults put into the RTL are all found by the property group meant for them, by its own statements. 45 of them were also given to
  each other layer on its own: the directed tests find 40, the random programs 29,
  riscv-formal 24. Of the 26 in the branch predictor 13 only cost time. Of these three layers only the directed tests see any of those, 9 of 13, by exact cycle counts.
- **An operating system.** FreeRTOS with its official port, both unmodified: 221.9 million instructions compared with Spike in ten runs with different tick lengths and memory timings, no difference.
  Of 33 faults put into the port, the core and the timer, the kernel test notices 23 on its own ([docs/freertos.md](docs/freertos.md)).
- **Caches.** The bus rules, the coherence of code and data, and the values of loads and fetches are proven by induction for small caches; the default size is simulated in lockstep
  with Spike. 27 faults are all found by the proofs. Of 100 the checks of the simulations find 97, one of them only because the test bench does not build with it, and the other three change nothing that the caches do ([docs/cache.md](docs/cache.md), section 8).
- **Branch prediction.** With the option off the circuit is proven to be the one from before, net by net. With it on, the core is proven with a buffer that may answer anything, so
  the size and the content of the real one do not matter, and every cycle between two instructions of 20 program runs is explained by the rules ([docs/predictor.md](docs/predictor.md), section 8).
- **Coverage.** No hole without a reason: line, branch, expression and toggle coverage and 1,022 functional bins for FULL, 1,096 with the branch target buffer, and the same for the core
  in both TINY configurations. The serial-memory bridge is not included; it has its properties and its own tests.
- **The netlist** of FULL is proven equivalent to the RTL and simulated, that of TINY simulated, both with the pins of the RTL in every cycle when
  every input is defined. With unknown values in the memory three outputs of FULL may be unknown while there is no request
  ([docs/physical.md](docs/physical.md), section 6).
- **Reviews.** Readers with the specification and the RTL only, for each step of the core and for the timing changes. They found no
  blocker in the core; two entries of the bug log come from them. A reader of the serial-memory bridge found a mode of the flash that
  its start-up did not end; the bridge was changed and reviewed again. The readers of the caches and of the branch predictor had the tests and scripts as well. They found two bugs of the data
  cache, faults that the proofs could not see, and a comparison of clocks that said less than it seemed to; it was made again.
- **Bugs.** [docs/bugs.md](docs/bugs.md) lists thirty: six in the RTL (trace port, parameter checks, two in the serial-memory
  bridge, two in the data cache), thirteen in the verification itself, eleven in scripts and the layout flow.

**Limitations.**

- Nothing has been manufactured, nothing was submitted to a shuttle, and the FPGA version has not run on a board. All speeds are from timing analysis,
  all benchmark scores from simulation. The CoreMark scores are not certified by EEMBC.
- TINY shares its board with other projects. Its start-up ends every mode that they can have left on in the serial flash, with these exceptions: a flash
  asleep in QPI mode and one busy with an erase or a program, or suspended in one, need a power cycle; a flash with quad enable off and its `HOLD/RST` bit
  set is not supported ([docs/bridge.md](docs/bridge.md), section 8).
- The 32-bit multiplier and divider are tested, not proven; the same RTL is proven at 8 bits.
- The riscv-formal checks are bounded. [docs/formal.md](docs/formal.md) gives the depth of each and says which
  statements are proven without a bound, and under which assumptions on the memories.
- The flow does not check metal density or maximum wire length of a macro. IR drop is estimated without
  activity. There is no noise analysis and no scan chain. The netlist of TINY is simulated, not proven, against its RTL.
- The caches exist in simulation and as an FPGA build for size and timing, not in a layout, and the proofs do not cover their default size.
- Branch prediction is an option that is off in both reported layouts and in the FPGA system. It does not predict returns, and the programs it was measured with are small
  ([docs/predictor.md](docs/predictor.md), section 10).
- No compressed instructions, no user mode, no debug module.

## Where to look

| | |
|---|---|
| [docs/spec.md](docs/spec.md) | The specification the RTL is written against: architecture, interfaces, pipeline, hazard table, verification and physical-design plans, and a changelog |
| [rtl/](rtl) | The core, the timer, the FULL macro, the TINY system and its bridge |
| [docs/verification.md](docs/verification.md), [docs/coverage.md](docs/coverage.md) | Which tests run, what they compare with, what they reach and what they do not |
| [docs/formal.md](docs/formal.md) | What is proven, what is checked to a bounded depth, and the assumptions |
| [docs/physical.md](docs/physical.md), [results/full/improvements.md](results/full/improvements.md) | The FULL layout: constraints, results, sweeps, and the timing changes with before and after |
| [results/full/final/](results/full/final) | The reports of the final layout, and its GDS |
| [docs/tiny.md](docs/tiny.md), [docs/bridge.md](docs/bridge.md) | The TINY layout and its serial-memory bridge |
| [fpga/](fpga) | The FULL macro on an Artix-7 board: system, self-test, builds, and what to do with a board |
| [docs/freertos.md](docs/freertos.md) | FreeRTOS on the core: what the port needs, what is tested, what it costs, and the limits |
| [docs/cache.md](docs/cache.md), [cache/](cache) | Instruction and data cache with one AXI4 port around the unchanged core: design, checks, and what it brings with slow memory |
| [docs/predictor.md](docs/predictor.md) | The optional branch target buffer: why this one, how it works, how it is checked, what it brings and what it costs |
| [docs/bugs.md](docs/bugs.md), [docs/review/](docs/review) | The bug log, and the findings of the independent reviews |
| [docs/interview.md](docs/interview.md) | The design tradeoffs, and twenty-four questions with answers |
| [PROGRESS.md](PROGRESS.md) | The hand-over note: state, choices, things learned |

## Running it

Everything except `make fpga` and `scripts/cache.sh fpga` runs on Ubuntu 24.04 (also under WSL2) with the versions pinned in
[scripts/versions.env](scripts/versions.env): Verilator, Icarus Verilog, SBY with Yosys, riscv-formal,
Spike, Sail, the RISC-V architecture tests, GCC 15.2, LibreLane with OpenROAD, Magic, Netgen and KLayout.
These two also need Vivado 2025.2.1, which `setup.sh` does not install; it runs on Windows here.

```sh
bash scripts/setup.sh      # the tools, about an hour and 12 GB
make quick                 # lint, unit, directed and random tests, properties; up to an hour and a half
make test                  # every test of the RTL, coverage, formal and a synthesis run; a few hours
make reproduce             # every number under results/ but the three below that need Vivado; takes days on one machine because of the layouts
make fpga                  # results/fpga/ and results/predictor/arty*.txt; needs Vivado (fpga/README.md) and takes about fifteen hours
bash scripts/cache.sh fpga --save    # results/cache/fpga.txt; needs Vivado too
```

Long runs that are independent of each other can also go to hosted runners, one each:
[.github/workflows/batch.yml](.github/workflows/batch.yml).

## Licence

Apache License 2.0, see [LICENSE](LICENSE).
