# Formal verification

What is checked, with which tool, and what each result means. The plan is section 8.4 of
[`spec.md`](spec.md); the recorded runs are in [`../results/formal`](../results/formal).
State: the complete core on the final RTL: RV32IM in `full`, RV32E in `tiny1` and `tiny2`, both with
CSRs, traps and interrupts, and the serial-memory bridge of TINY.

Every result file names the git tree of `rtl/` it belongs to, and all of them belong to the RTL of today:
the timing changes of M6 and the optional branch target buffer are in it. riscv-formal has 260 checks for the four configurations (69, 69, 61
and 61), and all of them pass at the depths in the tables.

Two words are used strictly:

- **Proven** means SBY's `prove` mode passed, so the statement holds in every state reachable from
  reset, at any depth. The method is k-induction (base case and induction step, k is given) unless
  the text says property-directed reachability.
- **Bounded** means no counterexample exists at the cycle given as depth. It says nothing about
  states that take longer to reach.

Tools: SBY 0.72, Yosys and Boolector from the pinned OSS CAD Suite; riscv-formal at the pinned
commit (`scripts/versions.env`). The design is the unmodified RTL in four configurations:
`full` (FULL, FIFO depth 3), `tiny1` and `tiny2` (RV32E, FIFO depth 1 and 2), and `btb`, which is FULL with a branch
target buffer ([predictor.md](predictor.md)). In `btb` one module is not the RTL: in place of the buffer stands `formal/props/btb_oracle.sv`,
which may claim any hit and any address in any cycle. So these results hold for the core with a buffer of any size and content, and the buffer has a proof of its own
(group `btb`). Where a table says `full`, it is true of `btb` as well.

## 1. Assumptions

In every run the instruction words, read data, request readiness, response times, error
responses and interrupt inputs are free. Reset is active in the first cycle only.

| Assumption | Where |
|---|---|
| A response comes only for an outstanding request (rules P4 and P5, `tb/bus_checker.sv`) | everywhere |
| A request waits at most two cycles; a response comes at most three cycles after its request, or after the response before it if that is later | `liveness` and `hang`, and the property group `live` |
| The checked instruction names only `x0` to `x15` | `insn_*` and `csrw_*` of `tiny1` and `tiny2` only |
| CSR instructions name only `x0` to `x15` | `csrc_any_*` of `tiny1` and `tiny2` only |
| Every data address is I/O (selects the stricter rule, restricts nothing) | `bus_dmem_io_*` only |
| Memory answers one arbitrary, fixed address always with the same word, or always with an error | the property group `insn` only |
| Memories without wait states, no multiply or divide in EX | the property group `lat` only |
| A multiply or divide stays in EX with its operation until it leaves or is flushed (that it stays is proven on the core, `a_md_owner`) | the runs of section 4 |
| A slave gives no response while it is in reset (rule P8) | the property group `top` |
| At most two data requests are transferred while one instruction request waits (`m_fair`; not proven on the core) | the property group `bridge` |

`scripts/rvfi.py` compares the generated files with rows two to five before it runs anything.

## 2. Proven by induction

`formal/props/core_props.sv`, run by `scripts/props.sh`. All groups are proven in all four
configurations, but `guess`, which only `btb` has, with k = 3 except `lat` (k = 9) and `live` (k = bound + 2). The times are in
`results/formal/props.txt`.

