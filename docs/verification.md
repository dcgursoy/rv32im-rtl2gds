# Verification: test lists and applicability

The plan is section 8 of [spec.md](spec.md). This file holds the detail it refers to: which
external tests apply to this core, decided before they are first run, and the project's own
test lists. "Not applicable" is a statement about the specification, with the section that
makes it so. It is never the answer to a test that failed.

## 1. External suites and their pins

| Suite | Pin (`scripts/versions.env`) | Used for |
|---|---|---|
| riscv-tests | `RISCV_TESTS_COMMIT`, with its environment at `RISCV_TEST_ENV_COMMIT` | FULL |
| riscv-arch-test, branch `act4` | `ARCH_TEST_COMMIT` | FULL and TINY |
| riscv-arch-test, frozen ACT3 branch | `ARCH_TEST_ACT3_COMMIT` | only if the route of section 3.2 fails |

## 2. riscv-tests

Selection rule for every row: the `-p-` (physical memory, one hart) variant of each test named
in the suite's own `Makefrag`. The tests run with the suite's own environment
(`riscv-test-env`, `env/p`), unmodified. In M1 and M2, before the core had CSRs, `rv32ui` and `rv32um`
ran with a start-up header of this project instead ("modified environment").
No test of this suite applies to TINY: the stock environment and the test macros use `x16` to
`x31` (spec 8.2).

### 2.1 `rv32ui` (first run in M1)

| Tests | Status | Reason |
|---|---|---|
| `simple`; `add` `addi` `and` `andi` `auipc` `lui` `or` `ori` `sll` `slli` `slt` `slti` `sltiu` `sltu` `sra` `srai` `srl` `srli` `sub` `xor` `xori`; `beq` `bge` `bgeu` `blt` `bltu` `bne` `jal` `jalr`; `lb` `lbu` `lh` `lhu` `lw` `sb` `sh` `sw` `ld_st` `st_ld`; `fence` `fence_i` (42 tests) | applicable | none of the sources uses a CSR, a trap or a misaligned access |
| `ma_data` (1 test) | not applicable | expects misaligned loads and stores to succeed; spec 3.3 traps |

`fence_i` also executes a FENCE.I whose reserved fields are not zero; spec 3.1 ignores them.

### 2.2 `rv32um` (first run in M2)

`mul` `mulh` `mulhsu` `mulhu` `div` `divu` `rem` `remu`: all 8 applicable.

### 2.3 `rv32mi` (first run in M3)

| Tests | Status | Reason |
|---|---|---|
| `zicntr` | not applicable | Zicntr is not claimed (spec 3.6) |
| `pmpaddr` | not applicable | no PMP (spec 1.2) |
| `breakpoint` | not applicable | writes `tselect` and expects no trap; no trigger module (spec 3.6) |
| `ma_addr` `scall` `sbreak` `shamt` `lw-misaligned` `lh-misaligned` `sh-misaligned` `sw-misaligned` | applicable | none uses anything section 3 of the spec declares absent |
| `csr` `illegal` `ma_fetch` | applicable | the parts for user and supervisor mode and for compressed instructions are skipped by the tests themselves after they probe for them |
| `mcsr` `instret_overflow` | applicable, without the comparison with Spike | `mcsr` reads `marchid` and `mimpid`, `instret_overflow` writes `mcountinhibit`: rows of the reconciliation table in spec 8.1. The tests check themselves |

This table was completed from the sources before the first run in M3.

### 2.4 Result

`rv32ui` 42, `rv32um` 8, `rv32mi` 13: 63 tests, each once with zero-wait memories and once with
random wait states: 126 runs, 0 failed. The stock environment ends a test by storing to
`tohost` over and over; the testbench takes the first store as the result, accepts no request
after it and lets the instructions already under way retire.

## 3. Architecture tests (ACT4)

ACT4 selects tests itself from the configuration it is given: a test is built when every
extension it requires is declared and every parameter it names matches. So for this suite,
applicability is the configuration, and each entry of the configuration has to be a true
statement about the core. The configurations are in `sw/act4/`. `scripts/act4.sh full` and
`scripts/act4.sh tiny` build and run the tests.

