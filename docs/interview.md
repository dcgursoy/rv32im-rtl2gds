# Interview notes

The main design tradeoffs, then twenty-four questions a reviewer is likely to ask, with short answers and
the place where the detail or the evidence is. Section numbers without a file name are those of
[spec.md](spec.md). Every number comes from `results/` or from the document named next to it.

## The project in one minute

A five-stage, in-order RV32IM core in SystemVerilog with machine-mode CSRs, precise traps and the three
machine interrupts, written from scratch. One code base gives two designs: FULL, a standalone macro on
sky130, and TINY, an RV32E system that runs from a serial flash and is sized for 12 tiles of a Tiny
Tapeout shuttle on IHP's 130 nm process. The retired instructions are compared with Spike one by one, the core is
checked with riscv-formal, and most of its behaviour is proven by induction. The layout reports then
drove changes to the RTL.

**The idea to start from:** only the last stage, WB, changes architectural state. Everything earlier is
undone by clearing valid bits. The one exception is a data request, which leaves from EX, and rule S1
(section 5.8) makes sure that it is never speculative. Precise traps, interrupts, bus errors and most of
the proofs follow from that.

## Main tradeoffs

| Choice | What it gives | What it costs | Rejected alternative |
|---|---|---|---|
| Commit in WB only | One place for registers, CSRs and traps; no undo logic | A trap costs 4 cycles, whichever stage found it | Commit CSRs in EX: CSR forwarding, and hazards against older faults |
| Data request from EX, never speculative | One access per cycle, one bubble after a load, precise bus errors, safe device registers | A combinational path from the data response to the next request (section 4.6) | Request from MEM: registered outputs, two bubbles after a load |
| CSR instructions hold decode | No CSR forwarding; interrupts are judged on settled state | 3 cycles per CSR instruction | Flush behind every CSR write: 4 cycles and a refetch |
| An interrupt becomes a carrier in decode | The displaced instruction has done nothing yet, so there is nothing to cancel | The cause is fixed 3 cycles before entry; the input may drop in between | Take it at commit: a younger access may already be on the bus |
| Branches resolved in EX; prediction only as an option | One redirect source, small | 2 cycles per taken transfer without the option (question 24) | Resolve in ID: a register read and forwarding in front of the comparison, and one more stall |
| Rigid stalls | The distance between producer and consumer is a fixed number of stages, which makes forwarding easy to argue about | A bubble is not squeezed out while a memory waits | Elastic stages |
| Three-entry fetch FIFO | One instruction per cycle although the request depends on registers only | One more entry of 33 flops | Two entries and a request that looks at whether decode takes one: the stall logic ends up in front of the address pins |
| Multiplier with 8 bits per cycle, divider with one | 5 and 35 cycles, the same for all operands | A small divide is as slow as a large one | Single-cycle multiplier: large, and the slowest path |
| Register file of flops | Ordinary timing, ordinary formal, no macro | 992 flops; with their write logic about 20 % of the cell area | Latches or a RAM macro |

## Architecture and RTL

### 1. Walk me through a load followed by an instruction that uses its result.

The load computes its address in EX and presents the request there. It moves to MEM in the cycle the
memory accepts it. The memory answers in the next cycle at the earliest; MEM selects the byte lanes,
extends the sign and stores the value in the MEM/WB register. A consumer directly behind the load is held
in decode for one cycle, so it enters EX just when the load enters WB and takes the value from the MEM/WB
register. That costs one cycle, whatever the number of wait states, because the stall is rigid.

Load data never goes from the memory pins into the ALU in the same cycle. The memory's access time, the
byte selection and an addition would otherwise have to fit into one period.

### 2. How are traps precise if a store leaves the pipeline before the commit stage?

EX presents a request only if three things hold: the instruction has no exception of its own; neither
MEM nor WB holds an instruction that will flush; and an older access is answered, or is being answered in
this cycle without an error. Then nothing older can cancel the instruction any more.