| Group | Statement |
|---|---|
| `rtl` | Every assertion in the RTL of the core and in the protocol checker. Both interfaces: a waiting request stays and does not change (P2), nothing is requested in reset (P8), never more than `FETCH_DEPTH` fetches and one data access outstanding. Fetch: the FIFO never overflows, each word enters it under the PC it was fetched from, the first instruction after a redirect has the target PC. Pipeline: a redirect and a commit flush never coincide, no data request is made while an older instruction can still flush, a commit flush never meets a pending access, EX never needs the result of a load in MEM, `x0` is never written |
| `reg` | Every record shows, for each register it reads, the value the last earlier record with that destination wrote (in TINY also the reset value). This is riscv-formal's `reg` check without a bound. Also: the operands EX uses are those values, unless an older instruction in MEM or WB is going to flush (the one in EX is dropped then and does nothing), and the value stored when an instruction leaves ID while WB writes its source register is the value written |
| `pc` | The first record has the PC `RESET_PC`; the PC of every later record is the next PC of the one before. Records are numbered without a gap. This is `pc_fwd` without a bound, and without its gap at interrupts: an interrupt entry saves in `mepc` exactly the PC the next record would have had, and the record after it is the first one at the vector. So no instruction is lost or executed twice around an interrupt |
| `insn` | If memory answers an address always with the same word, every record with that PC shows that word; if it always answers with an error, every such record is a fetch fault. This is `bus_imem` and `bus_imem_fault` without a bound |
| `bus` | Rule S1: in the cycle after each data response there is a record that shows exactly that access (address, lanes, data, fault), and no other record shows an access. So each access belongs to exactly one record, in order, and no instruction that is squashed ever reaches the data bus |
| `trap` | A word that is not an instruction of the configuration never retires without a trap. The list includes the CSR table of spec 3.2 with its read-only part, and for TINY every use of `x16` to `x31` in a field the format has. Cause 2 is given to exactly those words. A trapping record writes no register. `rvfi_intr` marks exactly the record after a trap entry of either kind. FENCE and FENCE.I write nothing and go on at pc + 4; after FENCE.I everything is fetched again |
| `csr` | A reference model of the CSR state, written from spec 3.2 to 3.4, runs next to the core and sees only the trace port and the interrupt inputs. In every cycle every CSR of the core has the model's value. This covers the value and the effect of every CSR instruction, all masks and constants, both 64-bit counters, and `mepc`, `mcause`, `mtval` and `mstatus` at every trap entry and MRET. A supported instruction traps only for a misaligned target or address or a bus error |
| `csr`, interrupts | At an entry the interrupt is enabled, its cause was pending in the cycle of the decision, and no enabled one of higher priority was. After a CSR instruction or an MRET that leaves an enabled interrupt pending, no instruction completes before the entry, as long as the request stays |
| `lat` | With one-cycle memories and no multiply or divide in EX, a request that stays visible leads to the interrupt entry, and to the fetch request for the handler, at most 7 cycles after the first cycle in which it is visible. Cover runs reach each of the latencies 3 to 7, so 7 is the maximum |
| `sem` | What the instructions compute. riscv-formal's own instruction check, unmodified, with its model of 37 RV32I instructions (`full`: and the eight of M), looks at every record of an instruction the model knows. FENCE, FENCE.I, ECALL, EBREAK, MRET, WFI and the CSR instructions are not among them; groups `trap` and `csr` state their effect with this project's own model. Compared are operand registers, result, next PC, address, lanes and data of an access, and whether the instruction traps. This is all `insn_*` checks without a bound. Multiply and divide appear with the substitute functions explained in section 3, so for them it says that the unit gets the right operands and its result reaches the right register, and not that the product is right |
| `live` | The core never stops. With the assumption on the memories named in section 1, a stretch without a commit (an instruction or a trap entry) in which the multiply/divide unit does not work either lasts at most 17 cycles in `full` and `tiny1`, and at most 14 in `tiny2`. When the unit works the count starts again, so one stretch is possible before it and one after. That the unit always finishes, a divide after 35 cycles, is proven on the unit alone (section 4). Cover runs (`vcov`) reach 17, 17 and 14, so these are the maximum |
| `guess` | `btb` only: a prediction is used and learned from. EX redirects exactly in the cases of the table in [predictor.md](predictor.md) section 4; whether IF followed a prediction is worked out from the requests on the bus and the answers of the buffer. The buffer hears of each instruction that may commit once, in its first cycle in EX, and whether it is taken, whereto and whether it was predicted right are the truth. IF asks for the next word whenever there is a place for it, at the predicted address if there is one to follow, and for the right address in the cycle of a redirect or flush, unless an older request still waits. A fault here costs only time, and no other group would see it |

Four more property modules look at other blocks: the first two in the configuration of
the FULL macro, the third for TINY, the fourth for the branch target buffer.