A test program carries the signature that the Sail model computed and compares its own results
with it as it runs. Here a pass needs three things: the program's comparison succeeds, it
prints its `RVCP-SUMMARY` line, and the lockstep comparison with Spike finds no difference.
Each program runs with zero-wait memories and once with random wait states.

### 3.1 FULL

| Group | Tests | Milestone | Configuration |
|---|---|---|---|
| `I` | 39 | M1 | machine mode with CSRs, `sw/act4/full` |
| `M`, `Zmmul` | 8 + 4 | M2 | the same |
| `Zifencei` | 1 | M1 | the same |
| `Zicsr` | 6 | M3 | the same |
| `Sm` and its parts, `Exceptions_Sm`, `Interrupts_Sm` | 27 + 4 + 12 | M3 | the same |

Result: 101 tests, 202 runs, 0 failed. In M1 and M2 the first three rows ran under a configuration
without CSRs, with the same result.

The groups of the last row are not in the framework's default set. `scripts/act4.py` generates
them with the framework's own generator (`testgen`) for exactly these three names.

**Tests without Spike.** Five tests touch a row of the reconciliation table in spec 8.1, where
Spike makes another legal choice than this core. They run without the lockstep comparison. The
comparison with the signature of the Sail model, which is told what this core does, stays.

| Test | Row |
|---|---|
| `Sm_mcsr_access-00`, `Sm_mcsr_walk-01` | mode bits of `mtvec` |
| `Sm_mcsr_walk-10`, `Sm_mcsr_cntr-00` | `mcountinhibit` |
| `Sm_misa-00` | writes to `misa` |

**`mcause` and unsupported codes** (list settled before the first run, spec 8.2). Only the test
`Sm_mcause` depends on it; the CSR walks leave `mcause` out. It writes the exception codes 8, 9,
12, 13, 15 and 19 and the interrupt codes 1, 5 and 9, which this core never raises. All fit in the
five bits the core keeps, so they read back as written, and Sail says the same. No bin had to be
excluded.

All 39 tests of group `I` name only the extension `I` and `MXLEN` 32 as requirements; none is
excluded.

### 3.2 TINY (RV32E)

ACT4 contains 39 tests of group `E` (the instruction list of `I`, registers `x0` to `x15`),
and the Sail model runs RV32E. What is missing is the entry for an E base in the
configuration database (`riscv-udb` 0.1.0a0 has no `E.yaml`), so the framework's own command
line cannot select them.

Route (decided in M1): `scripts/act4.py` carries out the framework's build steps for each test
of group `E` itself (signature build, Sail run, signature processing, self-checking build).
Two things are replaced: the selection step, by "every test in `tests/rv32e/E`", and the
configuration header the framework generates from the database, by the hand-written
`sw/act4/tiny/rvtest_config.h`. The tests, the macros, the signature processing and the
reference model are the framework's, unmodified. The results are labelled "ACT4 group E, built
without the framework's selection step". This replaces the fallback to the frozen ACT3 suite
that spec 8.2 allows for; the ACT3 suite is not used.

Result in M1: 39 tests on `tiny1` and `tiny2`, 156 runs, 0 failed. As a check of the checker,
the script changes one word of Sail's signature in one test and requires that the program
reports a failure.

## 4. Unit tests

`scripts/unit.sh`, sources in `tb/unit`. Each runs under Verilator and under Icarus Verilog,
for every parameter combination listed.

