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
- Of the cycles that taken transfers and wrong predictions still cost with 16 entries, about a third in CoreMark and on average are calls and returns through a register, which are not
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
| 3.4, interrupt latency | "Taken branch or jump in its first EX cycle" reads "instruction that EX redirects"; one that was predicted right belongs to the row of any other instruction. A CSR instruction in EX that is redirected keeps its own row: the larger number counts. The maximum of 7 cycles, with one-cycle memories and no multiply or divide in EX, stays (proven). |
| 4.3, over-fetch | section 5 above |
| 5.3, the rules for a request, `fetch_pc` and `head_pc` | section 3 above. There can be a place in the FIFO and no request: a hit behind a jumper that has not left ID |
| 5.1, 5.5, 5.8, and rows H7, H21, H22 and H25 of 5.10: which instructions redirect | section 4 above. Where these say "taken branch, JAL or JALR", read "instruction that EX redirects" |
| 6, what a squashed instruction can do | "It raises no redirect either, with one exception: a branch or jump directly behind a load or store" reads "an instruction that EX redirects directly behind a load or store". If a branch there reads a register that was never written, its entry in the buffer is unknown as well, and stays so in a four-state simulation. The rule for the start-up code that follows there covers this too. |
| 6, which flops are reset, and the check of their number | Tag and target of each entry have no reset, 20 bits for each. The valid bit says whether they mean anything, and it is reset. `scripts/comb_paths.py` counts them |
| 7, the list of modules | `rtl/rvp_btb.sv`, the buffer, instantiated only if `BTB_ENTRIES` is not 0 |

## 7. The core without the buffer is the core from before

Some results of this repository were made before the buffer existed, from the `rtl/` with the git id `daa8cb2881b1`: the layouts of FULL and TINY, the FPGA system,
the benchmark scores, FreeRTOS, and of the caches the speed, the FPGA build and the faults planted for the simulations. The simulations, the coverage and the planted faults of the core, and all proofs, were recorded again on the RTL that has it; each file names its own.
The older ones still count, because `scripts/btb_off.sh` proves with Yosys that with `BTB_ENTRIES` = 0 the FULL macro, also with one or two fetch entries, without M, and with a register file that has a reset, and the TINY system in both fetch depths are still the same circuits: every net that has a
name in both, among them what each register is loaded with, is the same function (`results/predictor/off.txt`). Three copies of the core with one change each, in the fetch stage, in EX and in a reset value, fail the same proof.
`MUL_STEP` was left at its default there; the file of the multiplier has not changed.

The function is the same, the gates are not: synthesis starts from another text and ends in another netlist. So what the buffer costs in clock and area is measured
against layouts and builds without a buffer from today's text, and not against the old ones (section 9).

## 8. How it is checked

A wrong prediction that is not undone changes what a program computes, so every check of results sees it once a program meets one, and the proofs cover the cases that no program meets. A buffer that predicts badly changes nothing
but the time, and most checks would not see that. So the two are checked in different ways.

**The core with any buffer.** For the proofs the buffer is replaced by a module whose answers are free (`formal/props/btb_oracle.sv`): in every cycle it may
claim a hit, or not, with any address. What is proven of the core then holds for every size and every content of the buffer, also for one with a fault.

| Check | What it says about the core with a buffer |
|---|---|
| `scripts/props.sh --configs btb` | All groups of [formal.md](formal.md) section 2, proven by induction: the instructions are executed in program order, none lost and none twice; each is the word at its PC and has the effect of the ISA model; the protocol of both interfaces; traps, CSRs, the interrupt latency of at most 7 cycles under the same conditions as without the buffer, and that the core never stops |
| `scripts/rvfi.sh --configs btb` | The riscv-formal checks of FULL, bounded, at the same depths |
| `scripts/comb_paths.sh` | No new path from an input to an output, no latch |
| `scripts/props.sh --configs btb --groups guess` | Predictions are used and learned from, by induction: EX redirects exactly in the cases of the table in section 4, and whether IF followed a prediction is worked out from the requests on the bus and the answers of the buffer, not from the core's own mark; the buffer hears of each instruction once and hears the truth; IF never waits when it could ask for the next word, and asks for the right one in the very cycle of a redirect or flush, unless an older request still waits |
| `scripts/cache_props.sh --groups fair_btb` | What the caches assume about the core: at most three data accesses while one fetch waits |

