# Branch prediction

The core of [spec.md](spec.md) fetches in a straight line and finds out in EX that a branch or jump is taken. The two
instructions behind it are then thrown away. In CoreMark that is 17.6 % of the cycles (`results/bench/cpi.txt`). This document
specifies an optional branch target buffer in the fetch stage. The parameter `BTB_ENTRIES` of `rvp_core` and `rvp_full_top` sets its size;
0, the default, is the core without it (section 7).

## 1. What was chosen, and why

The choice was made with a model before there was RTL (`scripts/predictor.py choice`, `results/predictor/choice.txt`; the file was
made again later, on the RTL of today with the buffer left out, with the same numbers). The model replays the
instructions that the core retired in CoreMark, Dhrystone and six small programs, each compiled in two ways. Without a predictor it
gives exactly the measured cycles of every run. The table shows how many times faster each run gets. "Mean" is the geometric mean of the 16
runs, "relaxed" that of CoreMark and Dhrystone in builds where the linker turns calls through a register into JAL.

| Predictor | Bits | CoreMark `-O2` | Mean | Relaxed |
|---|---|---|---|---|
| JAL redirected in ID | 0 | 1.010 | 1.008 | 1.025 |
| JAL and backward branches redirected in ID | 0 | 1.072 | 1.029 | 1.048 |
| 256 counters of 2 bits, redirect in ID, JAL too | 512 | 1.083 | 1.039 | 1.067 |
| Buffer read in IF, 16 entries, whole tags and targets | 928 | 1.142 | 1.085 | 1.076 |
| **The same with 8 tag bits and 12 target bits** | **352** | 1.142 | 1.085 | 1.076 |
| 8 entries | 176 | 1.130 | 1.076 | 1.060 |
| 32 entries | 704 | 1.149 | 1.087 | 1.099 |
| 16 entries, and JAL redirected in ID | 352 | 1.145 | 1.087 | 1.096 |
| Every branch and JAL predicted right | | 1.188 | 1.147 | 1.150 |
| Every transfer predicted right, returns too | | 1.213 | 1.177 | 1.199 |

- A redirect from ID still loses a cycle for each taken transfer. A buffer that is read in IF loses none, so it wins although it holds few branches.
- The bits are those of the storage. The fetch stage needs 34 flops more, whatever the size (section 3).
- Short tags and targets are enough because the prediction is only a hint: EX compares it with the truth, and a wrong hint costs time and never
  a wrong result. With 4 tag bits some instructions are taken for branches that they are not, and Dhrystone becomes slower than without a buffer.
- With 16 entries most loops of these programs fit. 32 bring little more here, and more where the calls are JAL. The size is a parameter.
- JAL redirected in ID on top of the buffer would bring a little more for no storage. It is not built: the fetch
  address would get a third source, the adder in ID, which comes late in the cycle.
- Of the cycles that taken transfers still cost with 16 entries, about a third in CoreMark and on average are calls and returns through a register, which are not
  predicted (section 2). The rest are branches and JAL that the buffer has lost or predicts wrongly. In Dhrystone it is the other way round: 88 % are calls and
  returns through a register, and the buffer gains 1 to 2 %.

## 2. The target buffer (`rvp_btb`)

`BTB_ENTRIES` is 0 or a power of two from 4 to 64. With `N` entries and `I` = log2 `N`, an instruction at address `A` belongs to the
entry with the number `(A + 4)[2 +: I]`. An entry has:

| Field | Bits | Meaning |
|---|---|---|
| valid | 1 | predict a taken transfer |
| strong | 1 | the last prediction of this entry was right |
| tag | 8 | `(A + 4)[2 + I +: 8]` |
| target | 12 | bits 13:2 of the target |

`A + 4` and not `A`, because that is what IF has in a register when it needs the prediction. The predicted address takes bits 31:14 from
`A + 4`. A target is *near* if its bits 31:14 are those of `A + 4`, that is, if it lies in the same block of 16 KiB. Only near targets can be
predicted, and only they are entered.