| Test | Block | What it checks |
|---|---|---|
| `alu` | `rvp_alu` | every operation on all pairs of 12 corner values, every shift amount, 20,000 random pairs, against the language operators |
| `decode_*` | `rvp_decode` | 180,000 words per configuration (legal patterns with random fields, the same with one bit flipped, uniform random) against a table of whole 32-bit encodings; class, ALU operation, operand selection, immediates, register fields, illegal words, fetch errors; all 4096 CSR addresses with every operation against the table of spec 3.2, and every SYSTEM word one bit away from a legal one; all four combinations of `RV32E` and `EXT_M` |
| `regfile_*` | `rvp_regfile` | random traffic against an array, write-through with its separate bypass data, `x0`, reset values with `RF_RESET` = 1 |
| `muldiv_w*_s*` | `rvp_muldiv` | widths 8, 16 and 32 with every legal `MUL_STEP` at 8 and 32 bits; at 8 bits under Verilator every operand pair of every operation, otherwise all pairs of corner values and random pairs, against the operators; the exact latency of spec 5.11; results held while the instruction cannot leave; aborts in random cycles |
| `timer` | `rvp_timer` | 330,000 checks against a model written on whole 64-bit numbers: random reads and writes with every strobe pattern, offsets with and without a register, the compare walked across the 32-bit boundary, both interrupt outputs in every cycle |
| `fetch_d*` | `rvp_fetch` | 240,000 cycles per depth in 12 phases of random ready, response, pop and redirect rates; every delivered instruction must have the expected PC, that address's word and its error bit; the protocol checker watches the interface; the delivery rate of spec 5.3 in the zero-wait phase |
| `fetch_jump` | `rvp_fetch` with prediction | the same traffic, with a target buffer that claims hits at random addresses; the delivered instructions must follow the predicted addresses, and `jumped` must say where |
| `btb_*` | `rvp_btb` | 4, 16 and 64 entries: random reads and writes on few addresses against a model with whole addresses |
| `models` | the flash and RAM models of `tb/models` | every command and limit they model, from the data sheets; 109 deliberate violations (96 under Verilator, which has no unknown levels) are each reported with the right class |
| `bridge_*` | `rvp_qspi_bridge` | random fetches and data accesses of every size against the flash and RAM models of `tb/models`, with resets at random points, on ten boards: quad reads, late sampling with a 44 ns round trip, single-bit reads, and seven on which the flash is in another mode before every start, as if another project had used it (continuous `EBh` in SPI and in QPI mode, continuous `BBh`, QPI mode, power-down, each also with burst wrap on): every word read, one response in the cycle after each transfer, the longest wait of a data request, the RAM contents at the end, no violation of a data-sheet rule, no line driven from two sides. After a reset inside a RAM write each byte of that word is old or new and no other word has changed |

## 5. Simulation of the macro and the core

`scripts/sim.sh` builds and runs everything in this section; `scripts/sim.sh -h` lists the
commands. The testbench is `tb/tb_top.sv`. In every run the protocol checkers sit on both
interfaces, the bus scoreboard matches bus transfers with retired instructions, and the RTL
assertions are on. Under Verilator every retired instruction is compared with Spike
(`tb/lockstep.cc`); Icarus Verilog runs check themselves, with unknown values on every input
the core has to ignore.

The device is `rvp_full_top` with the parameters of the configuration. The tests that drive all
three interrupt inputs run on `rvp_core` alone, written `full@core` and so on.

**CSRs and traps in lockstep.** Every record also carries the value of every CSR before and after
the instruction. The checker compares them with Spike's, and `mcycle`, `minstret` and `mip` with a
model of its own. An interrupt entry steps Spike once with the pending bits of the decision cycle
and has to enter the same handler with the same cause, `mepc` and `mstatus`. What is copied from
the device instead of compared (reads of `mcycle`, `mip` and the timer) is counted and printed.

**Interrupt latency.** In every run with zero-wait memories, whatever the test,
`tb/irq_latency.sv` predicts the commit cycle of each interrupt from the table of spec 3.4 when
the request becomes visible, and any other cycle fails the run. The directed set also has to show
each row of the table in each configuration, unless the row cannot occur there: with one fetch
entry decode is empty while the instruction ahead is in EX or MEM, so there is no load-use hold
and no CSR instruction in EX or MEM; without M there is no multiply. 11,273 interrupts are
checked in the directed set.

Configurations:

| Name | Parameters | Role |
|---|---|---|
| `full` | RV32IM, `MUL_STEP` 8, `FETCH_DEPTH` 3, `RESET_PC` 0x8000_0000 | FULL |
| `tiny1`, `tiny2` | RV32E, `FETCH_DEPTH` 1 and 2, `RF_RESET` 1, `RESET_PC` 0 | TINY |
| `full_i`, `full_d1`, `full_d2`, `tiny1_nrst` | one parameter changed: no M, `FETCH_DEPTH` 1 and 2, `RF_RESET` inverted | the parameter sweep of spec 8.2: directed tests, and random programs with seeds 1 to 20 |
| `full_rst` | FULL with `RF_RESET` 1 and `MUL_STEP` 32 | the same |
| `tiny2_m` | `tiny2` with M and `MUL_STEP` 1 | the same |
| `btbx` | `btb` with `tb/btb_random.sv` in place of the buffer: random answers, right and wrong, in every cycle | directed tests without the checks of cost and hazard rows, random programs, riscv-tests |
| `btb`, `btb4` | FULL with a branch target buffer of 16 entries, and of 4, in which entries are replaced all the time ([predictor.md](predictor.md)) | directed tests; random programs, `btb` also on `rvp_core`; `btb` alone: riscv-tests, compiled programs, and `xsim`, `pins` and `midreset` of section 5.4 |

### 5.1 Directed tests

Sources in `sw/directed`, one file per group of hazard rows. A test names the rows it is about
with markers that the testbench reads; `tb/hazard_cover.sv` detects each row from what the
stages hold.

| Test | Rows | Also checks |
|---|---|---|
| `h01_forward_mem` | H1 | every kind of consumer: ALU, branch, store address and data, JALR |
| `h02_forward_wb` | H2, H3 | load data, link value |
| `h04_write_through` | H4 | three writers of one register at distance 1, 2 and 3 |
| `h05_load_use` | H5, H23 | every load type, pointer chasing, no hold for `x0` or an unused result |
| `h06_operand_capture` | H6, H9, H10 | each combination of producers in MEM and WB |
| `h07_redirect` | H7, H22 | all branches at the signed and unsigned corners, forwards and backwards, link values, offset range |
| `h08_muldiv` | H8, H6, 27 | corner operands of all eight operations, results used at every distance, back-to-back operations, `rd` = `x0`, operations on a wrong path, aborts by a trap and by FENCE.I; the cycle costs of spec 5.11 (only where M exists) |
| `h11_back_to_back` | H11, H19 | sub-word access to every lane, partial overwrites |
| `h12_suppressed_access` | H12 | stores behind every kind of flush leave memory alone |
| `h14_fence_i` | H14 (FENCE.I) | code patched in the instruction behind the FENCE.I and in each of the next slots |
| `h15_exceptions` | H15 | every cause of loads, stores, fetches and jumps, 16 to 20 illegal encodings, priorities, wrong-path faults |
| `h13_csr` | H13, H17 | a CSR read or write directly behind and ahead of its users; cost of 3 cycles, with one fetch entry 1 |
| `h14_mret` | H14 (MRET) | MRET with both values of `MPIE`; cost; WFI |
| `h15_trap_csrs` | H15 | `mcause`, `mepc`, `mtval` and `mstatus` of every exception; the cost of an entry |
| `h16_irq_sweep` | H16, H18 | on `rvp_core`: each of the three inputs raised in every cycle of a sequence with loads, CSR instructions, branches and a divide, held or withdrawn after a few cycles; two inputs at once with every small distance between them |
| `h16_irq_displace` | H16, H15 | on `rvp_core`: each input raised in every cycle around ECALL, EBREAK, an illegal word, a fetch error and an MRET with interrupts enabled; the displaced instruction runs once, after the handler |
| `h18_irq_enable` | H18 | on `rvp_core`: enabling and disabling writes and MRET next to a pending interrupt |
| `h16_irq_top` | H16 | on the macro: timer registers and error responses, a timer interrupt placed on every cycle of a sequence, the software interrupt, the external one |
| `csr_walk` | | reset value and writable bits of every CSR, absent addresses, read-only ones |
| `csr_rules` | | without Spike: what differs there (`misa`, `mtvec` mode bits, `mcountinhibit`, identification, trigger CSRs) |
| `counters` | | `mcycle` and `minstret`: 64 bits, writes, carries |
| `corner_values` | | every register operation, immediate operation and branch with all pairs of 0, 1, -1, the largest, the smallest and an ordinary value; the expected checksum is computed by `scripts/corner_values.py` |
| `rv32e_csr` | | RV32E, without Spike: a CSR instruction with a register above 15 changes no CSR |
| `h20_x0` | H20 | results, loads and links to `x0` read by the next instructions |
| `h21_transfer_behind_flush` | H21, H25, 28 | a taken transfer behind an access that faults |
| `h24_muldiv_wait` | H24 | an operation that finishes while the access ahead waits; the same when that access then faults (only where M exists) |
| `h24_muldiv_abort` | 27 | an access that faults drops the multiply or divide behind it, and an operation of either kind follows; besides the memory modes with every response delay from 1 to 40 cycles, so that every phase of a divide is hit, the last cycle included (only where M exists) |
| `h26_fetch` | H25, H26 | dense transfers at every fill level of the FIFO |
| `p01_predict` | | the exact cost of right and wrong predictions for every row of the tables in [predictor.md](predictor.md) but the instructions that trap (only with a target buffer) |
| `p02_predict_traps` | | instructions that trap, and MRET, taken for a jump: the same trap with the same addresses as without the wrong prediction; a predicted address without memory (only with a target buffer) |
| `p03_predict_irq` | H16 | an interrupt in each of 24 cycles around a wrong and a right prediction; it returns to the next instruction of the program (only with a target buffer) |