What remains is the access that itself returns an error. Its instruction turns into an exception carrier
in MEM and traps in WB, with cause 5 or 7 and its address in `mtval`. The slave may have acted on a store
that it answered with an error; section 3.3 says so.

Property group `bus` proves that each data response belongs to exactly one instruction record and that
no squashed instruction reaches the bus.

### 3. There is a combinational path from a data input to a data output. Why did you accept it?

The third condition above looks at the response valid and error inputs in the cycle in which they arrive.
Without it, a load or store directly behind another one waits a cycle more. With it the core makes one
data access per cycle and faults stay precise. The path is short but spends the I/O budget twice, so it
is constrained and reported on its own: in the reported layout it needs 3.8 ns, and 60 % of the period, 9.6 ns, is there for it. The specification asks slaves not to derive
their response from this cycle's request, because that would close a loop. A script lists every
input-to-output path of the netlist, so a second one cannot appear unnoticed (`make paths`).

### 4. How does forwarding work, and what changed during timing closure?

EX takes each operand from the instruction in MEM, from the one in WB or from its own operand register, in
this order, because the younger producer wins. Both sources are registers. Loads in MEM and CSR
instructions are never sources; the holds in decode guarantee that the case does not come up.

The first version compared the register numbers in EX and then selected, so the comparison was at the start
of most slow paths. Because stalls are rigid, the instruction that is in EX while the consumer is in decode
will be in MEM in the consumer's first cycle in EX. So the comparison is made in decode, and EX starts with
four registered select bits (section 5.9). That costs four flops and no cycle.

If the instruction waits in EX while its producers leave, the selected values are written back into the
operand register. This is row H6 of the hazard table, and it is easy to forget: a test with a one-cycle
memory and no multiply or divide never reaches it.

### 5. Where do the cycles go?

CoreMark at `-O2` runs at a CPI of 1.458 with a one-cycle memory: taken branches and jumps take 17.6 % of the cycles, multiplies 8.9 % and load-use stalls 4.9 %
(`results/bench/cpi.txt`). So a perfect predictor could save at most the first share, and a one-cycle
multiplier at most the second. `scripts/cpi.py` compares every gap between two retired instructions with
the cost table of section 5.14 and fails on a gap that the table does not explain.

A taken branch costs two cycles: it is decided in EX, and the request for the target goes out in the same
cycle. The target does not pass through the fetch unit's PC register first: it goes straight to the memory address,
and the memory's own address register plays that part. This was the largest loss, so a predictor came next (question 24).

### 6. How do you take an interrupt between two instructions of a pipeline?

While an interrupt is requested, the instruction that leaves decode is turned into a carrier: it keeps its
PC and loses every action. In WB it takes the trap, and its PC is where the program continues.

The decision is made once. In the three cycles until the carrier commits, `mstatus` and `mie` cannot
change: a CSR instruction ahead holds decode until it has committed, and an MRET or a trap ahead squashes the
carrier, which is then decided again. Only the input can drop. The trap is then taken all the same, which the
privileged specification allows, and section 3.4 tells software so.

The handler is fetched at most 7 cycles after the request is visible, if it stays visible, with one-cycle memories and no
multiply or divide in EX. That is proven, and a cover run shows that 7 occurs. A divide in EX adds up to 34
cycles. The unit can be aborted, and an interrupt does not use that; it was not needed.

### 7. Why three entries in the fetch FIFO, and what happens to fetches under way when a branch is taken?

The fetch unit asks for a word only if FIFO entries and outstanding requests together are fewer than the
depth, and it looks at registers only. So the FIFO cannot overflow, and the request does not depend on what
decode does in the same cycle. With a one-cycle memory one entry is in use, one request is outstanding and
one is new, hence three. Two entries give two instructions in three cycles.

Fetches under way cannot be withdrawn: a presented request stays until it is accepted, and every accepted one
is answered. The unit counts how many answers belong to the old path and drops that many. The hard cases are
an old request that is presented but not yet accepted at the redirect, and a trap that arrives while the
branch target is still waiting. Group `insn` proves that every instruction has the word that memory holds at
its PC, for any timing of the memory, as long as an address always returns the same word.