**The buffer.** `formal/props/btb_props.sv` compares it in all five sizes with a model of the table in section 2, by induction and with nothing assumed: when it hits,
which address it names, and that each entry is what the last writes made of it.

**Time.** `sw/directed/p01_predict.S` measures 61 calls of short routines and compares each with the exact number of cycles that sections 2 to 4 give: loops, chains of jumps, a jump behind an instruction that waits, a branch that changes its mind,
targets in another block, instructions of every kind that share an entry with a jump, but for those that trap, and FENCE.I. `scripts/predictor.py cycles` goes further: for 20 builds of eight programs (the 16 runs of section 1 and the four relaxed ones) it runs a model of the buffer
next to the core and demands that each of the gaps between two retired instructions is the one that the rules give. Only behind two right predictions in a row does it accept a gap with or without the one lost cycle; `p01_predict` has the exact cases.

**Traps.** `sw/directed/p02_predict_traps.S` has seven instructions that trap, and MRET, share an entry with a jump: IF goes on at a predicted
address behind them, and nothing of that may remain. The same with a load that fails directly ahead of such an instruction, so that the flush comes one cycle after
the wrong prediction was undone. Another jump is predicted to an address where there is no memory.

**Interrupts.** `sw/directed/p03_predict_irq.S` lets an interrupt arrive in each of 24 cycles around wrong predictions of six kinds and around a right one.

**A buffer that says anything.** Apart from a branch that is not taken this time, and from code that was changed, the real buffer is wrong only where two instructions share an entry and a tag. With 16 entries they are 16 KiB apart, and most test programs are
shorter than that. In the configuration `btbx` `tb/btb_random.sv` stands in for the buffer: it changes its answer in every cycle and names right, wrong, near and
impossible addresses. The directed tests, the random programs and riscv-tests run on it in lockstep with Spike.

**The other suites** that run with the buffer: the directed tests and random programs with 16 and with 4 entries, and with 16
riscv-tests, the compiled programs, resets in the middle of a run, and Verilator against Icarus cycle by cycle. The architecture tests and FreeRTOS have not been run with it. Coverage has bins of its own for the predictor (`results/coverage/btb.txt`), and 26 faults were planted in it, 13 of which only cost time:
the properties find all of them, the directed tests 21, riscv-formal 13 and the random programs 10 ([verification.md](verification.md) section 6).

## 9. What it brings

Cycles are simulated, clocks come from timing analysis of layouts and FPGA builds. Nothing here was measured on silicon or on a board, and the buffer is not in the layout that the README reports.

**Cycles** (`results/predictor/cycles.txt`). How many times fewer cycles the RTL needs than without a buffer, with one-cycle memories:

| Entries | Bits | CoreMark `-O2` | CoreMark tuned | Dhrystone `-O2` | Mean of 16 | Relaxed | Lowest of 20 |
|---|---|---|---|---|---|---|---|
| 4 | 88 | 1.113 | 1.084 | 1.004 | 1.066 | 1.048 | 1.000 |
| 8 | 176 | 1.130 | 1.104 | 1.017 | 1.076 | 1.060 | 1.004 |
| **16** | **352** | **1.142** | **1.117** | **1.022** | **1.085** | **1.076** | **1.009** |
| 32 | 704 | 1.148 | 1.121 | 1.030 | 1.087 | 1.098 | 1.017 |
| 64 | 1408 | 1.153 | 1.126 | 1.030 | 1.087 | 1.116 | 1.018 |

"Relaxed" is the mean of the four builds in which the linker turned calls into JAL (section 1). The last column is the lowest of all 20 builds.

With 16 entries a full CoreMark run scores 2.71 per MHz at `-O2` and 2.80 with tuned options, instead of 2.37 and 2.51 (`results/predictor/scores.txt`). The cycles for each instruction
fall from 1.458 to 1.277. Of the 74,209 taken transfers in the short `-O2` run 77.6 % are predicted right, 9.8 % go through a register, and 12.6 % are branches and JAL
that the buffer did not have, or had with another address. On top of that 5,043 branches were predicted taken and were not. None of the 20 builds needs more cycles than before, which is not a
law: with 4 tag bits Dhrystone did (section 1). The model of section 1 had said the same gains to within 0.001.

**Clock and area on sky130.** Eight layouts of each size, all asked for 14.5 ns and timed after routing at the slowest corner (`results/predictor/layouts_14.5ns.txt`). The eight have the same function. They differ in the order of the
source files and the names of the instances, and a little in the utilisation (43.75 to 45.5 %). The size, the clock and the members were fixed before the first of them was built.

