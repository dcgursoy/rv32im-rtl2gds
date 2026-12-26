# Formal verification

What is checked, with which tool, and what each result means. The plan is section 8.4 of
[`spec.md`](spec.md); the recorded runs are in [`../results/formal`](../results/formal).
State: milestone M2 (RV32IM and FENCE.I in `full`, RV32E in `tiny1` and `tiny2`; no CSRs, no
interrupts).

Two words are used strictly:

- **Proven** means SBY's `prove` mode passed, so the statement holds in every state reachable from
  reset, at any depth. The method is k-induction (base case and induction step, k is given) unless
  the text says property-directed reachability.
- **Bounded** means no counterexample exists at the cycle given as depth. It says nothing about
  states that take longer to reach.

Tools: SBY 0.72, Yosys and Boolector from the pinned OSS CAD Suite; riscv-formal at the pinned
commit (`scripts/versions.env`). The design is the unmodified RTL in three configurations:
`full` (FULL, FIFO depth 3), `tiny1` and `tiny2` (RV32E, FIFO depth 1 and 2).

## 1. Assumptions

In every run the instruction words, read data, request readiness, response times, error
responses and interrupt inputs are free. Reset is active in the first cycle only.

| Assumption | Where |
|---|---|
| A response comes only for an outstanding request (rules P4 and P5, `tb/bus_checker.sv`) | everywhere |
| A request waits at most two cycles and a response takes at most three | `liveness` and `hang` only |
| The checked instruction names only `x0` to `x15` | `insn_*` of `tiny1` and `tiny2` only |
| Every data address is I/O (selects the stricter rule, restricts nothing) | `bus_dmem_io_*` only |
| Memory answers one arbitrary, fixed address always with the same word, or always with an error | the property group `insn` only |

`scripts/rvfi.py` compares the generated files with rows two to four before it runs anything.

## 2. Proven by induction

`formal/props/core_props.sv`, run by `scripts/props.sh`. All groups are proven with k = 3 in
all three configurations, each in a few seconds (`results/formal/props.txt`).

| Group | Statement |
|---|---|
| `rtl` | Every assertion in the RTL and in the protocol checker. Both interfaces: a waiting request stays and does not change (P2), nothing is requested in reset (P8), never more than `FETCH_DEPTH` fetches and one data access outstanding. Fetch: the FIFO never overflows, each word enters it under the PC it was fetched from, the first instruction after a redirect has the target PC. Pipeline: a redirect and a commit flush never coincide, no data request is made while an older instruction can still flush, a commit flush never meets a pending access, EX never needs the result of a load in MEM, `x0` is never written |
| `reg` | Every record shows, for each register it reads, the value the last earlier record with that destination wrote (in TINY also the reset value). This is riscv-formal's `reg` check without a bound. Also: the operands EX uses are those values, and the value stored when an instruction leaves ID while WB writes its source register is the value written |
| `pc` | The first record has the PC `RESET_PC`; the PC of every later record is the next PC of the one before. Records are numbered without a gap. This is `pc_fwd` without a bound |
| `insn` | If memory answers an address always with the same word, every record with that PC shows that word; if it always answers with an error, every such record is a fetch fault. This is `bus_imem` and `bus_imem_fault` without a bound |
| `bus` | Rule S1: in the cycle after each data response there is a record that shows exactly that access (address, lanes, data, fault), and no other record shows an access. So each access belongs to exactly one record, in order, and no instruction that is squashed ever reaches the data bus |
| `trap` | A word that is not an RV32I, M (in `full` only), FENCE or FENCE.I instruction never retires without a trap; for TINY that includes every use of `x16` to `x31` in a field the format has. Cause 2 is given to exactly those words. A trapping record writes no register. `rvfi_intr` marks exactly the record after a trap. FENCE and FENCE.I write nothing and go on at pc + 4; after FENCE.I everything is fetched again |

The properties say that the core is consistent; they do not say what ADD computes. That is
what the `insn` checks below are for.

How the proofs close: the statements about records are not inductive by themselves, so the
module also states what each pipeline register holds in terms of program order (names starting
with `i_`). Those statements are asserted and proven together with the properties, not assumed.

`cover` runs in the same script show that the interesting cases are reachable, and give the
first step at which the n-th record can appear:

| Records | 1 | 2 | 3 | 4 | 5 | 6 |
|---|---|---|---|---|---|---|
| `full` | 8 | 9 | 10 | 11 | 12 | 13 |
| `tiny1` | 8 | 11 | 14 | 17 | 20 | 23 |
| `tiny2` | 8 | 9 | 11 | 12 | 14 | 15 |

## 3. Bounded checks with riscv-formal

`formal/rvfi/*.cfg` and `wrapper.sv`, run by `scripts/rvfi.sh`; 64 checks in `full`, 56 in each
TINY configuration.
Depth is the cycle at which the check looks, counted from reset. It leaves seven cycles after
the first possible record in `full` and `tiny2` and twelve in `tiny1`, enough for the pipeline
to be full of arbitrary instructions and for the memories to insert wait states.