### 8. How do the multiplier and the divider work?

The multiplier takes 8 bits of one operand per cycle, lowest first, and adds the partial products to the high
half of a shifting product register. Only the last digit is signed, and only for MULH. After one cycle to
latch the operands that makes 5 cycles. The partial products and the running sum are reduced by carry-save
adders written out in the RTL, because synthesis otherwise chains two carry-propagate adders.

The divider is a restoring one on magnitudes, one bit per cycle, with a cycle to latch the operands, one for absolute values and
one for the signs: 35 cycles. Overflow and unsigned division by zero come out of the datapath by themselves. Signed
division by zero needs one condition: the quotient is not negated when the divisor is zero. Without it -5 / 0 would give 1
and not -1. There is no separate path for these results (section 5.11). The latency is the same for all operands, which keeps the verification and the formal depths
simple.

### 9. What about reset, unknown values and clock domains?

One clock domain. The reset pad asserts asynchronously and is released through a synchroniser. The external
interrupt passes two flops. These two pads are the only inputs without a timing constraint.

In FULL the register file has no reset, which saves area and routing, so registers hold unknown values until
they are written. A register that was never written can make a branch direction unknown in a four-state
simulation. The rule for software is that start-up code writes every register before the first load or store
(section 6). The control state is reset, and four-state and gate-level runs check that no request valid is
ever unknown. Formal runs start the register file from any value.

## Verification

### 10. How do you know the core is right?

By layers with different references ([verification.md](verification.md)): Spike in lockstep, one
retired instruction after the other, for directed tests of each row of the hazard table, riscv-tests, the architecture tests and
random programs with several memory timings (nine tests of CSRs in which the specification differs from Spike by design
run without it); riscv-formal's model of the ISA; and this project's own
properties, proven by induction.

They are not fully independent. Lockstep, riscv-formal and most property groups look at the core through the
same trace port, and a mistake there can hide a bug from all of them. Such a mistake existed, with no bug behind it: the observer
reported 0 for `x0` whatever the core did (bug log, entry 5). What does not go through it are the programs that check
themselves, the comparison of the pins, the protocol checkers on the bus and the assertions inside the RTL.

Not claimed: the arithmetic of the 32-bit multiplier and divider is tested and not proven, and nothing has
been manufactured.

### 11. What is the difference between your bounded checks and your proofs?

A bounded check says that there is no counterexample at a stated number of cycles after reset; riscv-formal looks at
exactly that cycle. A proof by
induction says that there is none at any depth. [formal.md](formal.md) calls only the second kind proven and
gives the depth of the first.

The 260 riscv-formal checks (69 on RV32IM, 69 on RV32IM with a branch target buffer and 61 on each of the two RV32E configurations) are bounded. The depths were not guessed: a cover run asks for the first
cycle in which each instruction can retire, which is 8 for a simple one and 42 for a divide, and the checks
look 7 or more cycles further. A check of the divide at depth 40 would pass without having seen a divide.
Separately, riscv-formal's instruction models are used inside an induction, which removes the limit for that
statement.

Some proofs carry assumptions. The core never stops if a request waits at most 2 cycles and a response comes
at most 3 cycles later; the interrupt latency holds for one-cycle memories and with no multiply or divide in EX.

### 12. Induction fails on most real properties at first. How did you get them through?

The induction step starts from any state that satisfies the assertions, and that includes states the core
cannot reach. The statement about the trace port does not say what the pipeline registers hold. So
statements were added that tie each pipeline register to its place in program order, and they are proven
together with the property. They are asserted, never assumed. When a step fails in a state that looks
impossible, its trace shows which register is free, and one more statement usually helps more than a larger k.
One detail that cost time: Yosys makes a ROM from a case table, and in the induction step its contents are
arbitrary until `memory_map` turns it back into logic.