- **Reset** clears valid and strong.
- **Read**, combinational: the address `S` in, hit and predicted address out. Hit means valid and equal tag. A read sees the entries as they were
  before a write in the same cycle.
- **Write**, at the end of the first cycle in EX of an instruction that is not a carrier in ID/EX, not FENCE.I or MRET, and not behind a flush-class
  instruction in MEM or WB. "Predicted" means that IF went on at a predicted address behind it.

  | Case | Entry of the instruction |
  |---|---|
  | Branch taken or JAL, target aligned, predicted right | strong = 1 |
  | Branch taken or JAL, target aligned and near, not predicted or with a wrong address | if strong, strong = 0; otherwise valid = 1 with the new tag and target |
  | Everything else that was predicted | if strong, strong = 0; otherwise valid = 0 |
  | Everything else | unchanged |

  An instruction that becomes a carrier in this very cycle (a misaligned address) counts as "everything else".

JALR is never entered. A return goes to another address each time. A call through a register mostly does not, but to know that the prediction was right EX would
have to compare the sum of a forwarded register and an offset before it can decide about the redirect. FENCE.I does not clear the buffer; there is no need, since
every hint is checked.

## 3. IF with the buffer

The buffer needs `FETCH_DEPTH` = 3; with `BTB_ENTRIES` not 0 another depth is refused. New state in `rvp_fetch`, all 0 after reset:

- `follow`: a request that is kept has been transferred, and no kept request behind it. `fetch_pc` is then its address + 4. It is looked at only while no request
  is held; if one is, the successor has been chosen already and waits for ready.
- `jump`, `jump_head`, `jump_pc`: one kept instruction, called the jumper, is followed by the predicted address `jump_pc` and not by its own address + 4.
  `jump_head` is 1 if it is the next to leave ID, and 0 if one other instruction is before it. There are never two: a request needs a free place among three.
- `jumped`: an instruction left ID at the last clock edge, and it was the jumper. In every other cycle it is 0. EX looks at it in the first cycle of an instruction only,
  which is that cycle.

Rules, in addition to those of spec section 5.3:

- **fetch_pc.** When a kept request is transferred, `fetch_pc` becomes the address *of that request* + 4. While a request for a predicted address waits for ready,
  `fetch_pc` is still the jumper's own address + 4.
- **Lookup.** The buffer is read with `fetch_pc`, a register. The result means something only while `follow` is 1.
- **Prediction.** In a cycle without a redirect and without a held request, in which a new request may be presented and `follow` is 1: if the
  buffer hits and `jump` is 0, the request goes to the predicted address, and the youngest kept instruction becomes the jumper. If the buffer hits and
  `jump` is 1, no request is presented in this cycle. Otherwise the request goes to `fetch_pc`.
- A request that has been presented is not changed any more (rule P2), whatever the buffer says later.
- **Head.** When the jumper leaves ID, `head_pc` becomes `jump_pc`, `jumped` becomes 1 and `jump` 0. If an instruction leaves ID in the very cycle in which it becomes the jumper,
  the same happens with the address predicted in that cycle, and `jump` stays 0. For every other instruction `head_pc` advances by 4 and `jumped` is 0.
- `jump` is a register, and the prediction looks at the register: that the jumper leaves ID now frees the place for the next cycle only. The request outputs do not depend on
  whether ID advances, and are still functions of registers and of the two redirects (spec section 4.6).
- **Redirect** clears `jump`, and `follow` unless the target is transferred in the same cycle.

An instruction never leaves ID before its successor has been chosen: it is then the only kept one, everything discarded has been answered because responses come
in order, and an older jumper has already left, so nothing keeps the request back.

## 4. EX with the buffer

In the first cycle that an instruction spends in EX, `head_pc` is the address at which IF went on behind it. EX compares that with the truth.