| | Period needed in ns: median | Lowest and highest | Clock against no buffer | Cell area in µm², median |
|---|---|---|---|---|
| no buffer | 15.04 | 14.68 and 17.72 | | 179,306 |
| **16 entries** | **15.61** | 15.38 and 16.62 | **-3.7 %** | **200,955 (+12 %)** |
| 32 entries | 14.33 | 13.93 and 15.68 | +5.0 % | 220,226 (+23 %) |

- **16 entries cost about 4 % of the clock.** In six of the eight pairs the layout with the buffer needs 0.3 to 1.1 ns more. The rule of this project for a claim asks for ranges that are apart (spec section 9.1), and they are not, because
  in the other two pairs the layout without a buffer came out badly. The loss is counted here all the same.
- **The layouts do not show the table as the cause.** The branch decision, which comes last, selected the fetch address before as well. With the buffer it also chooses between the target and the next address in line, one more multiplexer
  on that path, and the slowest path into the fetch stage has 24 cells instead of 20. But paths that the buffer has no part in grew by as much, those into ID/EX from 20 to 24 and those into the timer from 20 to 23 (`groups_14.5ns.txt`).
  With 32 entries, which have the same multiplexer, the path stays at 20 cells, and the older text without a buffer has 24 there at 16 ns (`groups_16ns.txt`). The table itself is not at the limit.
- **Synthesis is a lottery with few tickets.** Eight orders of the files give only two different netlists for each size, going by the number of cells. Without a buffer the deepest path of the one takes 5.31 ns before layout and that of the other 6.65 ns
  (`results/full/depth.txt`), and the two layouts of the worse one need 2.7 ns more than the median of the others. The older text of the same circuit (section 7) is at 5.92 ns.
- **The larger table is not what makes 32 entries faster.** The logic is shorter also on paths where the buffer is not involved, which is the mapper's doing. In all eight of these layouts four buffers of the clock tree drive more capacitance
  than they may (`layouts_14.5ns.txt` names them), which happens in none of the others; the tree is built with the default settings of the tool. Slew violations occur with every size: in three of the eight layouts without a buffer, in three with 16 entries and in two with 32. Six of the eight meet 14.5 ns, so their periods are
  upper bounds. The violations could perhaps be repaired, but it was not tried, and the better clock is not counted as a gain.
- **At 16 ns**, the clock of the reported layout, the medians of five layouts are 15.57 ns without a buffer, 16.07 with 8 entries, 15.99 with 16 and 15.23 with 32 (`layouts_16ns.txt`). The older text of the same circuit without a buffer (section 7) needs 15.94 ns there. So the text alone
  makes a difference of 2.3 %, nearly as much as the 16 entries (2.6 %), and today's text is the faster one. Most of these layouts meet 16 ns. Then the flow stops
  repairing, and the periods are only upper bounds. This was the first comparison, and a review of it asked for the one above.

The areas are those of all standard cells with the tap and antenna cells, which [physical.md](physical.md) leaves out. The table stores 352 bits in flops, about 60 µm² for each bit with everything around it.

**A complete layout with 16 entries** (`results/predictor/signoff/`), with the settings of the reported one and the same 16 ns. It is free of violations: DRC, LVS, antenna, setup, hold, slew and capacitance. The slowest path
needs 15.93 ns, so 0.07 ns are left, against 0.18 ns in the reported layout. It differs from the first of the five at 16 ns above (15.92 ns) only in small details of the wiring, so it is no further sample. Its core area is 332,364 µm², 14 % more. The netlist is proven equal to the RTL as in [physical.md](physical.md) section 6, and 20 of 20 faults planted in it are found.
In gate-level simulation without delays it runs the directed tests, resets in the middle of a run, riscv-tests and a short CoreMark, 133 runs, with the pins of the RTL in every cycle. 132 more runs have unknown values in the memory, and none fails (`gates.txt`).
While it runs the piece of CoreMark on which the power of the reported layout was measured, it takes 17.6 mW instead of 14.9. It is done with it in 12 % less time, so the energy for the same instructions is 4 % higher.

**On the Artix-7** (Arty A7-35T, not run on a board). The whole FPGA system was built once at each of five clocks from 100 to 110 MHz for each size (`results/predictor/arty_a7_35_btb0.txt`, `arty_a7_35_btb16.txt` and `arty_a7_35_btb32.txt`):