### 13. Multipliers are hard for formal tools. What did you do?

Three things, each with a limited claim. In riscv-formal the product is replaced by a cheap function in the
core and in the model, so those checks say that operands and destination are right and not that the product
is. The unit itself is proven at 8 bits, for every operation and any history of aborts, but with one multiply operation per run and not with mixed sequences, against a reference
that sums digit products; the reference is compared with `*`, `/` and `%` by running through all operand
pairs. The handshake and the exact latency are proven at 32 bits. The 32-bit arithmetic is the same RTL with
another parameter, covered by corner values, random operands and Spike.

### 14. How do you know that your tests would find a bug, and what does your coverage say?

Bugs were put in on purpose. 91 faults, one at a time, in copies of the RTL: forwarding priority
swapped, the load-use hold removed, a flush condition that misses a case. Each is found by the property group
it is meant for, by a statement of that group. The assertions inside the RTL are a group of their own and are switched off for the others
(`results/formal/props_mutants.txt`). That was not so at first: for 12 faults it was an assertion in the RTL that had fired,
which says nothing about the group's own properties. Run again without the assertions, 11 were found by their group; the twelfth
belongs to another group, which finds it, and was moved there (bug log, entry 16). The properties are proven by induction on the
good RTL; the search for the counterexample in a faulty copy is bounded. A second campaign gives 45 of them to each of the
other layers on its own (`results/faults.txt`). The directed tests find 40, the random programs 29 and riscv-formal 24, and no
fault escapes all of them. 13 of the faults in the branch predictor only cost time. A check that asks whether results are right cannot see those: a directed test with exact cycle counts finds 9, and the project's own properties find all 13.

Coverage says that situations occurred while the checkers were looking. Code coverage and about a thousand
functional bins are collected, and every hole needs a reason of one of three kinds: two conditions that
exclude each other, a constant of the specification, or logic of another parameter value
([coverage.md](coverage.md)). The first run found real holes, for example a divide dropped in its last cycle, and
they got tests.

### 15. Tell me about a bug. Was there one in the pipeline?

The serial-memory bridge of TINY ended a RAM read one clock before the last byte was over. The data were
right, because the last bits had been sampled, so every program passed, and the bridge's first unit test passed with a memory model
written along with the bridge. A second model, written from the data sheet by somebody who had not seen the bridge, reported it at
once. A model by the designer repeats the designer's reading of the data sheet (bug log, entry 6).
The bridge had a second one: its start-up did not end a burst wrap that another project left on in the flash, and the core then executed
wrong words. An independent reader found it after the layout was finished. The start-up now ends five such modes, the layout was built again, and every
result was recorded again (entry 12).

In the pipeline itself none was found after its RTL first passed its own tests, and that needs an explanation rather
than a claim. The errors were found earlier, on paper. Independent readers of the first revision of the specification
confirmed five blockers, which come down to three points: more fetches could be outstanding than the text said, a
cancelled interrupt could be marked again for ever, and a statement about the shuttle's timing checks was wrong. The first two
would have become bugs in the RTL. The seeded faults (question 14) show that the checkers react. It remains a statement about what
was looked for.

## Physical design

### 16. Describe your slowest path and what you did about it.

In the first layouts it ran inside the multiplier: 29 cells and 21 ns at the slow corner, because the partial products and the
running sum went through two carry-propagate adders in series. With carry-save adders in front of one adder it has 18 cells,
and the clock rose by 21 %. Next was the comparison of register numbers in front of the forwarding multiplexers
(question 4). Making it one stage earlier brought 4 %, with ranges that
are apart at one of three clocks only and with a slowest path that has no fewer cells than before.

After that five more changes moved the limit from path to path without a net gain, and the one that failed taught the most.
Moving the adder for branch targets into decode was meant to shorten the redirect. The median of five layouts became 5 %
slower, and so did paths that the change did not touch. A likely reason is the mapper, which saves area
wherever a path is shorter than its deepest one. The new adder sat behind the decoder and had become the deepest: 35 levels of logic
instead of 30. Fed directly
from the instruction word it was down to 27, and the loss was gone.