| Group | Statement |
|---|---|
| `timer` (k = 2) | `rvp_timer` equals a model of spec 5.13 for every sequence of requests: read data, error responses, both interrupt outputs |
| `top` (k = 3) | The wrapper logic of `rvp_full_top`, with the core replaced by any core that keeps the interface rules. The reset is released at the second clock edge, also when the pad is pulled at arbitrary times. No request for the timer's region appears on the pins, every other one does, with the core's address, write enable, strobes and data. `msip`, written through the wrapper, arrives at the core's interrupt input and in a read. To the core the timer and the pins together look like one slave that keeps P4 and P5, which is what the proofs about the core assume. The external interrupt arrives two cycles late |
| `bridge` (k = 2) | `rvp_qspi_bridge` with free data lines and with requests that are free within the assumptions. Both core interfaces keep the protocol, and each response comes one cycle after the transfer of its request. The word of every read answer is the one that was on the data lines at the falling edges of the serial clock, or one clock period of the chip later with the late sampling setting, in the right order of bits and bytes. After start-up at most one memory is selected. Every start-up frame is the command that belongs in its place, with the number of clocks it needs. Every later flash frame is a read, answered after 27 clocks with quad reads and 63 without, then after 8 or 32 for each further word, with no clock behind the last word. A RAM read has 28 clocks, a RAM write 14 and two for each byte. The chip selects stay high between frames, and the RAM is selected for at most 57 cycles. Once start-up is over, a data request is transferred within 115 cycles, or 259 with single-bit flash reads, and an instruction request with at most two data requests ahead of it within 180, or 396. Assumed for all of this: rules P2 and P8, and at most two data requests transferred while one fetch waits. An open flash read is not continued past the end of the flash, and the start-up takes at most two waits and 203 cycles. Each start-up wait is two cycles in the proof instead of 150 us. The proof does not know the modes of the flash; the unit test does. Cover runs (`bcov`) reach a fetch from an open read, and a fetch, a RAM read and a RAM write with each quad setting |
| `btb` (k = 2) | `rvp_btb` with 4, 8, 16, 32 and 64 entries, for every sequence of reads and writes, with nothing assumed. A model follows one arbitrary entry by the table of [predictor.md](predictor.md) section 2: the buffer hits exactly when the model has a valid entry with the tag of the address, and names the address that was written with it. Cover runs (`btbcov`) reach a hit, a hit of an instruction that is not the one entered, an entry that survives another branch, and one that is dropped |

**What the proofs say together.** For any program, any timing and any errors of the two memories
and any behaviour of the interrupt inputs: the instructions are executed in program order from the
reset PC, none lost and none twice (`pc`); each is the word memory holds at its PC (`insn`); it reads
the values its predecessors wrote (`reg`); its effect is that of the ISA model (`sem`), of this project's
model of the CSR and system instructions (`csr`, `trap`) or a trap where it is not a legal instruction (`trap`); and its memory access happens on
the bus exactly once (`bus`). Left open are the arithmetic of the 32-bit multiplier and divider
(section 4) and the limits listed in section 6. All statements are about the RTL in simulation
semantics with the parameters of the four configurations.

Where each property planned in spec 8.4 is:

| Planned | Group | Statements |
|---|---|---|
| P2, P8; at most `FETCH_DEPTH` fetches and one data access outstanding | `rtl` | `a_req_stable`, `a_p2_*`, `a_p8_reset`, `a_max_out`, `a_dreq_stable` |
| P6: a response can always be taken | `rtl` | `a_fifo_room`, `a_fifo_no_overflow`; the data side has no buffer that could be full |
| After a redirect the target is delivered next; redirect and commit flush never together | `rtl` | `a_redirect_pc`, `a_redirect_not_flush`, `a_redirect_once` |
| Rule S1 | `rtl`, `bus` | `a_s1_older_flush`, `a_flush_mem_idle`, `p_bus_*` |
| Load-use, bubble in EX and hold in ID around a CSR instruction | `rtl` | `a_no_load_fwd`, `a_csr_ex_bubble`, `a_csr_id_hold` |
| Operand written in the cycle it is read | `reg` | `p_id_wb1`, `p_id_wb2` |
| CSRs with constants or legalised values, CSRs without a trace group, writes that change nothing | `csr` | `p_rd`, `p_s_*`, `p_n_*` |
| Writes to read-only and accesses to absent CSRs trap | `trap` | `p_complete`, `p_illegal_w` |
| Counters | `csr` | `p_s_mcycle`, `p_s_minstret`, `p_n_mcycle`, `p_n_minstret` |
| `x0` is never written; at most one commit per cycle | `rtl` | `a_no_x0_write`; one commit by construction, there is one trace channel |
| Trap entry, MRET, `rvfi_intr` | `csr`, `trap` | `p_n_mepc`, `p_n_mcause`, `p_n_mtval`, `p_n_mstatus`, `p_vector`, `p_mret`, `p_intr` |
| Interrupt entry: enabled, pending at the decision, priority, cause kept, nothing executed first | `csr` | `p_irq`, `p_irq_mip`, `p_irq_next` |
| No instruction lost or repeated around an interrupt | `pc` | `p_irq_pc`, `p_pc`, `p_order` |
| Interrupt latency, with one-cycle memories and no multiply or divide in EX | `lat` | `p_latency`, `p_handler` |
| Handshake of the multiply/divide unit | section 4 | `p_idle`, `p_done` |
| Timer block, wrapper | `timer`, `top` | `p_t_*` |