Rows 27 and 28 are parts of H24 (abort) and H25 (a commit flush more than one cycle after a
redirect) that get a cover point of their own.

Memory modes: `zero` (with the cycle costs of spec 5.14 checked between markers), `random`
with four seeds, `slow`, three fixed delays (`fix12`, `fix03`, `fix21`: ready and response
delay in cycles), `dslow` (zero-wait instruction side, slow data side) and `dlate` (the same with
a response that takes longer than a divide).

Rule for the hazard rows: every row a test names has to occur in its zero-wait run, unless the
table in spec 8.2 says it cannot or need not, and in at least one of its runs with wait states. A row that
occurs where the table says it cannot is reported as an error too.

### 5.2 Constrained-random programs

`scripts/gen_random.py` (spec 8.3) writes the programs; its header explains how they are kept
terminating and inside their own memory. Each program runs under five memory timings: both
sides zero-wait, both random, only one side random (each way), and the slow data side, once on
the macro and once on `rvp_core`. Traps are deliberate: illegal words, misaligned and unmapped
data addresses, misaligned and unmapped jump targets, ECALL, EBREAK, absent and read-only CSRs.
CSR instructions, MRET and WFI are part of the mix. In four of the five timings the testbench
raises interrupts at random: the external one on the macro, all three on `rvp_core`. On the macro
the program also sets the timer and `msip`. The handlers return to the interrupted instruction.

### 5.3 Compiled programs

`scripts/bench.sh lockstep` runs C compiled with `-O2` on `full`, `btb`, `tiny1` and `tiny2`, with
zero-wait and with random memory timing, every instruction compared with Spike: CoreMark (one
iteration), Dhrystone (200 runs) and seven small programs of riscv-tests (`median`, `multiply`,
`qsort`, `rsort`, `towers`, `vvadd`, `memcpy`). Besides the comparison the program's own verdict
counts: CoreMark's checksums, Dhrystone's final values, the exit code of the others.
`scripts/bench.sh score` makes the two published scores (`results/bench/scores.txt`), also in
lockstep.

`scripts/cpi.py` says where the cycles of the two benchmarks go (`results/bench/cpi.txt`). It takes every
gap between two retired instructions in the timed part and compares it with the cost table of spec
section 5.14. One gap that the table does not explain fails the run, so the table is checked on 1.5 million
instructions. With one wrong entry in the table the script fails.

The start-up code, the system calls and the port files are in `sw/bench`; the benchmark sources are
the pinned originals. RAM is cleared before these programs are loaded, because compiled code copies
structures by whole words and so reads padding bytes that nobody wrote. Every other test runs with
random values in such words.

### 5.4 Checks of the checkers and of the trace port