In the reported layout the slowest path starts at a forwarding select, goes through the operand multiplexer and the address
adder into the check for the timer's registers, and ends in the time counter, through the choice of what is written to it: 23 cells and 9 buffers,
15.8 ns.

Place and route reacts to any edit, even to a renamed net. So each version was built several times as
equivalent variants, and a gain counts only if the ranges of both groups do not overlap and the report shows a
different slowest path with fewer levels of logic. Two of the seven changes meet that rule in full: the multiplier, and the
adder fed from the instruction word, which took back the loss of the change before it. The forwarding change does not. The plan had
asked for three that count, so that goal was missed (`results/full/improvements.md`).

I trust that rule less than I did. All five layouts of a version had come from the same result of synthesis, so its luck was not in the scatter. Later work showed that another order of the source files
can cost 2.7 ns with the same function ([predictor.md](predictor.md) section 9). The multiplier's gain is larger than that, at 16 ns only just. The others are not.

### 17. Your first layout had thousands of slew violations that the flow did not see. What happened?

The finished layout had about 4,000 at the slow corner, although the repair steps had reported none. Until the
wires are routed, the flow estimates their capacitance from the technology LEF, and those values leave out the
coupling to neighbouring wires. The extraction gave about twice as much. `scripts/wire_rc.py` fits the
capacitance per micrometre from an extracted layout, and with these values in the configuration the repair
sees the violations while it can still fix them. Layouts of two early versions of the RTL gave the same values within
2 %; the reported one gives 9 % less on met3 and the same on the other layers. The IHP process had the same problem. The limit was not changed and no violation was waived: the reported layouts of FULL and TINY have none at any corner.

### 18. What does "signoff clean" mean here, and how are the ports constrained?

Zero rule errors from Magic and from KLayout, no difference between their layouts, zero LVS and antenna
violations, setup and hold met at nine corners, and no slew or capacitance violation at any of them
(section 9.1). A script reads each count and fails otherwise. The clock has 0.25 ns of uncertainty and 5 %
derating, and each port leaves 20 % of the period to the outside, against a virtual clock whose latency is
the measured insertion delay of the same corner.

Two frequencies are given: 63.2 MHz between registers and 67.4 MHz for paths with a pin; the layout is signed off at 62.5 MHz. The first is a property of the core; the second includes the ports and
depends on the 20 %. Both are for the slow corner, 1.60 V and 100 °C. Published figures for small cores on
this library are mostly for the typical corner, where this layout has 6.5 ns of its 16 ns left.

What a commercial signoff would add: noise and crosstalk delay, variation beyond a flat derate, IR drop with
real activity, metal density, and a scan chain. The netlist is proven equivalent to the RTL here too, with a script
that cuts both sides at the registers and lets ABC compare the logic between them (`scripts/equiv.sh`).

### 19. How would you make it faster?

In the reported layout the slowest path is a store to the timer (question 16). Writing the timer one cycle later would remove it and
cost nothing in the core. That alone gains little: in three of the five equivalent layouts the slowest path ends in EX/MEM, and those
from the data response into IF/ID are about a nanosecond behind (`results/full/groups_16ns.txt`). Larger steps cost cycles:

- A register between the branch decision and the fetch address: a third cycle for every taken transfer, 8 % less CoreMark per
  MHz. That pays only if the clock rises by more, and other paths are just behind.
- An extra stage for the data address: a second bubble after a load.
- A wider multiplier is the wrong direction here. With 16 bits per cycle the score per MHz rises by 4.7 %, but its one layout
  is slower, and the product of the two is 4 % lower (`results/full/improvements.md`).
- For performance rather than clock: taken branches and jumps are 17.6 % of CoreMark's cycles, so prediction has the most to
  offer, up to that limit. This one was built later (question 24).

In the flow, the largest lever is the mapper. It sees neither wires nor the late arrival of the input pins, and versions
with less logic depth were not always faster after routing.