| | Highest clock met | Shortest period that a build needs | LUTs and flops at 100 MHz |
|---|---|---|---|
| no buffer | 107.5 MHz | 9.16 ns | 3,353 and 2,164 |
| **16 entries** | 100 MHz | 9.25 ns | 3,439 and 2,228 |
| 32 entries | 102.5 MHz | 9.38 ns | 3,485 and 2,260 |

- **The clock met says little.** Without a buffer 102.5 and 105 MHz are missed and 107.5 is met with nothing to spare. Each clock has one placement, and that moves the result by more than a step. By the shortest period 16 entries cost 1 %.
- **The slowest path goes through what the buffer adds.** It ends in the fetch address in all ten builds with a buffer, eight times in the register behind the adder and twice at the address pins of the block RAM. But it mostly ends there without a buffer
  too, in nine of 15 builds, eight of them at the block RAM (ten of the 15 are of the older text). So the builds do not show that the buffer is the cause of the longer period.
- **The table is small.** With 16 entries the system has 86 LUTs and 64 flops more, so the 320 bits of tags and targets, which have no reset, are not in flops.

**Cycles and clock together** (`results/predictor/speed.txt`). Programs per second against the same core without a buffer, at the median clocks of the eight layouts:

| | CoreMark `-O2` | CoreMark tuned | Dhrystone `-O2` | Dhrystone tuned | Mean of 16 |
|---|---|---|---|---|---|
| **16 entries** | **1.100** | 1.076 | 0.985 | 0.972 | 1.045 |

- **CoreMark is faster at the median clocks.** In the worst pairing, the slowest of the layouts with the buffer against the fastest without, 1.009 is left at `-O2` and 0.99 in the tuned build. At the clock at which both complete layouts were signed off,
  the gain is that of the cycles, 1.142 and 1.117.
- **Eight of the 20 builds are slower**, by up to 3 %, the four of Dhrystone among them. Multiply, towers and vvadd in the tuned build have few taken transfers. Dhrystone spends most of them on calls and returns through a register, and in its relaxed
  builds also on calls that 16 entries do not hold. In the tuned median most taken branches are not predicted right.
- **The row for 32 entries** is in `speed.txt` only, because its clock is not counted as a gain. At an equal clock 32 entries bring 0.5 % more CoreMark at `-O2` than 16, for 10 % more cell area.
- **On the Artix-7** the shortest periods give 1.130 times for CoreMark `-O2` with 16 entries, and the highest clocks met, 100 against 107.5 MHz, give 1.062 times. One build at each clock does not say which of the two is nearer the truth.
- **Is it worth it?** 10 % more CoreMark at `-O2` and 8 % in the tuned build, for 12 % more cell area, the memories not counted. For code like Dhrystone it is not. That is why it is an option and not part of the reported core.

**Behind the caches** (`results/predictor/caches.txt`). With the caches of [cache.md](cache.md) the tuned CoreMark gains nearly as much: 1.110 times with a memory 20 cycles away and 1.093 times at 100 cycles, against 1.117 times with one-cycle memories. The rest of the time is spent
on misses, which the buffer does not change: at most four more in 2,391.

## 10. Limits

- **The programs are small.** CoreMark, Dhrystone and six kernels of up to a few kilobytes. A larger program has more branches than 16 entries hold, and nothing
  larger was measured here. In a reviewer's own model, which is not part of this repository, seven larger programs in one binary needed about 14 % fewer cycles, code that formats and parses text 8 %, and floating-point mathematics in software 2 %.
- **Returns and calls through a register are not predicted**, and no branch has a history: one that changes its mind every other time is predicted badly.
- **A target in another block of 16 KiB is not predicted.** The linker gives no help with that; a loop that happens to lie across such a border keeps its old cost.
- **The time of a program depends on its past.** The same routine takes different times depending on what the buffer holds. The bound on the interrupt latency does not change (7 cycles with one-cycle memories and no multiply or divide in EX, proven).
- **IF asks for words at more addresses than before**, so the rule about devices in section 5 is stricter.
- **What was tested most** is the size of 16. Sizes 4 to 64 have the measurements of cycles in lockstep with Spike, 4 also the directed and random programs. The proofs hold for every size.
- **TINY cannot have it.** It needs three fetch entries, and TINY has two. With its serial memory a predicted jump would still have to open a new address in the flash.