| Check | Depth `full`, `tiny2` | Depth `tiny1` | Statement |
|---|---|---|---|
| `insn_*` of RV32I (37) | 15 | 20 | Each instruction has the register, PC and memory effect of the ISA model, and traps exactly when the model says |
| `insn_mul*` (4) | 20, `full` only | | The multiplies take the right operands and write the right register, with a substitute function for the product (below) |
| `insn_div*`, `insn_rem*` (4) | 50, `full` only | | The same for the divides. The first one can retire in cycle 42 |
| `ill`, `fault` | 15 | 20 | The word 0 traps and changes nothing; a faulting access traps, writes nothing and reports its lanes |
| `reg`, `pc_fwd`, `pc_bwd`, `causal`, `unique` | 15 | 20 | Consistency between records; the first two are proven in section 2 |
| `bus_imem`, `bus_dmem` and fault variants | 15 | 20 | Records agree with the buses |
| `bus_dmem_io_*` (5) | 15 | 20 | Each load or store is one bus access, in order |
| `liveness` | 75 in `full`, 45 in `tiny2` | 45 | An instruction that retires at cycle 12 has a successor by that cycle |
| `hang` | 60 in `full`, 40 in `tiny2` | 40 | Something retires within that many cycles |
| `cover` | 15 | 20 | The checked events are reachable |

One file of the framework, `rvfi_fault_check.sv`, does not parse at the pinned commit unless
`mcause` is on the trace port: an `else` branch stands on the wrong side of an `endif`.
`scripts/rvfi.py` swaps the two lines in its own copy and stops if the file is not the one the
correction was written for.

The M checks run with `RISCV_FORMAL_ALTOPS`: core and model replace the product or quotient by a
cheap function of the operands, because a solver cannot compare 32-bit multipliers in useful time.
The unit's timing is unchanged, so the 35 cycles of a divide are really there. What these checks
do not say, namely that the product and the quotient are right, is section 4.

## 4. The multiply/divide unit

`scripts/muldiv_eq.sh`, results in `results/formal/muldiv.txt`. Three things are shown about
`rvp_muldiv` alone.

- **Arithmetic at 8 bits: proven**, for `MUL_STEP` = 1, 2, 4 and 8. Operands, the cycle in which the
  finished instruction leaves EX and commit flushes in any cycle are free. Every operation that
  completes, after any history of completed and aborted ones, has the right result and takes
  exactly the number of cycles of spec 5.11. Each run fixes one multiply operation or allows the
  four divides; sequences that mix them are left to simulation. Induction with k above the length of
  the operation; the high products with `MUL_STEP` = 8 by property-directed reachability (`pdr`).
- **The reference is right: enumerated.** The proof compares with `formal/muldiv/muldiv_ref.sv`,
  where a product is the sum of the products of the multiplicand with each digit. A simulation over
  all 2^16 operand pairs of all eight operations shows that this module equals `*`, `/` and `%`
  with the special cases of spec 3.1. Without this split a run takes ten times as long.
- **Handshake at 32 bits: proven**, for all six values of `MUL_STEP`: the unit is busy exactly while
  its instruction is in EX, is done after exactly 1 + 32 / `MUL_STEP` or 35 cycles, stays done until
  the instruction leaves, and is idle after a commit flush.

The arithmetic of the 32-bit unit is **not proven**. It is the same RTL with another parameter, and
it is tested: corner values and random operands against the operators in the unit test, `rv32um`, the
architecture tests and the random programs against Spike.

## 5. Can the checks fail?

- Each of 18 faults put into a copy of the RTL (`scripts/props.py`, `MUTANTS`) is found by the
  property group it is meant for, with a counterexample from reset
  (`results/formal/props_mutants.txt`). Examples: forwarding priority swapped, load-use hold
  removed, a discarded fetch kept, rule S1 without its error condition, `x16` accepted by RV32E.
- Each of 5 faults put into a copy of `rvp_muldiv` is found by the equivalence check
  (`results/formal/muldiv.txt`, last rows).
- `bus_dmem_io_write_fault` found a real error in the trace port ([`bugs.md`](bugs.md), entry 1).
- A run counts only if its directory holds a PASS marker. FAIL, UNKNOWN, TIMEOUT, ERROR and a
  missing marker are failures, and so is a pass whose log has a Yosys warning about an
  undeclared name or an undriven wire.
- The number of statements in each elaborated property run is compared with a table in
  `scripts/props.py`, so none can disappear unnoticed.
- A depth above 255 is refused, because the framework's cycle counter stops there and the
  check would pass without looking.

## 6. What is not covered here

- What instructions compute is checked to the bounded depths of section 3 only, by comparison
  with riscv-formal's models, and in simulation against Spike.
- FENCE as an ordering instruction: the core makes one data access at a time and in order,
  which group `bus` proves; there is nothing further for FENCE to do.
- CSRs, trap state and interrupts (M3).