### 20. What is TINY good for, and what would you change?

It shows that one code base can be configured, verified and laid out for a very different target. It is not the
core one would design for that job alone. The bridge keeps the flash read open, and still the next instruction
takes 17 cycles and any other access up to 58, both with quad reads and without the wait for an access that is still running ([bridge.md](bridge.md)), so a five-stage pipeline is idle most
of the time. A multicycle core would be about as fast and smaller. Compressed instructions would help most,
because the time goes into shifting instruction bits; they were left out because they change the fetch unit, the
alignment rules and the set of formal models.

To fit, it gave up sixteen registers, the multiplier, the divider and one FIFO entry. The 64-bit counters and the timer
stayed, because the privileged specification requires them.

### 21. You say "implemented for Artix-7". Has it run on a board?

No. The macro is placed and routed with block RAM and a serial port for the Arty A7-35T, Vivado's timing analysis passes, and there is a
bitstream. What has run is a simulation of the RTL with the same memory image, CoreMark over the serial line included, and the short self-test on the routed
netlist with its delays. [fpga/README.md](../fpga/README.md) says what to do with a board.

Three things in it are worth telling:

- **The RTL is the one of the chip.** The FPGA part is a system around `rvp_full_top`: memory, serial port, start-up. The core's own verification
  stays valid, and the cycles per CoreMark iteration agree with those of the bare core within 0.01 %.
- **An asynchronous reset can destroy the program.** When it is asserted, the address at the block RAM changes in the middle of a cycle. A 7-series
  block RAM that is enabled at that moment can lose its contents, although nobody writes. So the bus stops first and the reset comes seven
  cycles later. No simulation of the RTL shows this; it is in the timing rules of the block RAM, and Vivado warns about it.
- **Why the clock is not higher.** In all ten layouts of the clock sweep the slowest path starts at a forwarding select or a forwarded
  result and goes through the operand multiplexer. In seven of them it goes on through the comparison of a branch to the fetch address or the
  fetch unit, in two, one of them the 107.5 MHz layout, through the shifter to the result register, and in one through the address adder to a write enable of the
  RAM. 60 to 84 % of the delay is wires. At 107.5 MHz the shifter, the multiplier and the branch are within 0.03 ns of each other, so one more
  register in one of them would not raise the clock much.

### 22. Does it run an operating system?

FreeRTOS, in simulation, with the kernel and its official RISC-V port as they are and no change to the RTL ([freertos.md](freertos.md)). It is a real test of the
privileged part, because the kernel uses it all the time: a timer interrupt for the tick, `ECALL` when a task gives the processor away, `mstatus` for critical sections, `MRET` into
another task than the one that was interrupted.

- **How it is tested.** 24 modules of the standard test tasks of FreeRTOS run at the same time and check themselves, 77 tasks in all. A program of this project aims at what they do not ask for:
  it moves the tick cycle by cycle over a task switch and over a semaphore, so that the interrupt comes in every cycle on the way through the kernel, and it lets two interrupts collide.
  Both run in lockstep with Spike.
- **How I know that it can fail.** 33 faults, one at a time, in the port, the core and the timer. The kernel test notices 23 alone, the checkers around it 6 more. 4 only the formal
  properties find, for example a tick that is one cycle late. The test does not measure that finely. The standard tasks were not run with faults.
- **What a switch costs.** 231 cycles from task to task, 62 of them for the 62 words that are saved and restored. The rest is the trap itself, the CSR instructions
  and the work of the kernel. 56 of the 62 words are registers, so a second register set in hardware could save about a quarter of a switch. I have not built one.
- **What it does not show.** No nested interrupts, because the port does not have them, no user mode or memory protection, because the core does not, and no board yet.

### 23. What happens with a memory that is not as fast as the core?

