# Formal verification

What is checked, with which tool, and what each result means. The plan is section 8.4 of
[`spec.md`](spec.md); the recorded runs are in [`../results/formal`](../results/formal).
State: milestone M1 (RV32I and FENCE.I, no CSRs, no interrupts, no multiply or divide).

Two words are used strictly:

- **Proven** means SBY's `prove` mode passed: the base case and the k-induction step, so the
  statement holds in every state reachable from reset, at any depth. k is given.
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
| `trap` | A word that is not an RV32I, FENCE or FENCE.I instruction never retires without a trap; for TINY that includes every use of `x16` to `x31` in a field the format has. Cause 2 is given to exactly those words. A trapping record writes no register. `rvfi_intr` marks exactly the record after a trap. FENCE and FENCE.I write nothing and go on at pc + 4; after FENCE.I everything is fetched again |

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

`formal/rvfi/*.cfg` and `wrapper.sv`, run by `scripts/rvfi.sh`; 56 checks per configuration.
Depth is the cycle at which the check looks, counted from reset. It leaves seven cycles after
the first possible record in `full` and `tiny2` and twelve in `tiny1`, enough for the pipeline
to be full of arbitrary instructions and for the memories to insert wait states.

| Check | Depth `full`, `tiny2` | Depth `tiny1` | Statement |
|---|---|---|---|
| `insn_*` (37) | 15 | 20 | Each RV32I instruction has the register, PC and memory effect of the ISA model, and traps exactly when the model says |
| `ill`, `fault` | 15 | 20 | The word 0 traps and changes nothing; a faulting access traps, writes nothing and reports its lanes |
| `reg`, `pc_fwd`, `pc_bwd`, `causal`, `unique` | 15 | 20 | Consistency between records; the first two are proven in section 2 |
| `bus_imem`, `bus_dmem` and fault variants | 15 | 20 | Records agree with the buses |
| `bus_dmem_io_*` (5) | 15 | 20 | Each load or store is one bus access, in order |
| `liveness` | 45 | 45 | An instruction that retires at cycle 12 has a successor by cycle 45 |
| `hang` | 40 | 40 | Something retires within 40 cycles |
| `cover` | 15 | 20 | The checked events are reachable |

One file of the framework, `rvfi_fault_check.sv`, does not parse at the pinned commit unless
`mcause` is on the trace port: an `else` branch stands on the wrong side of an `endif`.
`scripts/rvfi.py` swaps the two lines in its own copy and stops if the file is not the one the
correction was written for.

## 4. Can the checks fail?

- Each of 16 faults put into a copy of the RTL (`scripts/props.py`, `MUTANTS`) is found by the
  property group it is meant for, with a counterexample from reset
  (`results/formal/props_mutants.txt`). Examples: forwarding priority swapped, load-use hold
  removed, a discarded fetch kept, rule S1 without its error condition, `x16` accepted by RV32E.
- `bus_dmem_io_write_fault` found a real error in the trace port ([`bugs.md`](bugs.md), entry 1).
- A run counts only if its directory holds a PASS marker. FAIL, UNKNOWN, TIMEOUT, ERROR and a
  missing marker are failures, and so is a pass whose log has a Yosys warning about an
  undeclared name or an undriven wire.
- The number of statements in each elaborated property run is compared with a table in
  `scripts/props.py`, so none can disappear unnoticed.
- A depth above 255 is refused, because the framework's cycle counter stops there and the
  check would pass without looking.

## 5. What is not covered here

- What instructions compute is checked to the bounded depths of section 3 only, by comparison
  with riscv-formal's models, and in simulation against Spike.
- FENCE as an ordering instruction: the core makes one data access at a time and in order,
  which group `bus` proves; there is nothing further for FENCE to do.
- CSRs, trap state, interrupts (M3) and multiply/divide (M2).