| Command | What it shows |
|---|---|
| `sim.sh inject` | the result of one record is corrupted on its way to the lockstep checker, for 20 records; the run has to stop at exactly that record |
| `sim.sh xsim` | random programs give the same retirement log, cycle by cycle, under Verilator and under Icarus Verilog, where uninitialised and ignored values are unknown |
| `sim.sh pins` | all output pins behave the same, cycle by cycle, in builds with and without the trace port |
| `sim.sh midreset` | the reset is pulled in the middle of a run, at eight places per program (three in the slower four-state simulator) and at different points of the clock cycle; afterwards every pin does, cycle by cycle, what it does in a run that was never interrupted (spec section 6, check 3) |

### 5.5 Gate-level simulation

`scripts/gls.sh` runs `tb/tb_top.sv`, unchanged, on the final netlist of the FULL macro with the
functional cell models of the sky130 library under Icarus Verilog (spec section 9.1). A program
passes if it reports success, no checker of the testbench complains, and every output of the two memory ports has
the same value in every cycle out of reset as in the RTL run of the same program with the same memory timing. The remaining
output, the synchronised reset, is what tells the comparison when to look; the equivalence proof covers it.
For this comparison memory outside the program and the response fields that the core ignores hold numbers.

Each program except CoreMark runs again with unknown values there. An unknown word that was fetched and thrown away
then shows on the write enable, the strobes and the data of the data port of the netlist, in cycles without a
request, where the RTL shows a number (spec section 6 has the analysis). Any other difference is a failure.
The result file gives the number of these cycles.
Flops start with unknown values, so the runs also show that the reset reaches everything it has to.

The programs are the directed tests of the macro with zero-wait and with random memory timing,
riscv-tests, resets in the middle of a run, and one iteration of CoreMark. The testbench has no
reference model there: under Icarus the programs check themselves, and the comparison with the RTL
run, which was in lockstep, does the rest. Timing is not simulated; it is signed off by static
analysis.

### 5.6 The TINY system

`tb/tb_tiny_sys.sv` puts `rvp_tiny_sys` on a board: the program is in a model of the flash, the data
in a model of the RAM, and the pads have a delay in each direction. The two models
(`tb/models`) were written from the data sheets by someone who did not see the bridge, and they count
every violation of a rule or a timing limit as an error, except frames that a flash in an unknown mode ignores while the start-up
ends that mode, and what a reset cuts off (`tb/models/README.md`). Every retired instruction is compared with
Spike, which sees the address map of the system, so what the core gets back through the serial port has
to be what the program stored. At the end the RAM model is compared with the program's stores, byte by
byte. The protocol checker sits on both core interfaces and `tb/bridge_pin_props.sv` on the pins; two
drivers on one line are an error.

`scripts/sim.sh system` runs, with both fetch depths:

| Run | Board |
|---|---|
| `quad` | flash with quad reads, 8 ns round trip |
| `late` | the read-sample option, 50 ns round trip |
| `single` | a flash without its quad-enable bit |
| `found` | flash left in continuous read, RAMs left in quad mode |
| `qpi`, `qpicont`, `asleep`, `dual`, `wrap` | flash left in QPI mode, in continuous read in QPI mode, in power-down, in the continuous dual read, with burst wrap on |
| `rerun` | a reset at some point of a first run, inside a frame |
| `fastclk`, `slowclk` | 50 MHz, and 7.14 MHz, the slowest clock the RAM allows |
| `powerup` | the start-up of the product with its two waits of 150 us, memories that refuse everything before that, the flash part whose quad-enable bit is fixed |

The program is the firmware self-test `sw/tiny/selftest.S`; two compiled programs (`median`, `towers`)
run on the first board. Three more runs have to fail, each with the right complaint: a spoilt byte in the
flash, the long round trip without the sample option, and a clock below the limit.
`sim.sh random --configs sys1 sys2` runs random programs on the first five boards.

The same firmware is the test of the Tiny Tapeout project, on the RTL and on its gate-level netlist
(`flow/tiny/test`, `docs/tiny.md`).

### 5.7 FreeRTOS