Without caches the core stands still: at a latency of 20 cycles CoreMark takes 7.8 times as long as with a one-cycle memory. So there is a version with an instruction and a data cache of
4 KiB each and one AXI4 port ([cache.md](cache.md)). The core itself is unchanged. With the caches the same run is 7.4 times faster than without, and 5.5 % slower than with the one-cycle memory. All of these are simulated.

- **Coherence without a signal.** The core has no output that says "FENCE.I". So the caches keep one rule by themselves: a line that is valid in the instruction cache is
  never dirty in the data cache. Two messages are enough. Before a store makes a line dirty the instruction cache drops it, and before the instruction cache reads a line from memory the data cache
  writes it back. The second costs 0.4 % of the cycles of CoreMark.
- **What AXI does not promise.** Reads and writes are not ordered against each other. If a line is evicted and wanted again at once, the read could overtake the write and
  bring the old data. So a cache waits for the write response of that line before it sends the address.
- **Order of the words.** A miss reads the word that was asked for first, as a wrapping burst, and the core goes on with it while the rest of the line arrives.
- **The bug I would tell.** The data cache marked a line as clean when it sent it, not when memory had confirmed it. If memory refused the write, the next fetch got the old code
  without an error. My own test had a case for refused writes and passed, because the simulated memory reported an error and stored the data all the same, and
  because the expected error was read from the design. Two independent reviewers found it. They started from what the document promises, each with a program of their own. Now the memory really refuses, and what has to happen is derived from the bus.
- **How I know.** The rules of the bus, the coherence rule and the values of loads and fetches are proven by induction for small caches, two sets and lines of two or four words. The
  default size is only simulated. 100 faults were put into the caches: the checks find 97, one of them only because the test bench does not build with it, and the other three change nothing that the caches do.
- **What the last review found.** No bug in the design, but four holes in my proofs. Two were assumptions that a wrong output of the cache could make false. A solver drops the traces in which
  an assumption does not hold, so the trace that showed the fault was dropped too. An assumption may only speak of what the other side drives ([bugs.md](bugs.md), entry 24).
- **What it costs.** On the Artix-7 the caches take 1,772 lookup tables, more than half of what the core takes, and six small block RAMs. Vivado's timing analysis gives 102.5 MHz for the macro with the caches alone, not on a board and not as part of a system. The complete FPGA system
  without them reaches 107.5 in the same analysis. With one-cycle memory they only cost.

### 24. You added branch prediction later. How did you choose it, and what did it bring?

I measured first. Taken branches and jumps were the largest loss, 17.6 % of CoreMark's cycles. Before I wrote RTL I replayed the retired instructions of 20 program runs in a model of
different predictors ([predictor.md](predictor.md)). Without a predictor the model had to give the measured number of cycles exactly.

- **What it is.** A small table in the fetch stage, 16 entries of 22 bits. It is read with the address of the next word and says "the instruction before this address jumps, and there". Execute compares with the truth
  and undoes a wrong guess, which costs the two cycles that every taken branch cost before.
- **Why this one.** A decision in decode still loses a cycle for each taken branch. The table loses none, so with 16 entries it beats 256 two-bit counters in decode, 1.142 against 1.083 times on CoreMark. Tags of 8 bits and targets of 12 are enough,
  because the table is only a hint: a wrong one costs time and never a wrong result.
- **What it brings.** CoreMark at `-O2` needs 12 % fewer cycles, 2.71 per MHz instead of 2.37. But the clock pays for part of it. I compared eight layouts with the table and eight
  without: the median clock is 3.7 % lower, so CoreMark per second gains 10 % at `-O2` and 8 % with tuned options, for 12 % more cell area. The ranges overlap, and part of such a difference is the luck of synthesis, but I count it as a cost. On the Artix-7 the clock met goes from 107.5 to 100 MHz and the shortest period of five builds gets 1 % longer, with one placement each. There the slowest path ends in the fetch address in all ten builds with a table, but in nine of 15 without one as well. Dhrystone gets 2 to 3 % slower. My first comparison had shown no clear loss. It was made at a clock that most layouts
  met anyway, a review pointed that out, and I repeated it at one that they miss.
