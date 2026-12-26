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
in the suite's own `Makefrag`. In M1 and M2 the tests are assembled with the project's start-up
header `sw/riscv-tests/m1/riscv_test.h`, because the stock one needs CSRs, `mret` and `ecall`;
results from it are labelled "modified environment". From M3 on the stock environment is used.
No test of this suite applies to TINY: the stock environment and the test macros use `x16` to
`x31` (spec 8.2).

### 2.1 `rv32ui` (first run in M1)

| Tests | Status | Reason |
|---|---|---|
| `simple`; `add` `addi` `and` `andi` `auipc` `lui` `or` `ori` `sll` `slli` `slt` `slti` `sltiu` `sltu` `sra` `srai` `srl` `srli` `sub` `xor` `xori`; `beq` `bge` `bgeu` `blt` `bltu` `bne` `jal` `jalr`; `lb` `lbu` `lh` `lhu` `lw` `sb` `sh` `sw` `ld_st` `st_ld`; `fence` `fence_i` (41 tests) | applicable | none of the sources uses a CSR, a trap or a misaligned access |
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
| `csr` `mcsr` `illegal` `ma_fetch` `ma_addr` `scall` `sbreak` `shamt` `lw-misaligned` `lh-misaligned` `sh-misaligned` `sw-misaligned` `instret_overflow` | to be settled by reading each source at the start of M3, before the first run | several contain optional parts for supervisor mode or the C extension that they skip by probing |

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
| `I` | 39 | M1 | without CSRs: `include_priv_tests: False`, `STANDARD_SM_SUPPORTED` undefined. Labelled "configuration without CSRs" |
| `M`, `Zmmul` | 8 + 4 | M2 | the same |
| `Zifencei` | 1 | M1 | without CSRs |
| `Zicsr` | 6 | M3 | full machine-mode configuration |
| `Sm`, `Exceptions_Sm`, `Interrupts_Sm` | counted when generated | M3 | full machine-mode configuration |

Result in M1: 40 tests, 80 runs, 0 failed.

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
| `decode_*` | `rvp_decode` | 180,000 words per configuration (legal patterns with random fields, the same with one bit flipped, uniform random) against a table of whole 32-bit encodings; class, ALU operation, operand selection, immediates, register fields, illegal words, fetch errors; all four combinations of `RV32E` and `EXT_M` |
| `regfile_*` | `rvp_regfile` | random traffic against an array, write-through with its separate bypass data, `x0`, reset values with `RF_RESET` = 1 |
| `fetch_d*` | `rvp_fetch` | 240,000 cycles per depth in 12 phases of random ready, response, pop and redirect rates; every delivered instruction must have the expected PC, that address's word and its error bit; the protocol checker watches the interface; the delivery rate of spec 5.3 in the zero-wait phase |

## 5. Simulation of `rvp_core`

`scripts/sim.sh` builds and runs everything in this section; `scripts/sim.sh -h` lists the
commands. The testbench is `tb/tb_top.sv`. In every run the protocol checkers sit on both
interfaces, the bus scoreboard matches bus transfers with retired instructions, and the RTL
assertions are on. Under Verilator every retired instruction is compared with Spike
(`tb/lockstep.cc`); Icarus Verilog runs check themselves, with unknown values on every input
the core has to ignore.

Configurations:

| Name | Parameters | Role |
|---|---|---|
| `full` | RV32I, `FETCH_DEPTH` 3, `RESET_PC` 0x8000_0000 | FULL (without M until milestone M2) |
| `tiny1`, `tiny2` | RV32E, `FETCH_DEPTH` 1 and 2, `RF_RESET` 1, `RESET_PC` 0 | TINY |
| `full_d1`, `full_d2`, `full_rst`, `tiny1_nrst` | one parameter changed | the parameter sweep of spec 8.2 |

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
| `h07_redirect` | H7, H22 | all branches at the signed and unsigned corners, link values, offset range |
| `h11_back_to_back` | H11, H19 | sub-word access to every lane, partial overwrites |
| `h12_suppressed_access` | H12 | stores behind every kind of flush leave memory alone |
| `h14_fence_i` | H14 (FENCE.I) | code patched in the instruction behind the FENCE.I and in each of the next slots |
| `h15_exceptions` | H15 | every cause that exists in M1, 16 to 20 illegal encodings, priorities, wrong-path faults |
| `h20_x0` | H20 | results, loads and links to `x0` read by the next instructions |
| `h21_transfer_behind_flush` | H21, H25 | a taken transfer behind an access that faults |
| `h26_fetch` | H25, H26 | dense transfers at every fill level of the FIFO |

Memory modes: `zero` (with the cycle costs of spec 5.14 checked between markers), `random`
with four seeds, `slow`, three fixed delays (`fix12`, `fix03`, `fix21`: ready and response
delay in cycles), and `dslow` (zero-wait instruction side, slow data side).

Rule for the hazard rows: every row a test names has to occur in its zero-wait run, unless the
table in spec 8.2 says it cannot, and in at least one of its runs with wait states. A row that
occurs where the table says it cannot is reported as an error too.

### 5.2 Constrained-random programs

`scripts/gen_random.py` (spec 8.3) writes the programs; its header explains how they are kept
terminating and inside their own memory. Each program runs under five memory timings: both
sides zero-wait, both random, only one side random (each way), and the slow data side. The M1
profile has no SYSTEM instructions. Traps are deliberate: illegal words, misaligned and
unmapped data addresses, misaligned and unmapped jump targets.

### 5.3 Checks of the checkers and of the trace port

| Command | What it shows |
|---|---|
| `sim.sh inject` | the result of one record is corrupted on its way to the lockstep checker, for 20 records; the run has to stop at exactly that record |
| `sim.sh xsim` | random programs give the same retirement log, cycle by cycle, under Verilator and under Icarus Verilog, where uninitialised and ignored values are unknown |
| `sim.sh pins` | all output pins behave the same, cycle by cycle, in builds with and without the trace port |