FreeRTOS with its official port runs on `rvp_full_top` in lockstep with Spike: a kernel test of this project and 24 modules of the standard test tasks. What they
check, the 33 faults that the kernel test was tried on, and the limits of both are in [freertos.md](freertos.md). `make freertos-quick` is part of CI.

### 5.8 The caches

The instruction and data cache with their AXI4 port ([cache.md](cache.md)) are tested alone with random traffic and around the core in lockstep with Spike. Section 8 of
that document says what runs and what each checker looks at. `make cache-quick` is part of CI.

### 5.9 Branch prediction

The branch target buffer ([predictor.md](predictor.md)) is a parameter of the core. `btb` runs the directed tests, the random programs, riscv-tests, the compiled programs and, of section 5.4, `xsim`, `pins` and `midreset`; `btb4` runs the directed tests and the
random programs. The architecture tests, `inject` and FreeRTOS have run without the buffer only, and TINY cannot have one. Section 8 of that document says
what looks at which kind of error: lockstep and the proofs at a wrong prediction that is not undone, exact cycle counts and the property group `guess` at predictions that are only useless.
`make predictor` runs what is specific to it.

## 6. Seeded faults: can the tests find a bug?

`scripts/faults.sh` puts one fault at a time into a copy of the RTL and runs three layers on
it, each on its own: the directed tests, the fixed-seed random programs, and all 69
riscv-formal checks of the configuration. 19 faults are small changes taken from the hazard table of spec section 5.10,
such as swapped forwarding priority or a flush condition that misses one case. The other 26 are in the branch predictor ([predictor.md](predictor.md)), in a core with a
buffer of 16 entries: 13 of them can change what a program does, and with the other 13 only time is lost. The project's own
properties see the same faults in `scripts/props.sh --mutants`. Two more entries of the table are
controls: the RTL without a fault, with and without a buffer, on which every layer has to stay silent.

| Layer | Core, of 19 | Predictor: wrong result possible, of 13 | Predictor: only time lost, of 13 | Reports on the two controls |
|---|---|---|---|---|
| Directed tests (337 runs, 370 with a buffer) | 19 | 12 | 9 | 0 |
| Random programs (seeds 1 to 200) | 19: 18 with the first seed, one with the second | 10, all within three seeds | 0 | 0 |
| riscv-formal (69 checks) | 11 | 13 | 0 | 0 |
| Own properties (`props.sh --mutants`) | 19 | 13 | 13 | 0 |

`results/faults.txt` says for each fault which tests and checks reported it. The random programs miss
none of the 19 in the core, so the second generator that spec section 8.8 keeps in reserve (riscv-dv) is not needed.

**Faults that only cost time** are invisible to every layer that asks whether results are right. The directed tests find nine of the 13, all through the exact cycle counts of `p01_predict`.
The other four lose cycles in situations that this test does not have, for example in a redirect while two older requests still wait. Of the layers in the table only the properties of group `guess` find those: they say what the
fetch stage has to ask for in which cycle and what the buffer has to be told. The unit tests are not one of these layers.

**Faults of the predictor that the programs miss.** For three of them a prediction and the truth have to disagree in a special way: a jump that finds the entry of another one
(`btb_any_target`), a jump through a register that is repeated (`btb_jalr_guess`), and two addresses that agree in their low 14 bits (`btb_low_bits`). The 200 random programs do not hit any of these, the directed tests hit the first two. In the
proofs the buffer may answer anything, so there all three are ordinary.

The eight faults in the core that riscv-formal does not see are not a weakness of its solver, they are outside what it
asks. Five are in the entry to traps and interrupts (`mepc`, `mcause` and `mstatus.MPIE` on entry, an
instruction counted although it trapped, a store that executes although an interrupt took its place):
riscv-formal compares instructions with their definition, and has no check for what an interrupt does.
One makes FENCE.I an ordinary instruction, and riscv-formal has no notion of a stale fetched word. Two let the
fetch unit be redirected when it must not be, or twice; here the assertions in the RTL report it. This is
the reason for the project's own properties and for the lockstep comparison next to riscv-formal.

A first campaign had used 29 of the 69 checks and found 10 faults. The eleventh, stale words kept after
a redirect, is seen by `bus_imem`, which was not among them.