How the proofs close: the statements about records are not inductive by themselves, so the
module also states what each pipeline register holds in terms of program order (names starting
with `i_`). Those statements are asserted and proven together with the properties, not assumed.

`cover` runs in the same script (`cover`, `ccov`, `lcov`, `vcov`) show that the interesting cases are
reachable: each exception cause, each interrupt source while the ones below it are pending too,
an input that drops before and after the decision, an interrupt directly behind an enabling write
(first in cycle 16) and behind an MRET (cycle 21 or 22). They also give the first step at which the
n-th record can appear:

| Records | 1 | 2 | 3 | 4 | 5 | 6 |
|---|---|---|---|---|---|---|
| `full` | 8 | 9 | 10 | 11 | 12 | 13 |
| `tiny1` | 8 | 11 | 14 | 17 | 20 | 23 |
| `tiny2` | 8 | 9 | 11 | 12 | 14 | 15 |

## 3. Bounded checks with riscv-formal

`formal/rvfi/*.cfg` and `wrapper.sv`, run by `scripts/rvfi.sh`; 69 checks in `full` and `btb`, 61 in each
TINY configuration.
Depth is the cycle at which the check looks, counted from reset. The depths come from a cover run
(`scov`, no step skipped, all inputs free) that asks for the first step at which each instruction
of the ISA model can retire without a trap:

| Instructions | First step | Depth | Left for wait states and other instructions |
|---|---|---|---|
| all 37 of RV32I, `full` and `tiny2` | 8 | 15 | 7 |
| all 37 of RV32I, `tiny1` | 8 | 20 | 12, because one fetch entry delivers an instruction every third cycle |
| `mul`, `mulh`, `mulhsu`, `mulhu` | 12 | 20 | 8 |
| `div`, `divu`, `rem`, `remu` | 42 | 50 | 8 |

So at its depth each check sees a pipeline full of arbitrary instructions, and memories that insert
some wait states. It does not see long histories; the proofs of section 2 are there for those.

| Check | Depth `full`, `tiny2` | Depth `tiny1` | Statement |
|---|---|---|---|
| `insn_*` of RV32I (37) | 15 | 20 | Each instruction has the register, PC and memory effect of the ISA model, and traps exactly when the model says |
| `insn_mul*` (4) | 20, `full` only | | The multiplies take the right operands and write the right register, with a substitute function for the product (below) |
| `insn_div*`, `insn_rem*` (4) | 50, `full` only | | The same for the divides. The first one can retire in cycle 42 |
| `csrw_*` (`mscratch`, `mtval`, `mcycle`, `minstret`) | 15 | 20 | Each CSR instruction reads the old value and writes, sets or clears the bits it should |
| `csrc_any_mscratch` | 20 | 25 | `mscratch` reads back what was last written |
| `ill`, `fault` | 15 | 20 | The word 0 traps and changes nothing; a faulting access traps, writes nothing, reports its lanes and sets `mcause` to 1, 5 or 7 |
| `reg`, `pc_fwd`, `pc_bwd`, `causal`, `unique` | 15 | 20 | Consistency between records; the first two are proven in section 2 |
| `bus_imem`, `bus_dmem` and fault variants | 15 | 20 | Records agree with the buses |
| `bus_dmem_io_*` (5) | 15 | 20 | Each load or store is one bus access, in order |
| `liveness` | 75 in `full`, 45 in `tiny2` | 45 | An instruction that retires at cycle 12 has a successor by that cycle |
| `hang` | 60 in `full`, 40 in `tiny2` | 40 | Something retires within that many cycles |
| `cover` | 15 | 20 | One instruction, four instructions, and a trapping one among three can retire |

