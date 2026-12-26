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
statement about the core. The configurations are in `sw/act4/`.

### 3.1 FULL

| Group | Tests | Milestone | Configuration |
|---|---|---|---|
| `I` | 39 | M1 | without CSRs: `include_priv_tests: False`, `STANDARD_SM_SUPPORTED` undefined. Labelled "configuration without CSRs" |
| `M`, `Zmmul` | 8 + 4 | M2 | the same |
| `Zicsr`, `Zifencei` | 6 + 1 | M3 | full machine-mode configuration |
| `Sm`, `Exceptions_Sm`, `Interrupts_Sm` | counted when generated | M3 | full machine-mode configuration |

All 39 tests of group `I` name only the extension `I` and `MXLEN` 32 as requirements; none is
excluded.

### 3.2 TINY (RV32E)

ACT4 contains 39 tests of group `E` (the instruction list of `I`, registers `x0` to `x15`),
and the Sail model runs RV32E. What is missing is the entry for an E base in the
configuration database (`riscv-udb` 0.1.0a0 has no `E.yaml`), so the framework's own command
line cannot select them.

Route (decided in M1): the project's driver `scripts/act4_e.py` calls the framework's
per-test build steps directly (signature build, Sail run, signature processing, self-checking
build) for the tests of group `E`. Only the selection step, which needs the database, is
replaced, by "every test in `tests/rv32e/E`". The tests, the macros, the reference model and
the self-checking ELF files are the framework's, unmodified. The results are labelled "ACT4
group E, built without the framework's selection step". This replaces the fallback to the
frozen ACT3 suite that spec 8.2 allows for; the ACT3 suite is not used unless this route
fails.

## 4. Unit tests

`scripts/unit.sh`, sources in `tb/unit`. Each runs under Verilator and under Icarus Verilog,
for every parameter combination listed.

| Test | Block | What it checks |
|---|---|---|
| `alu` | `rvp_alu` | every operation on all pairs of 12 corner values, every shift amount, 20,000 random pairs, against the language operators |
| `decode_*` | `rvp_decode` | 180,000 words per configuration (legal patterns with random fields, the same with one bit flipped, uniform random) against a table of whole 32-bit encodings; class, ALU operation, operand selection, immediates, register fields, illegal words, fetch errors; all four combinations of `RV32E` and `EXT_M` |
| `regfile_*` | `rvp_regfile` | random traffic against an array, write-through with its separate bypass data, `x0`, reset values with `RF_RESET` = 1 |
| `fetch_d*` | `rvp_fetch` | 240,000 cycles per depth in 12 phases of random ready, response, pop and redirect rates; every delivered instruction must have the expected PC, that address's word and its error bit; the protocol checker watches the interface; the delivery rate of spec 5.3 in the zero-wait phase |