| Instruction in EX, first cycle, not behind a flush-class instruction | Right address | Redirect |
|---|---|---|
| Branch taken or JAL, target aligned | target | unless `jumped` is 1 and `head_pc` is the target |
| JALR, target aligned | target | always |
| Taken with a misaligned target | none, it becomes a carrier | never |
| Carrier in ID/EX, FENCE.I, MRET | decided in WB | never |
| Everything else, also a load or store with a misaligned address | own address + 4 | if `jumped` is 1 |

As before the redirect is raised once, in the first cycle, and squashes ID and IF.

Costs with one-cycle memories: a wrong prediction loses two cycles. Behind a multiply, a divide, a CSR instruction, FENCE.I or MRET it loses nothing, because the next
instruction has to wait there for longer anyway (a multiply waits 32 / `MUL_STEP` cycles; with `MUL_STEP` = 32 that is one, and a wrong prediction loses the other). Behind a load the wait for its value is over within the two cycles. A transfer predicted right loses none, or one if the instruction before it was predicted
right too and is still in ID: there is one register for a predicted address. Behind the transfer that waited it is free again, so a chain of two or three
jumps loses one cycle and one of four or five loses two, and a jump to itself takes 3 cycles for 2 rounds. In CoreMark this happens
once in about 2,900 cycles.

## 5. What it means for the memory

A fetch address may now be one that no instruction of the program ever names, made from old target bits. Without the
buffer, over-fetch reaches only a few words beyond a transfer (spec section 4.3), and a register with a read side effect could stand behind the last instruction at that
distance. **With the buffer no distance is promised.** One prediction stays in the 16 KiB block of the address behind the instruction. But the words found there are looked up
as well, and each step can go on into the next block until EX or WB sets the path right. In the reviews the core fetched from the third block behind the last one that held
instructions. So a device with read side effects has to answer every instruction fetch with an error, wherever it lies. The core has an interface of its own for
fetches, and the caches mark them on the bus (`ARPROT[2]`). As before, every address must get an answer, and the number of outstanding requests does not
change. A slow answer to a wrong prediction delays the right path, because responses come in order.

## 6. What changes in the specification when it is on

| Section of spec.md | Change |
|---|---|
| 1.2 and 5.14, cycles | 2 for each redirect instead of 2 for each taken transfer, with the exceptions of section 4, and the 1 named there |
| 3.4, interrupt latency | "Taken branch or jump in its first EX cycle" reads "instruction that EX redirects"; one that was predicted right belongs to the row of any other instruction. A CSR instruction in EX that is redirected keeps its own row: the larger number counts. The maximum of 7 cycles stays (proven). |
| 4.3, over-fetch | section 5 above |
| 5.3, the rules for a request, `fetch_pc` and `head_pc` | section 3 above. There can be a place in the FIFO and no request: a hit behind a jumper that has not left ID |
| 5.1, 5.5, 5.8, and rows H7, H21, H22 and H25 of 5.10: which instructions redirect | section 4 above. Where these say "taken branch, JAL or JALR", read "instruction that EX redirects" |
| 6, what a squashed instruction can do | "It raises no redirect either, with one exception: a branch or jump directly behind a load or store" reads "an instruction that EX redirects directly behind a load or store". If a branch there reads a register that was never written, its entry in the buffer is unknown as well, and stays so in a four-state simulation. The rule for the start-up code that follows there covers this too. |
| 6, which flops are reset, and the check of their number | Tag and target of each entry have no reset, 20 bits for each. The valid bit says whether they mean anything, and it is reset. `scripts/comb_paths.py` counts them |
| 7, the list of modules | `rtl/rvp_btb.sv`, the buffer, instantiated only if `BTB_ENTRIES` is not 0 |

## 7. The core without the buffer is the core from before