The interrupt inputs are free in every check, but an interrupt needs two CSR writes first and is
not taken before cycle 16. The checks at depth 15 see none; the ones at 20 and more can. What
interrupts do is the subject of the proofs in section 2, which have no such limit.

One file of the framework, `rvfi_fault_check.sv`, does not parse at the pinned commit unless
`mcause` is on the trace port (an `else` one line below the `` `endif `` it belongs in front of).
`scripts/rvfi.py` swaps the two lines in its own copy and stops if the file is not the one the
correction was written for. The check is given the `mcause` group, so the text now means what it
meant upstream.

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

- Each of 81 faults put into a copy of the core, the macro or the branch target buffer (`scripts/props.py`, `MUTANTS`) is found by the
  property group it is meant for, with a counterexample from reset
  (`results/formal/props_mutants.txt`). For the groups of the core only the group's own statements count: the assertions in the RTL,
  which are group `rtl`, and the statements of other groups are removed from these runs. Until 2026-12-27 they were not, and for 12 of the faults an
  assertion in the RTL was the first to fail ([`bugs.md`](bugs.md), entry 16). Run again without them, 11 of the 12 are found by a
  statement of their group. The twelfth, a CSR instruction of RV32E that names `x16` and does not trap, had been listed under `csr`, where no statement is about it.
  It is a question of what is legal, which `p_complete` in group `trap` states and finds, so it is listed there now. Examples: forwarding priority swapped, load-use hold
  removed, a discarded fetch kept, rule S1 without its error condition, `x16` accepted by RV32E,
  interrupt priority swapped, the cause taken at the entry instead of at the decision, a trap
  counted by `minstret`, a timer region of the wrong size, a load that never ends when its response
  is an error. Interrupt faults and a hang show 16 or more cycles
  after reset; the search for them assumes memories without wait states, which makes it quick and
  cannot make a counterexample wrong.
- Each of 10 faults put into a copy of `rvp_qspi_bridge` is found by group `bridge` and is in the
  same table. Three of them came with the statements on the clocks and the data: the half-bytes of a read put together wrongly, a start-up frame cut short, a RAM
  write of the wrong length. These statements make the deep search several times as long, so they are left out of the runs of the other seven faults.
- Each of 5 faults put into a copy of `rvp_muldiv` is found by the equivalence check
  (`results/formal/muldiv.txt`, last rows).
- `bus_dmem_io_write_fault` found a real error in the trace port ([`bugs.md`](bugs.md), entry 1).
- Cover runs show that the assumptions leave the checked events reachable for the assumptions that all core groups share, for `csr`, `lat`, `sem`, `live` and the bridge, for
  the divide at 8 bits, and for riscv-formal without its extra assumptions. There is none for `insn`, `top`, the multiplies, the handshake at 32 bits, and
  the riscv-formal checks with a bound on the memories or a limit on the registers. For the first three the seeded faults show it: each has a counterexample
  under the same assumptions.
- A run counts only if its directory holds a PASS marker. FAIL, UNKNOWN, TIMEOUT, ERROR and a
  missing marker are failures, and so is a pass whose log has a Yosys warning about an
  undeclared name or an undriven wire.
- The number of statements in each elaborated property run is compared with a table in
  `scripts/props.py`, so none can disappear unnoticed.
- A depth above 255 is refused, because the framework's cycle counter stops there and the
  check would pass without looking.

## 6. What is not covered here

- The product and the quotient of the 32-bit unit are tested, not proven (section 4).
- For TINY the ISA model is RV32I restricted to instructions that name `x0` to `x15`, because
  riscv-formal has no RV32E model. That the others trap is in group `trap`.
- `rvp_tiny_sys`, which joins core, timer, GPIO and bridge (address decode, merge of the responses), is simulated and not proven. Its two assertions
  are checked in every simulation of the system.
- FENCE as an ordering instruction: the core makes one data access at a time and in order,
  which group `bus` proves; there is nothing further for FENCE to do.
- Interrupt latency with wait states or with a multiply or divide in EX has no bound here. Simulation
  checks it cycle by cycle in every zero-wait run, including the multiply and divide rows.
- Combinational paths from inputs to outputs are a matter of structure: `scripts/comb_paths.py`
  takes them from a netlist (`results/synth/comb_paths.txt`).
- The caches have proofs of their own, with their own assumptions and seeded faults: [cache.md](cache.md), section 8.
- Metastability in the two synchronisers is outside any of these models.