- **What it does not.** Returns and calls through a register are not predicted. Most of Dhrystone's jumps are of that kind, and it gains 1 to 2 %.
- **How it is verified.** A wrong guess that is not undone changes results. Lockstep sees that if a program meets the case, and the proofs cover every case. For the proofs the table is replaced by one that may answer anything, so they hold for every size and content.
  A table that is merely useless changes nothing but time. So a directed test compares 61 calls with their exact cost, a model next to the core explains every gap between two instructions of 20 program runs, and a group of properties states what the table is told.
- **What the reviews found.** Nothing wrong in the RTL. But my latency monitor raised a false alarm, and there was a fault that cost 3 % of the cycles and passed every proof and the directed and random programs. A unit test and the cycle model did see it. The properties had believed
  the core's own note of where fetch had gone. Now they work it out from the requests on the bus and the answers of the table ([bugs.md](bugs.md), entries 27 and 28).
- **Is the old core still the old core?** The size is a parameter, and with 0 the circuit is proven to have the same function as the one from before, net by net. So the layout and everything measured on it still count. Synthesis gives other gates for the changed text
  all the same, so the cost of the table is measured against new layouts without it.

## Numbers to know

| | |
|---|---|
| FULL, clock | signed off at 16 ns, 62.5 MHz, slowest corner; five equivalent layouts need 15.81 to 16.28 ns |
| FULL, size | 0.170 mm² of cells on a die of 0.31 mm², 2,088 flops, 992 of them in the register file |
| FULL, power | 14.9 mW on CoreMark at 16 ns, typical corner |
| CoreMark | 2.37 per MHz at `-O2`, 2.51 with tuned options; CPI 1.458 and 1.412 |
| Dhrystone | 1.21 and 1.23 DMIPS/MHz |
| Timing changes | 22.28 to 17.70 ns in the 17 ns set, 19.23 to 15.94 in the 16 ns set (medians of five layouts), at the same number of cycles. After the multiplier alone it was 18.40 and 16.45 |
| FPGA (Arty A7-35T), not run on a board | 107.5 MHz after place and route in Vivado, 110 MHz misses by 0.006 ns; 3,497 LUTs, 2,182 flops, 32 block RAMs with memory and serial port; CoreMark 254.7 iterations per second, simulated |
| Caches, 4 KiB each, simulated | CoreMark at a latency of 20: 2.38 per MHz with tuned options (2.51 without caches on a one-cycle memory), 7.4 times faster than without; 0.98 times with one-cycle memory. 102.5 MHz on the Artix-7, out of context |
| FreeRTOS V11.3.3, simulated | task switch 231 cycles, tick to the woken task 415 to 423, both with a one-cycle memory; 221.9 million instructions in lockstep |
| TINY | 25 MHz with 21.3 ns of slack at the slowest corner, 1,548 flops, 66 % of twelve tiles |
| Branch target buffer, 16 entries, simulated | CoreMark 2.71 and 2.80 per MHz, CPI 1.277 and 1.265; Dhrystone 1.23 and 1.24 DMIPS/MHz; 352 bits. Clock 3.7 % lower and cell area 12 % larger at the median of eight layouts, so 1.10 times the CoreMark per second at `-O2` and 1.08 times with tuned options. One complete layout, clean at 62.5 MHz, 17.6 mW |
| Lockstep with Spike | 51 million instructions over all configurations, FreeRTOS not counted; no difference left |
| riscv-formal | 260 bounded checks over four configurations, 69 of them on RV32IM and 69 on RV32IM with a branch target buffer, all pass |
| Seeded faults | 91 for the properties, all found; 45 of them for each other layer on its own, none missed by all |

The benchmark figures are from simulation with a one-cycle memory and without a branch target buffer, except in the rows of the caches and of the buffer. They are not certified by EEMBC and not
measured on silicon. CoreMark at a clock frequency is a simulated number times one from timing analysis, and
has to be quoted as that.
