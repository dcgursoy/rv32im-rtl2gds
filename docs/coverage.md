# Coverage

`scripts/coverage.sh` runs the regression with counters and reports what it never reached. It
builds each configuration with Verilator's line, branch, expression and toggle counters and with
the functional bins of `tb/func_cover.cc`, runs the directed tests in every memory mode, random
programs with fixed seeds and, on FULL, riscv-tests, and adds the counts of `rvp_full_top` and of
`rvp_core` alone. The programs are those of the normal regression, the random ones with seeds 1 to 40 instead of 1 to 200. They
run under Verilator only, with the comparison with Spike and the checks of the testbench, but without the assertions
inside the RTL, which would be counted as code. A test that fails there fails here. Every one of these programs also runs with the assertions in the normal
regression. Not included, because they are not simulations of the whole core or are
run without counters: unit tests, architecture tests, compiled benchmarks, formal checks.

Results: `results/coverage/full.txt`, `tiny1.txt`, `tiny2.txt` and `btb.txt` (FULL with a branch target buffer of
16 entries, [predictor.md](predictor.md)), with the count of every functional bin.

## What counts as covered

- **Code.** Every point of the design files, the same point in several instances once. The trace
  port is left out: it is not design. A point is covered if it was reached once.
- **Functional.** 1,022 named bins on FULL, 1,096 with the target buffer, 817 and 820 on the two TINY configurations. The list is
  the function `plan` in `scripts/coverage.py`; the bins of the predictor are in `tb/predict_cover.sv`:

| Group | Bins |
|---|---|
| `insn` | every instruction retired |
| `value` | every register and immediate operation and every branch with the operands 0, 1, -1, the largest, the smallest and any other value |
| `branch`, `lane`, `shift`, `divide` | taken, not taken, forwards, backwards, equal operands; every byte lane of every access size; shift by 0, 1, 31; division by zero and the overflow |
| `fwd` | for every operand of every instruction that reads one: from the register file, through the write-through bypass, from WB, from MEM |
| `csr` | reads and writes of every CSR |
| `trap` | every cause, with the instruction it belongs to; with interrupts enabled and disabled |
| `irq` | each source: what EX and MEM were doing when it became visible, what kind of instruction it displaced; requests withdrawn in each phase |
| `wait` | each reason to wait, alone and in every pair |
| `flow` | redirects and flushes next to each other |
| `pair`, `abort` | a data access behind another one, with and without an error; a multiply or divide dropped in its first, a middle and its last cycle, and the kind of the next one |
| `row`, `latency` | the rows of the hazard table (spec 5.10) and of the interrupt latency table (3.4) |
| `predict` | with the buffer only: every transfer taken and not taken, each predicted and not; the right and a wrong address; every other kind of instruction taken for a jump; a wrong prediction next to a flush or an interrupt |
| `follow` | how the fetch stage gets to a predicted address: where the jumping instruction is at that time, a target request that waits, a hit that may not be used, a target that is an error |
| `table` | every case of the write rule of the buffer, with the state the entry was in |

A bin that is hit and not planned is an error, so a misspelt name cannot hide a hole.

## Holes

A hole needs a row in `docs/coverage_holes.tsv` that says why it cannot be reached; the script
fails on a hole without a row and on a row without a hole. Three classes are allowed:

- **exclusive by construction**: two conditions that the design cannot have at the same time;
- **constant by design**: a bit that the specification fixes, such as the unused bits of a CSR
  view or the low bits of a fetch address;
- **parameter of this configuration**: logic for a parameter value the configuration does not
  have. The other configurations reach it.

A hole that can be reached is not explained, it is closed with a test. The first run found some:
interrupts that displace ECALL, EBREAK, an illegal word, a fetch error or MRET (now
`h16_irq_displace`), a multiply or divide dropped in its very last cycle and followed by one of
the other kind (`h24_muldiv_abort`), misaligned targets for every type of branch
(`h15_exceptions`), backward branches of every type in RV32E (`h07_redirect`), and operand corners
that only luck reached (`corner_values`). None of these tests found a bug.

With the target buffer the first run missed 14 of the new bins. Three are explained: they need a write to an entry that another instruction has taken
over in the meantime. Nine were real holes: no trap and no MRET had been taken for a jump, no predicted address had been an error, and no JAL or JALR had
shared an entry with a jump. `p02_predict_traps` and more cases in `p01_predict` reach them. The last two asked for the impossible, a wrong prediction
undone in the very cycle in which WB flushes or takes an interrupt. They became three bins about the cycles next to it. These tests found no bug either.

In the three configurations without the buffer the logic that follows a prediction never moves: 277 points in each, 266 of them a bit that never rises or never falls. They are
explained as a parameter of the configuration, and `btb` reaches all of them.

Full coverage of the bins says that the situations occurred while the checkers were looking. It
does not say that the checkers would notice a fault there; that question is asked by the seeded
faults (`docs/verification.md`).