The results of this repository outside `results/predictor/` (layout, proofs, coverage, benchmark scores) were made before the buffer existed, from the `rtl/` with the
git id `daa8cb2881b1`. `scripts/btb_off.sh` proves with Yosys that with `BTB_ENTRIES` = 0 the FULL macro, also with the other parameters that are tested, and the TINY system in both fetch depths are still the same circuits: every net that has a
name in both, among them what each register is loaded with, is the same function (`results/predictor/off.txt`). Three copies of the core with one change each, in the fetch stage, in EX and in a reset value, fail the same proof.

## 8. How it is checked

A wrong prediction that is not undone changes what a program computes, and every check of the core would see it. A buffer that predicts badly changes nothing
but the time, and most checks would not. So the two are checked in different ways.

**The core with any buffer.** For the proofs the buffer is replaced by a module whose answers are free (`formal/props/btb_oracle.sv`): in every cycle it may
claim a hit, or not, with any address. What is proven of the core then holds for every size and every content of the buffer, also for one with a fault.

| Check | What it says about the core with a buffer |
|---|---|
| `scripts/props.sh --configs btb` | All groups of [formal.md](formal.md) section 2, proven by induction: the instructions are executed in program order, none lost and none twice; each is the word at its PC and has the effect of the ISA model; the protocol of both interfaces; traps, CSRs, the interrupt latency of at most 7 cycles, and that the core never stops |
| `scripts/rvfi.sh --configs btb` | The riscv-formal checks of FULL, bounded, at the same depths |
| `scripts/comb_paths.sh` | No new path from an input to an output, no latch |
| `scripts/props.sh --configs btb --groups guess` | Predictions are used and learned from, by induction: EX redirects exactly when IF went somewhere else than the instruction, and where IF went is read from the requests on the bus; the buffer hears of each instruction once and hears the truth; IF never waits when it could ask for the next word, and asks for the right one in the very cycle of a redirect or flush, unless an older request still waits |
| `scripts/cache_props.sh --groups fair_btb` | What the caches assume about the core: at most three data accesses while one fetch waits |

**The buffer.** `formal/props/btb_props.sv` compares it in all five sizes with a model of the table in section 2, by induction and with nothing assumed: when it hits,
which address it names, and that each entry is what the last writes made of it.

**Time.** `sw/directed/p01_predict.S` measures 61 calls of short routines and compares each with the exact number of cycles that sections 2 to 4 give: loops, chains of jumps, a jump behind an instruction that waits, a branch that changes its mind,
targets in another block, instructions of every kind that share an entry with a jump, but for those that trap, and FENCE.I. `scripts/predictor.py cycles` goes further: for 20 compiled programs it runs a model of the buffer
next to the core and demands that each of the gaps between two retired instructions is the one that the rules give.

**Traps.** `sw/directed/p02_predict_traps.S` has seven instructions that trap, and MRET, share an entry with a jump: IF goes on at a predicted
address behind them, and nothing of that may remain. The same with a load that fails directly ahead of such an instruction, so that the flush comes one cycle after
the wrong prediction was undone. Another jump is predicted to an address where there is no memory.

**Interrupts.** `sw/directed/p03_predict_irq.S` lets an interrupt arrive in each of 24 cycles around wrong predictions of six kinds and around a right one.

**A buffer that says anything.** The real buffer is wrong only where two instructions share an entry and a tag. With 16 entries they are 16 KiB apart, and most test programs are
shorter than that. In the configuration `btbx` `tb/btb_random.sv` stands in for the buffer: it changes its answer in every cycle and names right, wrong, near and
impossible addresses. The directed tests, the random programs and riscv-tests run on it in lockstep with Spike.

**Everything else** runs with the buffer as it does without: the directed tests, random programs with 16 and with 4 entries,
riscv-tests, the compiled programs, resets in the middle of a run, and Verilator against Icarus cycle by cycle. Coverage has bins of its own for the predictor (`results/coverage/btb.txt`), and 26 faults were planted in it
([verification.md](verification.md) section 6).
