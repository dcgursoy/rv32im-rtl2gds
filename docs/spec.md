# rvp: a five-stage RV32IM core. Specification

| | |
|---|---|
| Revision | 1.23 (1.0 approved; section 16 lists what changed since) |
| Date | 2026-12-30 |
| Status | Approved by the owner on 2026-12-25. The RTL is written against this document; `PROGRESS.md` says how far it is. |

This document is the contract the RTL is written against and the reference the independent RTL
reviewers work from. Where the RTL and this document disagree, one of them has a bug, and the
fix is logged either in `docs/bugs.md` (the RTL was wrong) or in the changelog in section 16
(the specification was wrong or changed).

Sections 2 to 6 are normative. Sections 7 to 13 are plans. Section 14 lists the decisions a
reasonable engineer could have made otherwise and is the fastest way into the document. Revisions 0.1 and 0.2 were each reviewed by independent reviewers who worked
from the document alone, and their findings were checked by second reviewers (for 0.1, the
findings of seven of the eight). Section 16 gives the numbers and what changed as a result.

Module and file names use the prefix `rvp_` (RISC-V, pipelined). External facts are cited by
number in square brackets; the references are in section 17.

## 1. Scope

### 1.1 Goals

1. A five-stage, in-order, single-issue pipeline (IF, ID, EX, MEM, WB) with full forwarding,
   load-use hazard detection, flush on taken branches, and a multicycle multiply/divide unit.
2. Machine-mode privileged architecture: the machine CSRs, synchronous exceptions that are
   precise, and the machine timer, software and external interrupts.
3. Two valid/ready memory interfaces (instruction and data) that work with a one-cycle
   synchronous RAM at one access per cycle and with a slow memory that inserts any number of
   wait cycles.
4. One codebase, two configurations selected by parameters only: FULL (RV32IM, hardened as a
   standalone macro) and TINY (reduced, sized for a Tiny Tapeout submission).
5. A correctness argument that can be stated precisely: which properties are checked by
   simulation, which by bounded model checking and to what depth, and which are proven for all
   time by induction.
6. A physical implementation that is clean at signoff (DRC, LVS, antenna, setup and hold at
   every signoff corner), with the timing reports feeding back into the RTL.

### 1.2 Non-goals

- No compressed (C), atomic (A) or floating-point (F, D) extensions. Section 15 gives the
  reason for leaving out C, which matters most for TINY.
- No user or supervisor mode, no PMP, no debug or trigger module, no hardware performance
  counters beyond `mcycle` and `minstret`, no unprivileged counter CSRs (Zicntr).
- No caches and no branch prediction in the baseline. Taken control transfers are resolved in
  EX and cost two cycles in FULL. Section 15 lists what could be added later; anything added changes
  this document first. Both were added after the project was finished, outside the baseline: caches around the macro
  ([cache.md](cache.md)), and a branch target buffer in the fetch stage that a parameter switches on
  ([predictor.md](predictor.md)). This document describes the core without it, and `predictor.md` section 6 lists
  every statement here that reads differently with it.
- No bus-standard wrapper (AXI, Wishbone, OBI). The interface in section 4 is close enough to
  OBI that a bridge is a small exercise, but none is delivered.
- Nothing is submitted to a shuttle. The TINY configuration is taken to a submission-ready
  GDS and stops there.

## 2. Configurations and parameters

Both configurations instantiate the same `rvp_core`. The differences are module parameters and
which top-level wrapper is used.

| Parameter | Legal values | Meaning | FULL | TINY (section 10) |
|---|---|---|---|---|
| `RV32E` | 0, 1 | 16 integer registers; register fields above 15 are illegal (section 3.1) | 0 | 1 |
| `EXT_M` | 0, 1 | multiply/divide unit present; M opcodes legal. Legal with either value of `RV32E` | 1 | 0 |
| `MUL_STEP` | 1, 2, 4, 8, 16, 32 | multiplier bits retired per cycle (section 5.11); ignored when `EXT_M` is 0 | 8 | not used |
| `FETCH_DEPTH` | 1, 2, 3 | fetch FIFO entries and maximum outstanding fetch requests (section 5.3) | 3 | 1 and 2 are both run from M1; M7 chooses one |
| `RF_RESET` | 0, 1 | register file flops have a reset (section 6) | 0 | 1 |
| `BTB_ENTRIES` | 0, 4, 8, 16, 32, 64 | entries of the branch target buffer ([predictor.md](predictor.md)); other than 0 only with `FETCH_DEPTH` = 3 | 0 | 0 |
| `RESET_PC` | bits 1:0 zero | PC after reset | `0x8000_0000` | `0x0000_0000` |
| `TIMER_BASE` (top level only) | bits 15:0 zero | base address of the timer block (section 5.13) | `0x0200_0000` | `0x0200_0000` |

An illegal value or combination stops elaboration with an error: `rvp_core`, `rvp_fetch`,
`rvp_muldiv` and, for `TIMER_BASE`, `rvp_full_top` check their parameters with an
elaboration-time `$error` inside a generate-if (section 7, rule 1). In `rvp_core` the switches with the legal values 0 and 1 are declared as
integers, because a one-bit parameter would cut an illegal 2 down to 0 before any check could
see it. The modules below it take them as single bits.
`rvp_muldiv` has one more parameter, the operand width `MD_WIDTH`. It is 32 in both
configurations; 8 and 16 are used only by the unit-level checks of section 8.4, and `MUL_STEP`
must divide it.

What is verified in this space: FULL and TINY as tabled, TINY with both values of
`FETCH_DEPTH`, get the whole plan of section 8. The other legal values get the parameter sweep
of section 8.2 and nothing more, and the write-up claims nothing more for them. A `MUL_STEP`
other than the hardened one is covered by the reduced-width checks of section 8.4 only for the
values listed there.

Compile-time defines, none of which selects a configuration:

| Define | Effect | Set by |
|---|---|---|
| `RVP_RVFI` | Adds the trace port of section 4.7 and the observer module that drives it. The pipeline itself is identical with and without it. | simulation, formal |
| `RISCV_FORMAL_ALTOPS` | The multiply/divide unit returns the riscv-formal substitute function instead of the product or quotient (section 5.11). | riscv-formal M checks only |
| `RVP_ASSERT` | Enables assertion blocks. The state some of them keep for a check drives nothing in the design. | simulation, formal |

Synthesis sets none of them.

| | FULL | TINY |
|---|---|---|
| ISA | RV32I 2.1, M 2.0 (which includes Zmmul), Zicsr 2.0, Zifencei 2.0 | RV32E 2.0, Zicsr 2.0, Zifencei 2.0 |
| ISA string | `RV32IM_Zicsr_Zifencei` | `RV32E_Zicsr_Zifencei` |
| Privileged architecture | Machine ISA 1.13, machine mode only | the same |
| Top level | `rvp_full_top` (section 4.8) | the Tiny Tapeout wrapper (section 10) |

Section 3 was written and reviewed against version 1.12 of the Machine ISA. Version 1.13 lists
its changes in the preface of the privileged specification [1]. The one that concerns this core
is not a new duty: `misa.MXL` is read-only, which a constant `misa` satisfies. The others concern
supervisor or hypervisor mode, extensions this core does not have, or exception codes it never
raises. The core therefore meets both versions. 1.13 is what is declared to the architecture
tests.

## 3. Architecture: what software sees

Memory is little-endian. Byte lane `i` of a data word is the byte at address offset `i` and
data bits `8i+7:8i`.

### 3.1 Instructions

All of the following are implemented. Every other 32-bit pattern raises an illegal-instruction
exception.

| Group | Instructions |
|---|---|
| RV32I | LUI, AUIPC, JAL, JALR, BEQ, BNE, BLT, BGE, BLTU, BGEU, LB, LH, LW, LBU, LHU, SB, SH, SW, ADDI, SLTI, SLTIU, XORI, ORI, ANDI, SLLI, SRLI, SRAI, ADD, SUB, SLL, SLT, SLTU, XOR, SRL, SRA, OR, AND, FENCE, ECALL, EBREAK |
| M (if `EXT_M`) | MUL, MULH, MULHSU, MULHU, DIV, DIVU, REM, REMU |
| Zicsr | CSRRW, CSRRS, CSRRC, CSRRWI, CSRRSI, CSRRCI |
| Zifencei | FENCE.I |
| Privileged | MRET, WFI |

Decoding rules that are easy to get wrong:

- Bits `[1:0]` of every instruction must be `11`. There is no compressed extension, so
  IALIGN is 32 and every PC is a multiple of 4.
- Shift-immediate instructions require `imm[11:5]` to be `0000000` (SLLI, SRLI) or `0100000`
  (SRAI). Register-register instructions require `funct7` to be `0000000`, `0100000` (SUB and
  SRA only) or `0000001` (M, only when `EXT_M`).
- ECALL, EBREAK, MRET and WFI are matched on all 32 bits.
- FENCE and FENCE.I are matched on opcode and `funct3` only; the other fields are ignored, as
  the ISA manual requires for forward compatibility.
- With `RV32E`, an instruction is illegal if a register field its format uses holds a value
  above 15. The fields per format: R-type `rd`, `rs1`, `rs2`; I-type, loads, JALR and
  shift-immediates `rd`, `rs1`; S-type and B-type `rs1`, `rs2`; U-type and J-type `rd`;
  CSRRW, CSRRS, CSRRC `rd`, `rs1`; CSRRWI, CSRRSI, CSRRCI `rd`. FENCE and FENCE.I are excluded:
  their register fields are ignored in both configurations. (The ISA manual reserves these
  encodings; trapping is this core's choice. The two reference models disagree on FENCE with
  upper registers, so no test with model-generated expectations uses those encodings.)
- FENCE is a no-op (one hart, no caches, in-order memory accesses).
- FENCE.I discards everything already fetched behind it and refetches from `pc + 4`, so code
  written by earlier stores is seen.
- WFI is a no-op. The privileged specification allows this. The core never stops its clock or
  its fetch.
- Division by zero and signed overflow never trap. Results follow the M extension: quotient
  all ones and remainder equal to the dividend for division by zero; quotient `0x8000_0000` and
  remainder 0 for `-2^31 / -1`.

### 3.2 Control and status registers

Only machine mode exists. `mstatus.MPP` is hardwired to `11`.

| Address | Name | Access | Reset | Implemented |
|---|---|---|---|---|
| `0x300` | `mstatus` | RW | `0x0000_1800` | `MIE` (bit 3) and `MPIE` (bit 7) are writable. `MPP` (bits 12:11) reads `11`. All other bits read 0. |
| `0x301` | `misa` | writes ignored | per config | `MXL` = 1. Extension bits: `I` (bit 8) or `E` (bit 4), and `M` (bit 12) when `EXT_M`. |
| `0x304` | `mie` | RW | 0 | `MSIE` (bit 3), `MTIE` (bit 7), `MEIE` (bit 11). Other bits read 0. |
| `0x305` | `mtvec` | RW | 0 | `BASE` (bits 31:2). `MODE` (bits 1:0) reads 0: direct mode only. |
| `0x310` | `mstatush` | writes ignored | 0 | Reads 0. |
| `0x320` | `mcountinhibit` | RW | 0 | `CY` (bit 0) stops `mcycle`, `IR` (bit 2) stops `minstret`. Other bits read 0. |
| `0x323` to `0x33F` | `mhpmevent3` to `31` | writes ignored | 0 | Read 0. |
| `0x340` | `mscratch` | RW | 0 | 32 bits. |
| `0x341` | `mepc` | RW | 0 | Bits 31:2. Bits 1:0 read 0. |
| `0x342` | `mcause` | RW | 0 | `Interrupt` (bit 31) and the low five bits of the code. Other bits read 0. |
| `0x343` | `mtval` | RW | 0 | 32 bits. |
| `0x344` | `mip` | writes ignored | 0 | `MSIP` (bit 3), `MTIP` (bit 7), `MEIP` (bit 11) show the registered interrupt inputs. |
| `0xB00`, `0xB80` | `mcycle`, `mcycleh` | RW | 0 | 64-bit count of clock cycles. |
| `0xB02`, `0xB82` | `minstret`, `minstreth` | RW | 0 | 64-bit count of retired instructions. |
| `0xB03` to `0xB1F`, `0xB83` to `0xB9F` | `mhpmcounter3` to `31` and high halves | writes ignored | 0 | Read 0. |
| `0xF11` | `mvendorid` | RO | 0 | |
| `0xF12` | `marchid` | RO | 0 | |
| `0xF13` | `mimpid` | RO | `0x0000_0001` | Incremented when the RTL behaviour visible to software changes. |
| `0xF14` | `mhartid` | RO | 0 | |
| `0xF15` | `mconfigptr` | RO | 0 | |

The table is the same for FULL and TINY. In particular TINY keeps the 64-bit counters: the
privileged specification requires them, and section 10.3 counts their area.

Rules:

- Any CSR address not in the table raises an illegal-instruction exception. That includes the
  unprivileged counters (`cycle`, `time`, `instret`), `mcounteren`, `medeleg`, `mideleg`,
  `menvcfg`, the PMP registers and the debug and trigger registers.
- A CSR instruction that would write a read-only CSR (address bits 11:10 equal to `11`) raises
  an illegal-instruction exception. CSRRS and CSRRC with `rs1 = x0`, and CSRRSI and CSRRCI with
  a zero immediate, do not write and so are legal on read-only CSRs.
- "Writes ignored" means the write is legal, raises nothing and changes nothing.
- `mcause` stores bit 31 and the low five bits of whatever is written. Its exception code is a
  WLRL field: software may rely only on the cause codes of sections 3.3 and 3.4 reading back.
  The reference models differ for other values, so tests write only supported codes.
- A CSR write takes effect after the writing instruction has otherwise completed. Applied to
  the counters: `mcountinhibit` is sampled before the instruction, so the instruction that
  sets `IR` is itself counted and the one that clears `IR` is not, and likewise `CY` gates
  `mcycle` with the value it had at the start of the cycle.
- If a CSR instruction writes `minstret` or `minstreth`, the written value replaces the
  increment for that instruction, so the next instruction reads exactly what was written.
  A write to `mcycle` or `mcycleh` replaces the increment in the cycle the write commits.
  In both cases the 64-bit counter as a whole does not increment, and the half that is not
  written keeps its value.
- `mcycle` counts every clock cycle out of reset, including stall cycles, unless
  `mcountinhibit.CY` is set. `minstret` counts instructions that retire without a trap, unless
  `mcountinhibit.IR` is set. ECALL and EBREAK trap and so are not counted.

### 3.3 Synchronous exceptions

| Cause | Name | Detected in | `mepc` | `mtval` |
|---|---|---|---|---|
| 0 | Instruction address misaligned | EX, on a taken branch or a jump whose target has bit 1 set | PC of the branch or jump | The target address (for JALR, after bit 0 is cleared) |
| 1 | Instruction access fault | IF, when `imem_rsp_err_i` is set | PC of the instruction | PC of the instruction |
| 2 | Illegal instruction | ID | PC of the instruction | The instruction bits |
| 3 | Breakpoint (EBREAK) | ID | PC of the instruction | PC of the instruction |
| 4 | Load address misaligned | EX | PC of the instruction | The data address |
| 5 | Load access fault | MEM, when `dmem_rsp_err_i` is set | PC of the instruction | The data address |
| 6 | Store address misaligned | EX | PC of the instruction | The data address |
| 7 | Store access fault | MEM, when `dmem_rsp_err_i` is set | PC of the instruction | The data address |
| 11 | Environment call from M-mode | ID | PC of the instruction | 0 |

- Exceptions are precise. When the handler starts, every instruction before the faulting one
  has completed, and neither the faulting instruction nor any later instruction has changed a
  register, a CSR or memory. One qualification: a store that receives an error response has
  already been presented to the bus, and what the slave did with it is the slave's business.
- Misaligned loads and stores are not emulated. A halfword access with address bit 0 set, or a
  word access with either of address bits 1:0 set, raises cause 4 or 6 and no bus request is
  made.
- JALR clears bit 0 of its target before the alignment check. A misaligned-target exception is
  raised on the jump or branch itself, so the link register is not written. A branch that is
  not taken never raises it.
- If one instruction qualifies for several exceptions, the one detected in the earliest stage
  wins. The resulting order (fetch access fault; illegal instruction, ECALL or EBREAK;
  misaligned target; misaligned data address; data access fault) is one the privileged
  specification permits. A misaligned data address and a data access fault cannot coincide
  here, because a misaligned access makes no bus request.
- Trap entry: `mepc` and `mtval` as in the table, `mcause` gets the cause with bit 31 clear,
  `mstatus.MPIE` gets `MIE`, `mstatus.MIE` is cleared, and execution continues at
  `mtvec.BASE << 2`.
- MRET: `mstatus.MIE` gets `MPIE`, `MPIE` is set, and execution continues at `mepc`.

### 3.4 Interrupts

| Cause | Source | Pending bit | Enable bit | Priority |
|---|---|---|---|---|
| 11 | Machine external, `irq_ext_i` | `mip.MEIP` | `mie.MEIE` | highest |
| 3 | Machine software, `irq_soft_i` | `mip.MSIP` | `mie.MSIE` | |
| 7 | Machine timer, `irq_timer_i` | `mip.MTIP` | `mie.MTIE` | lowest |

- The three inputs are level sensitive and are registered once inside the core to form `mip`.
- An interrupt is requested while `mstatus.MIE` is 1 and `mip & mie` is not zero. The core
  decides to take it at an instruction boundary: the instruction that is leaving the decode
  stage in a cycle with a request does not execute, and its PC is written to `mepc`. `mcause`
  gets bit 31 set and the highest-priority cause that was pending and enabled in that decision
  cycle. `mtval` gets 0. The `mstatus` update is the same as for an exception.
- The decision stands unless an older instruction still in EX, MEM or WB is an exception, an
  MRET or a FENCE.I. Such an instruction squashes everything younger when it commits, the
  interrupt carrier included (section 5.12), and the decision is made anew when the next
  instruction leaves decode. Otherwise the decision is made once: between it and the trap entry
  (three cycles, plus any wait of the instructions ahead) `mstatus.MIE` and `mie` cannot
  change, but the input may drop. The trap is then still taken, and the handler may find the bit
  clear in `mip`. The privileged specification permits this: the conditions "must be evaluated in a
  bounded amount of time from when an interrupt becomes, or ceases to be, pending" [1]. A
  source is expected to hold its request until software has serviced it. In the same way, a
  higher-priority interrupt that becomes pending after the decision does not change the
  cause; it is taken once the handler enables interrupts again or returns.
- The specification also requires the conditions to be evaluated "immediately following the
  execution of an xRET instruction or an explicit write to a CSR on which these interrupt
  trap conditions expressly depend" [1]. The core meets this: no instruction leaves decode
  between such an instruction and its commit, or it is squashed and decoded again afterwards
  (section 5.12). So after a write that enables a pending interrupt, or an MRET into a state
  with one pending, the next instruction does not execute before the trap is taken.
- Latency. Let `c` be the first cycle in which a request is visible (`mip` holds the
  registered input, `mstatus.MIE` and the enable bit are set). If the request stays visible
  until the decision that stands, the one whose carrier is not squashed, the fetch request for the
  handler is presented in cycle `c + L`. With one-cycle memories and no multiply or divide in EX:

  | Situation in cycle `c` | `L` |
  |---|---|
  | An instruction leaves decode | 3 |
  | Load-use hold in decode (section 5.10, H5) | 4 |
  | CSR instruction in WB, MEM or EX whose write leaves the interrupt enabled | 4, 5, 6 |
  | Taken branch or jump in its first EX cycle | 5 |
  | MRET that returns with `MPIE` = 1, or FENCE.I, in WB, MEM or EX | 5, 6, 7 |
  | Decode is empty | 3 after the cycle an instruction arrives |

  If MRET or FENCE.I is in one of the three stages, the oldest one alone decides, because it
  squashes the rest. Otherwise the largest `L` of the rows that apply counts. The maximum of the
  table is 7. A multiply
  or divide in EX adds its remaining cycles (at most 34), and memory wait states add theirs.
  The table holds for every `FETCH_DEPTH`.
- The request does not always stay visible. An instruction already past decode in cycle `c`
  removes it when it commits if it is an exception (trap entry clears `MIE`), a CSR write
  that clears `mstatus.MIE` or the enable bit, or an MRET with `MPIE` = 0. The same happens
  if the source drops its input before that decision. Then no interrupt is taken and no
  instruction is lost: either no carrier was created, or it was squashed. The interrupt waits
  until it is requested again.

### 3.5 State after reset

- PC is `RESET_PC`. All CSRs hold the reset values in section 3.2.
- Timing after reset is counted from cycle 0, the first full clock cycle in which the core's
  `rst_ni` is high. `mip` and `fetch_en` load at the clock edge that ends cycle 0. So `mip`
  shows the interrupt inputs from cycle 1 on, and the first fetch request, for `RESET_PC`,
  is presented in cycle 1 (section 5.3).
- The integer registers `x1` to `x31` hold unknown values after reset when `RF_RESET` is 0,
  and 0 when it is 1. Software must write a register before reading it in either case.
  (`x0` always reads 0.)
- No bus request is made while reset is asserted.

### 3.6 Implementation-defined choices, collected

| Item | Choice | Basis |
|---|---|---|
| `mtvec.MODE` | Direct only | `mtvec` is WARL |
| WFI | No-op | Privileged specification, WFI section |
| Misaligned data access | Trap, no emulation | The execution environment chooses |
| `mtval` on illegal instruction | Instruction bits | This or 0 is allowed |
| `mtval` on EBREAK, misaligned and access-fault exceptions | The address (PC for EBREAK) | This or 0 is allowed; matches both reference models as configured (checked in M3) |
| `mcause` code width | Five bits plus the interrupt bit | WLRL |
| `mcountinhibit` | Implemented for `CY` and `IR` | Optional register |
| `mhpmcounter*`, `mhpmevent*` | Read-only zero | Privileged specification, hardware performance monitor section |
| Unprivileged counter CSRs | Absent (illegal). Read-only shadows of `mcycle` and `minstret` would be four address decodes, but `time` cannot be provided inside the core, so Zicntr could not be claimed | Zicntr is optional |
| Trigger and debug CSRs (`tselect` and others) | Absent (illegal) | The debug specification defines a trapping `tselect` as "no triggers" |
| PMP CSRs | Absent (illegal) | Zero PMP entries |
| Reserved and unimplemented encodings, non-existent CSRs | Illegal-instruction exception | Behaviour is otherwise unspecified |
| RV32E encodings naming `x16` to `x31` | Illegal-instruction exception | Reserved by the ISA |
| Interrupt taken although its `mip` bit has dropped, or a higher-priority interrupt has become pending, since the decision | Possible; `mcause` reports the cause chosen in the decision cycle (section 3.4) | Privileged specification [1] |
| `x1` to `x31` at reset | Unknown with `RF_RESET` = 0, zero with 1 | The ISA does not define them |

## 4. Interfaces

Signal names end in `_i` for inputs and `_o` for outputs. Active-low signals have an `n`
before the direction suffix. RVFI signals keep the names the riscv-formal framework requires
and have no direction suffix. Sections 4.1 to 4.7 describe `rvp_core`; section 4.8 describes
the macro built around it.

### 4.1 Clock and reset

| Signal | Dir | Description |
|---|---|---|
| `clk_i` | in | Single clock. Every flop is rising-edge triggered. No clock gating, no latches. |
| `rst_ni` | in | Active-low reset. Asserted asynchronously, released synchronously to `clk_i`. |

Flops in `rvp_core` use an asynchronous active-low reset. The core requires that `rst_ni` is
released synchronously to `clk_i`; the top-level wrappers contain the synchroniser (sections
4.8 and 6).

### 4.2 Memory interface protocol

Both memory interfaces use the same two-channel protocol: a request channel with valid and
ready, and a response channel with valid only. The owner column says who must keep each rule:
the core (asserted on the core in simulation and formal) or the slave (assumed in formal,
asserted against the testbench memory models in simulation). Two entries are marked
structural: they are properties of the logic, not of a trace, and section 8.4 says how they
are checked.

| Rule | Owner | Statement |
|---|---|---|
| P1 | both | A request is transferred on a rising clock edge at which `req_valid` and `req_ready` are both 1. |
| P2 | core | Once `req_valid` is 1 it stays 1, and the request payload stays unchanged, until the request is transferred. The core never withdraws or changes a request it has presented. |
| P3 | core (structural) | `req_valid` never depends combinationally on `req_ready` of the same interface. The slave may make `req_ready` depend on `req_valid`. `req_ready` is unconstrained while `req_valid` is 0 and may fall again before a transfer. |
| P4 | slave | Every transferred request gets exactly one response: one cycle with `rsp_valid` = 1. Responses come in request order. `rsp_valid` is 1 only for a transferred request that has not been answered. |
| P5 | slave | A response comes no earlier than the cycle after its request was transferred. There is no upper bound in the protocol; the verification environment assumes one (section 8). |
| P6 | core | There is no response back-pressure. The core is always able to take a response to a request it has made. |
| P7 | core | `rsp_rdata` and `rsp_err` are meaningful only when `rsp_valid` is 1, and when `rsp_err` is 1 the access failed. The core uses `rsp_rdata` and `rsp_err` only when `rsp_valid` is 1 and ignores `rsp_rdata` when `rsp_err` is 1; a slave may drive anything on them otherwise. |
| P8 | both | During reset the core drives `req_valid` to 0. Whenever the core is reset, every slave is reset too, or guarantees by other means that no response to a request transferred before the reset is delivered after the core leaves reset. A slave drops every outstanding request when it is reset and holds `req_ready` and `rsp_valid` at 0 while it is in reset. A slave is never put into reset while the core is out of reset. It may leave reset later than the core; the core then waits for `req_ready`. |
| P9 | slave (structural) | The slave must not make `rsp_valid` or `rsp_err` depend combinationally on `req_valid` or the request payload. (A response belongs to an earlier request, so a correct slave has no reason to.) |

While `req_valid` is 0 the request payload is not meaningful.

A one-cycle synchronous RAM satisfies these rules with `req_ready` tied to 1 (outside reset)
and `rsp_valid` equal to the registered request-transferred signal. It then serves one access
per cycle.

Timing note for the hard macro (not a protocol rule): the budgets of section 9.1 assume that
`req_ready` and the response signals are valid early in the cycle regardless of this cycle's
request outputs, that is, that they come from registers. A slave that derives `req_ready`
from `req_valid` or the address in the same cycle is legal under P3 but must be timed against
the measured output arrival times published with the macro.

Example. Three requests: A is accepted at once, B waits one cycle for `req_ready`, C is
accepted at once but its response takes two cycles.

| Cycle | 0 | 1 | 2 | 3 | 4 | 5 |
|---|---|---|---|---|---|---|
| `req_valid` | 1 | 1 | 1 | 1 | 0 | 0 |
| `req_addr` | A | B | B | C | - | - |
| `req_ready` | 1 | 0 | 1 | 1 | - | - |
| transfer | A | | B | C | | |
| `rsp_valid` | 0 | 1 | 0 | 1 | 0 | 1 |
| response for | | A | | B | | C |

### 4.3 Instruction interface

| Signal | Dir | Width | Description |
|---|---|---|---|
| `imem_req_valid_o` | out | 1 | Fetch request. |
| `imem_req_ready_i` | in | 1 | |
| `imem_req_addr_o` | out | 32 | Address of the instruction. Bits 1:0 are always 0. |
| `imem_rsp_valid_i` | in | 1 | |
| `imem_rsp_rdata_i` | in | 32 | The instruction word. |
| `imem_rsp_err_i` | in | 1 | Fetch failed; becomes an instruction access fault if the instruction is reached. |

- At most `FETCH_DEPTH` fetch requests are outstanding at once, counting those whose responses
  the core will discard.
- Fetches are speculative. The core fetches from addresses it never executes and silently
  discards the responses; an error response to a discarded fetch has no effect. A fetch
  address is either sequential or the target of a control transfer that executes unless an
  older data access faults. Sequential over-fetch reaches at most `FETCH_DEPTH` - 1 words
  beyond a taken branch or jump (the branch itself holds one of the `FETCH_DEPTH` slots until
  the edge before its redirect) and `FETCH_DEPTH` + 1 words beyond an instruction that traps,
  an MRET or a FENCE.I (two younger instructions can sit in EX and MEM while it travels to
  WB). Whatever answers on the instruction interface must therefore be free of read
  side effects, and must answer addresses with nothing behind them with an error, not with a
  hang. With a branch target buffer the distances of this rule do not hold ([predictor.md](predictor.md) section 5).

### 4.4 Data interface

| Signal | Dir | Width | Description |
|---|---|---|---|
| `dmem_req_valid_o` | out | 1 | Load or store request. |
| `dmem_req_ready_i` | in | 1 | |
| `dmem_req_addr_o` | out | 32 | Byte address of the access, as computed by the instruction. |
| `dmem_req_we_o` | out | 1 | 1 for a store, 0 for a load. |
| `dmem_req_strb_o` | out | 4 | Byte lanes used by the access, relative to the word that contains the address. Valid for loads and stores. |
| `dmem_req_wdata_o` | out | 32 | Store data, already shifted to the byte lanes in `strb`. Lanes not in `strb`, and all lanes of a load, are 0. |
| `dmem_rsp_valid_i` | in | 1 | |
| `dmem_rsp_rdata_i` | in | 32 | The whole word at `addr[31:2]`. The core uses only the lanes in `strb`; the others may hold any value. |
| `dmem_rsp_err_i` | in | 1 | Access failed; becomes a load or store access fault. |

- At most one data request is outstanding at a time. The core may present the next request in
  the same cycle in which the response to the previous one arrives, so back-to-back loads and
  stores do not lose a cycle.
- Data requests are not speculative. A request is presented only when it is certain that no
  older instruction will trap or otherwise redirect execution, so every transferred request
  belongs to an instruction that executes, exactly once and in program order. A slave with
  read side effects (a FIFO, a clear-on-read status register) is safe on this interface.
- A store response carries `rsp_err` only; `rsp_rdata` is ignored.
- The slave uses `addr[31:2]` and `strb`. `addr[1:0]` duplicates information in `strb` and is
  provided for slaves that work in byte addresses (the serial-memory bridge in TINY).

### 4.5 Interrupt inputs

| Signal | Dir | Description |
|---|---|---|
| `irq_ext_i` | in | Machine external interrupt, level, synchronous to `clk_i` at the core boundary. |
| `irq_soft_i` | in | Machine software interrupt, level. |
| `irq_timer_i` | in | Machine timer interrupt, level. |

A source holds its request until software has serviced it. A request that is withdrawn
earlier may or may not be taken (section 3.4).

### 4.6 Combinational paths from inputs to outputs

A hard macro is easier to integrate when no output depends combinationally on an input.
`rvp_core` has exactly one such dependence, and it is deliberate:

- `dmem_rsp_valid_i` and `dmem_rsp_err_i` to `dmem_req_valid_o`.

It exists because a new data request may be presented in the cycle the previous response
arrives (full throughput), but only if that response is not an error (precise faults: the
younger access must not happen if the older one faulted). At the core boundary the path is
intended to be two gates deep. Every other core output is a function of registers only; in
particular the instruction request does not depend on any input in the same cycle, which is
the reason for the third FIFO entry (section 5.3).

Every output also depends asynchronously on `rst_ni`, through the reset pins of the flops
that drive it. The structural check of section 8.4 leaves asynchronous reset arcs out of the
comparison.

If place and route shows this path limiting the clock, the fallback is to forbid the overlap,
which costs one cycle for a memory instruction that directly follows another one. That would
be a specification change, and its cost would be measured before it is adopted.

At the macro boundary the timer decode adds to this path and creates a second long one;
section 4.8 lists both.

### 4.7 RVFI trace port

With `RVP_RVFI` defined, `rvp_core` has the RISC-V Formal Interface as an extra output port,
one retirement channel (`NRET` = 1), driven from the commit stage by a separate observer
module. All of it is absent from the synthesised design.

**Standard signals:** `rvfi_valid`, `rvfi_order[63:0]`, `rvfi_insn[31:0]`, `rvfi_trap`,
`rvfi_halt`, `rvfi_intr`, `rvfi_mode[1:0]`, `rvfi_ixl[1:0]`, `rvfi_rs1_addr[4:0]`,
`rvfi_rs2_addr[4:0]`, `rvfi_rs1_rdata[31:0]`, `rvfi_rs2_rdata[31:0]`, `rvfi_rd_addr[4:0]`,
`rvfi_rd_wdata[31:0]`, `rvfi_pc_rdata[31:0]`, `rvfi_pc_wdata[31:0]`, `rvfi_mem_addr[31:0]`,
`rvfi_mem_rmask[3:0]`, `rvfi_mem_wmask[3:0]`, `rvfi_mem_rdata[31:0]`, `rvfi_mem_wdata[31:0]`.

**Fault signals** (the framework's `RISCV_FORMAL_MEM_FAULT` group): `rvfi_mem_fault`,
`rvfi_mem_fault_rmask[3:0]`, `rvfi_mem_fault_wmask[3:0]`.

**CSR groups**, each with `_rmask`, `_wmask`, `_rdata` and `_wdata`: `mstatus`, `misa`, `mie`,
`mip`, `mtvec`, `mscratch`, `mepc`, `mcause`, `mtval`, `mcountinhibit` (32 bits each), and
`mcycle` and `minstret` (64 bits each, as the framework requires). No other CSR has a group.
The riscv-formal configuration names four of the twelve (section 8.4); the others are read by
the project-owned properties and by the lockstep checker. A CSR without a group is checked
through the value its read puts on `rvfi_rd_wdata`.

**Extension signals for lockstep simulation** (not part of the framework):

| Signal | Meaning |
|---|---|
| `rvfi_ext_irq_valid` | 1 in the cycle an interrupt trap commits. `rvfi_valid` is 0 in that cycle. |
| `rvfi_ext_irq_cause[4:0]` | The cause written to `mcause` by that trap. |
| `rvfi_ext_irq_mip[31:0]` | The `mip` value on which the decision in decode was made. |
| `rvfi_ext_mip[31:0]` | The current `mip` value, valid with `rvfi_valid` and with `rvfi_ext_irq_valid`. |

Conventions:

- One `rvfi_valid` pulse per instruction that reaches the commit stage and either retires or
  raises a synchronous exception. `rvfi_order` starts at 0 and increases by 1 per pulse.
- An instruction that raises an exception is reported with `rvfi_trap` = 1, `rvfi_rd_addr` = 0
  and both memory masks 0. `rvfi_pc_wdata` is the handler address.
- A data access fault (causes 5 and 7) additionally has `rvfi_mem_fault` = 1, `rvfi_mem_addr`
  equal to the word address, and the fault mask (`_rmask` for a load, `_wmask` for a store)
  equal to the lanes requested; for a store `rvfi_mem_wdata` shows the data that was to be
  written. A fetch fault (cause 1) has `rvfi_insn` = 0, `rvfi_mem_fault`
  = 1, both fault masks 0 and all register fields 0.
- An instruction displaced by an interrupt is not reported, because it did not execute. The
  interrupt itself is reported on the extension signals.
- `rvfi_intr` is 1 on the first instruction reported after any trap entry (exception or
  interrupt), that is, the first instruction of the handler.
- `rvfi_mode` is 3 and `rvfi_ixl` is 1 always. `rvfi_halt` is 0 always.
- `rvfi_rs1_rdata` and `rvfi_rs2_rdata` are the operand values the instruction used (after
  forwarding). A register the instruction does not read is reported with address 0. The data
  is 0 whenever the address is 0. An exception detected in EX or MEM still reports the
  register addresses and operand values it was evaluated with. One detected in IF or ID
  (causes 1, 2, 3 and 11) reports address 0 and data 0 for both registers, whatever the
  instruction bits are.
- `rvfi_rd_wdata` is 0 whenever `rvfi_rd_addr` is 0, including `rd` = `x0` on a normal
  instruction.
- `rvfi_mem_addr` and `rvfi_mem_wdata` are 0 in a record without a bus access (including one
  that traps because its address is misaligned). Lanes outside the mask read 0 in
  `rvfi_mem_rdata`, and all of it is 0 for a load that gets an error response.
- `rvfi_mem_addr` is the word address (bits 1:0 zero) and the masks are byte lanes, matching
  the data interface and the framework's `RISCV_FORMAL_ALIGNED_MEM` convention.
- CSR groups: `rdata` is the architectural value before the reported instruction and `wdata`
  the architectural value after it, with all mask bits set. A value written by software and
  then legalised appears legalised. A record with `rvfi_trap` = 1 shows the trap-entry values
  of `mepc`, `mcause`, `mtval` and `mstatus` in `wdata`. For `mcycle` and `minstret`, `wdata`
  equals `rdata` unless the instruction writes the counter; counting happens between records.
  `mip` follows the interrupt inputs, which is no instruction's doing either: its `wdata` always
  equals `rdata`, and the next record may start with another value.
- The bus-observer signals the framework's `bus_*` checks need (`RVFI_BUS`) are produced in
  the formal wrapper from the `imem` and `dmem` pins, not by the core.

### 4.8 The macro `rvp_full_top`

`rvp_full_top` is what is hardened for FULL: `rvp_core`, the timer block of section 5.13, the
address decode in front of it, a reset synchroniser and a synchroniser for the external
interrupt.

| Signal | Dir | Description |
|---|---|---|
| `clk_i` | in | Clock. |
| `rst_ni` | in | Reset pad signal, active low. May be asserted and released at any time. It must be held low for at least four clock cycles: that covers the minimum pulse width of the flops' reset pins with margin and gives the slaves time to be reset (rule P8). |
| `rst_sync_no` | out | The reset the core uses: it falls asynchronously with the pad and rises synchronously to `clk_i`. For slaves that have to be reset together with the core (rule P8). |
| `irq_ext_i` | in | External interrupt, level, asynchronous. Synchronised with two flops. |
| `imem_*` | | The instruction interface of section 4.3, unchanged. |
| `dmem_*` | | The data interface of section 4.4, without the requests the timer takes. |
| `rvfi_*` | out | The trace port of section 4.7, passed through, only with `RVP_RVFI`. |

- The internal reset is released at the second rising clock edge after the pad reset is
  released, or at the third if the pad is released too close to the first edge for the
  first synchroniser flop to catch it. Cycle 0 of section 3.5 starts at that edge, and the
  first fetch request is presented in cycle 1.
- Interrupt timing at the macro boundary: `irq_ext_i` passes two synchroniser flops before
  the `mip` register. The timer interrupt is registered once in the timer block and once in
  `mip`; the software interrupt is the `msip` register bit, registered once more in `mip`.
- The timer block uses the same synchronised reset as the core.
- A data request whose address lies in the 64 KiB region at `TIMER_BASE` goes to the timer and
  does not appear on the `dmem` pins. All other requests go to the pins unchanged. Responses
  from the two sources are merged; at most one is outstanding, so they cannot collide.
- `irq_timer_i` and `irq_soft_i` of the core come from the timer block.
- Combinational input-to-output dependence at the macro boundary: `dmem_rsp_valid_i` and
  `dmem_rsp_err_i` to `dmem_req_valid_o`, as in section 4.6, now through the response merge,
  rule S1 and the region select: a few gates. The asynchronous dependence of every output on
  the reset pad is as in section 4.6.
- The core's ready is `dmem_req_ready_i`, also for a timer request, which the timer takes in the
  same cycle. A timer request that finds the pin low is remembered in a flop and taken in the next
  cycle, whatever the pin does. So the region compare is not in the way into the stall logic of
  section 5.8. A timer access costs one cycle more if the slave on the pins is not ready at that
  moment, however long that lasts.
- So the macro also looks at `dmem_req_ready_i` while `dmem_req_valid_o` is 0, when the core has a
  request for the timer. Rule P3 allows any level there, and any level gives correct results. A slave
  should keep its ready at 1 while it is idle, which saves the extra cycle. In a four-state
  simulation the pin must not be unknown after reset, or the first timer access makes the request
  valids unknown.
- The long path the decode creates goes from the address adder in EX through the 16-bit region
  compare to `dmem_req_valid_o`.

## 5. Microarchitecture

### 5.1 Overview

```
              IF               ID               EX                MEM              WB
        +-----------+    +-----------+    +-------------+    +------------+    +-----------+
 imem   | fetch_pc  |    | decode    |    | forward mux |    | wait for   |    | COMMIT    |
 req <--| request   |    | immediate |    | ALU, compare|    | response   |    | regfile wr|
 imem   | fetch FIFO|--->| regfile rd|--->| rs1 + imm   |--->| load align,|--->| CSR rd/wr |
 rsp -->| (head is  |    | fwd select|    | mul/div     |    | sign extend|    | trap, MRET|
        |  IF/ID)   |    | pc + imm  |    | dmem request|    |            |    |           |
        |           |    | load-use  |    |             |    |            |    |           |
        |           |    | CSR hold  |    |             |    |            |    |           |
        |           |    | irq mark  |    |             |    |            |    |           |
        +-----------+    +-----------+    +-------------+    +------------+    +-----------+
              ^                ^             |   ^   ^   dmem     |  ^ dmem          |
              |                |             |   |   |   req -->  |  | rsp           |
              |                |             |   |   +-- forward -+  |               |
              |                |             |   +------ forward ----|---------------+
              |                +------------ | -- write-through -----|---------------+
              +--- redirect: taken branch, --+                       |               |
              |    JAL, JALR (2 cycles)                              |               |
              +--- commit flush: trap, MRET, FENCE.I (4 cycles) ---------------------+
```

```mermaid
flowchart LR
    subgraph IF
        fpc[fetch_pc] --> ireq([imem request])
        irsp([imem response]) --> fifo[fetch FIFO]
    end
    subgraph ID
        dec[decode, immediate]
        rf[regfile read]
        sel[forward selects, pc + imm]
        chk[load-use, CSR hold, irq mark]
    end
    subgraph EX
        fwd[forward muxes] --> alu[ALU, compare]
        fwd --> tgt[rs1 + imm]
        fwd --> md[mul/div]
        tgt --> dreq([dmem request])
    end
    subgraph MEM
        drsp([dmem response]) --> ld[load align]
    end
    subgraph WB
        commit[commit: regfile, CSR, trap]
    end
    fifo --> dec --> fwd
    dec --> sel --> fwd
    rf --> fwd
    alu --> ld
    md --> ld
    ld --> commit
    ld -. forward .-> fwd
    commit -. forward .-> fwd
    commit -. write-through .-> rf
    alu -. redirect, 2 cycles .-> fpc
    commit -. commit flush, 4 cycles .-> fpc
```

The cycle counts on the two flush arrows are for `FETCH_DEPTH` = 3 (section 5.14).

What each stage does and the state it owns:

| Stage | Work | State |
|---|---|---|
| IF | Issues fetch requests, buffers responses, tracks the PC of each buffered instruction. | `fetch_en`, `fetch_pc`, `head_pc`, fetch FIFO (word and error bit per entry), entry count, outstanding count, discard count, request hold register |
| ID | Decodes the instruction at the FIFO head, builds the immediate, reads the register file, compares register numbers for the forwarding, adds `pc + imm` for branches and JAL, detects illegal instructions, ECALL and EBREAK, applies the load-use and CSR holds, marks the instruction if an interrupt is requested. | none (the FIFO head is the IF/ID register) |
| EX | Selects operands (forwarding), runs the ALU, the branch comparison and the address adder, runs the mul/div unit, checks data and target alignment, presents the data request, redirects fetch on a taken control transfer. | ID/EX register, redirect-done flag, mul/div state |
| MEM | Waits for the data response, extracts and extends load data, records an access fault. | EX/MEM register |
| WB | Commits: writes the register file, performs CSR reads and writes, takes traps, executes MRET, flushes and redirects after those, drives the RVFI observer. | MEM/WB register, CSRs, `mip` register |

Pipeline register fields (the RVFI observer keeps its own copies of what it reports):

| Field | ID/EX | EX/MEM | MEM/WB | Notes |
|---|---|---|---|---|
| valid | yes | yes | yes | 0 is a bubble |
| PC (bits 31:2) | yes | yes | yes | |
| operation and class | full decode | reduced | reduced | class: ordinary, load, store, CSR, MRET, FENCE.I, exception carrier, interrupt carrier |
| `rd`, register write enable | yes | yes | yes | |
| forwarding selects (4 bits) | yes | | | made in ID from the `rs1` and `rs2` indices, valid in the first cycle in EX (section 5.9) |
| operand values | yes | | | updated by operand capture (H6) |
| immediate | yes | | | for a branch or JAL the target `pc + imm`, for a cause 2 carrier the instruction word |
| result | | yes | yes | see below |
| cause (5 bits) | yes | yes | yes | carriers only |
| CSR address and operation | yes | yes | yes | CSR instructions only |
| memory size, sign, address bits 1:0 | | yes | | loads and stores |

The result field carries, by class: the ALU, mul/div or link value; the data address in
EX/MEM and the load data in MEM/WB for a load; the write operand (register value or
immediate) for a CSR instruction; and for an exception carrier the value for `mtval` that is
not the PC: the target for cause 0, the data address for causes 4 to 7 and the instruction
bits for cause 2. A cause 2 carrier is created in ID, which has no result field; it carries
the instruction word in the ID/EX immediate field and EX passes it unchanged into the result.
At trap entry `mtval` is selected by cause: the result field for causes 0, 2 and 4 to 7;
`{PC, 2'b00}` for causes 1 and 3; zero for cause 11 and for every interrupt carrier.

### 5.2 Commit model

This is the idea the rest of the control logic hangs on.

1. **WB is the only stage that changes architectural state.** Register file writes, CSR
   writes, trap entry and MRET all happen there, in program order, one instruction per cycle.
2. **The one action that happens before WB is the data bus request in EX.** It is allowed only
   when no older instruction still in the pipeline can cause a flush (rule S1 in section 5.8).
   So a request that reaches the bus always belongs to an instruction that will commit, unless
   that request itself comes back with an error.
3. **Some instructions are flush class.** A flush-class instruction commits alone: in the
   cycle it is in WB, everything younger (IF, ID, EX, MEM) is squashed and fetch restarts at
   an address that WB supplies.

   | Flush class | Restart address | Why it flushes |
   |---|---|---|
   | Exception carrier (an instruction with a recorded exception) | `mtvec` | trap |
   | Interrupt carrier (section 5.12) | `mtvec` | trap |
   | MRET | `mepc` | control transfer decided at commit; changes `mstatus` |
   | FENCE.I | `pc + 4` | younger instructions may be stale code |

4. **CSR instructions are serialised in decode instead.** While a CSR instruction is in EX,
   MEM or WB, no instruction leaves ID (the CSR hold, section 5.8). The instruction behind it
   therefore reads the register file after the CSR instruction has written `rd`, and is
   tested for interrupts against the CSR state the write left behind. Nothing has to be
   squashed or fetched again.
5. Everything in IF, ID, EX and MEM is speculative and can be discarded by clearing valid
   bits. No stage other than WB needs an undo mechanism.

Consequences worth stating (the cycle counts are for `FETCH_DEPTH` = 3 with one-cycle
memories; section 5.14 has the other depths):

- CSR instructions read and write the CSR atomically in WB. There is no CSR forwarding and no
  CSR hazard logic beyond the hold. The price is three lost cycles per CSR instruction.
- A trap costs the same four cycles regardless of the stage that detected the exception.
- The branch redirect from EX is speculative like everything else before WB. If the load or
  store directly ahead of it then faults, the commit flush in the cycle after the error response
  overrides it.
- Cost of an interrupt round trip with a handler that uses five CSR instructions: 5 cycles for
  the entry, 3 for each CSR instruction and 4 for MRET, 24 lost cycles in all.

### 5.3 IF: fetch

State: `fetch_en`; `fetch_pc`, the address of the next request that will be kept; a FIFO of
`FETCH_DEPTH` entries, each an instruction word and an error bit, with its entry count;
`head_pc`, the PC of the entry at the FIFO head; the outstanding count (requests transferred
and not yet answered) and the discard count (how many of those will be dropped), both in the
range 0 to `FETCH_DEPTH`; and a hold register for a request that has been presented but not
accepted, with a flag saying it predates a redirect. A *held* request is one presented in an
earlier cycle and not yet transferred.

Timeline with a one-cycle memory: a request is transferred in cycle `t`, its response is
written into the FIFO at the end of cycle `t + 1`, and the instruction is decoded in cycle
`t + 2`. A response is never visible to ID in the cycle it arrives. The request cycle is the
next-PC selection, and the memory's own address register stands in for a PC register, which
is why an EX-resolved transfer costs the textbook two cycles.

Rules:

- **Enable.** `fetch_en` is 0 in reset and becomes 1 at the clock edge that ends cycle 0
  (section 3.5). No request is presented while it is 0.
- **Request.** A new request is presented when FIFO entries in use plus all outstanding
  requests (kept or to be discarded) is less than `FETCH_DEPTH`. A held request stays
  presented until it is transferred (rule P2). The decision uses registered state only; it
  does not look at whether ID is taking an instruction in the same cycle or at any input.
  The FIFO can therefore never overflow, and the outstanding count never exceeds
  `FETCH_DEPTH`.
- With `FETCH_DEPTH` = 3 and a one-cycle memory this sustains one instruction per cycle: in
  steady state one entry is in use and one request is outstanding. With two entries the same
  rule delivers two instructions every three cycles, and with one entry one instruction every
  three cycles. That is the reason for the third entry.
- **Transfer.** When a kept request is transferred, `fetch_pc` advances by 4.
- **Response.** A response is written to the FIFO tail, unless the discard count is not zero,
  in which case it is dropped and the discard count decreases. A response that arrives while
  nothing is outstanding is ignored.
- **Head.** The FIFO head is the IF/ID pipeline register. `head_pc` advances by 4 when the
  head instruction leaves ID.
- **Redirect to T** (from EX or from WB). The two never occur in the same cycle, because
  section 5.5 suppresses the EX redirect while WB holds a flush-class instruction; `rvp_fetch`
  still gives WB priority, so that its behaviour is defined for any input. In the redirect
  cycle:
  1. The FIFO is emptied and `head_pc` becomes T.
  2. A response that arrives in this cycle is dropped. The new discard count is the number of
     requests transferred before this cycle that are still unanswered after it.
  3. With no held request: the request for T is presented in this cycle if fewer than
     `FETCH_DEPTH` requests are outstanding in the registered count at the start of the cycle
     (a response arriving in this cycle does not lower it), otherwise in the first later
     cycle in which that holds. If it is transferred, `fetch_pc` becomes T + 4; until then
     `fetch_pc` is T.
  4. With a held request: rule P2 forbids changing it. It stays presented; when it is
     transferred, in this cycle or later, it is added to the discard count and `fetch_pc`
     does not advance. `fetch_pc` becomes T and T is requested after it.
  5. A second redirect that arrives while T itself is held treats T as in rule 4.
- When rule 3 delays the target. A redirect from EX is never delayed by it: the redirecting
  instruction held a FIFO entry until the edge before its first EX cycle, so fewer than
  `FETCH_DEPTH` requests are outstanding. (Rule 4 can still make it wait behind a held
  request.) A commit flush can find `FETCH_DEPTH` requests outstanding when the instruction
  memory is slow, or, with `FETCH_DEPTH` = 1, when data wait states let the next fetch start
  shortly before the flush; the target then waits for one response. With one-cycle memories
  on both interfaces the target is never delayed at any `FETCH_DEPTH`.
- **Guarantee.** After a redirect to address T, the next instruction ID sees is the one
  fetched from T, with PC T.

### 5.4 ID: decode

- Full decode of the FIFO head (section 3.1 lists what is legal).
- Immediate generation for the I, S, B, U and J formats.
- Register file read, two ports, combinational. If WB is writing the register being read in
  the same cycle, the read returns the MEM/WB result register instead (write-through).
  `x0` reads 0. The values are in ID/EX from the edge on which the instruction leaves ID.
  The bypass data is the MEM/WB result register, not the write-port data. The two differ
  when WB holds a CSR instruction (the result register holds the CSR write operand, `rd`
  receives the old CSR value), so the bypassed value is wrong in that cycle. That is
  harmless, because the CSR hold lets no instruction leave ID while a CSR instruction is in
  WB; the fact is asserted (section 8.4).
- For a branch or JAL the target `pc + imm` is computed here and stored in ID/EX in the place of
  the immediate, which these instructions do not use otherwise. The adder takes the immediate from the
  instruction word itself, with one bit of the opcode choosing between the two formats, and not from the
  decoder's output, which waits for the check for illegal instructions.
- An instruction that arrives with its fetch error bit set becomes an exception carrier with
  cause 1. An illegal instruction becomes a carrier with cause 2, ECALL with cause 11, EBREAK
  with cause 3.
- If an interrupt is requested (section 5.12) the instruction leaving ID becomes an interrupt
  carrier instead of whatever it decoded to. This takes priority over the instruction's own
  exceptions.
- A carrier of either kind keeps its PC and its valid bit and loses every action: no register
  write, no memory access, no branch, no mul/div, no CSR access. It only travels to WB.
- Load-use hold and CSR hold (section 5.8). Both are evaluated on the instruction as decoded,
  before any conversion to an interrupt carrier.

### 5.5 EX: execute

- **Operand selection.** `rs1` and `rs2` values come, in priority order, from the MEM stage
  result, the WB stage result, or the value stored in ID/EX (section 5.9).
- **ALU.** Add, subtract, the three bitwise operations, set-less-than signed and unsigned, and
  a 32-bit barrel shifter. Operand A is `rs1`, the PC or 0; operand B is `rs2`, the immediate
  or 4.
- **Branch comparison.** Equality and signed/unsigned less-than on the forwarded operands.
- **Address adder.** A second adder computes `rs1 + imm`: the data address of a load or store,
  and the target of JALR. It has no operand multiplexer and never subtracts, which makes the way
  to the data interface shorter than through the ALU. The ALU computes the link value `pc + 4` for
  JAL and JALR, and for a load or store the same sum once more, for the result field.
- **Target.** For branches and JAL it is `pc + imm`, which ID has already added (section 5.4);
  it arrives in the immediate field of ID/EX.
- **Redirect.** A taken branch, JAL or JALR that is not a carrier and whose target is aligned
  redirects IF to the target, provided neither MEM nor WB holds a flush-class instruction
  (the same registered condition as rule S1). The redirect is raised once, in the first cycle
  the instruction spends in EX, even if EX then has to wait. A flag in EX records that the
  first cycle has passed. It is set at the end of that cycle whether the redirect was raised
  or suppressed, so a suppressed redirect is never raised later (the instruction is squashed
  in that cycle or the next).
- **Alignment checks.** A control transfer with a misaligned target, or a load or store with a
  misaligned address, turns the instruction into an exception carrier (causes 0, 4, 6). This
  takes effect in the same cycle: the instruction makes no data request (rule S1, condition
  1), raises no redirect and does not wait in EX.
- **Mul/div.** Section 5.11. The instruction stays in EX until the unit signals done.
- **Data request.** A load or store that is not a carrier presents its request from EX when
  rule S1 allows (section 5.8). The instruction moves to MEM in the cycle the request is
  transferred.
- **Operand capture.** In any cycle in which a valid instruction stays in EX, the forwarded
  operand values are written back into the ID/EX operand registers (hazard H6).

### 5.6 MEM: memory response

- An instruction that made a data request waits here for the response.
- Load data: the addressed byte or halfword is selected from `dmem_rsp_rdata_i` according to
  the low address bits, then sign- or zero-extended. This happens before the MEM/WB register,
  so the WB forwarding path starts at a flop.
- If the response has `dmem_rsp_err_i` set, the instruction becomes an exception carrier
  (cause 5 or 7) with the data address as its `mtval` value.
- Instructions that made no request pass through in one cycle.

### 5.7 WB: commit

One of the following, for a valid instruction:

| Instruction in WB | Action |
|---|---|
| Ordinary | Write `rd` from the MEM/WB result if the instruction has one and `rd` is not `x0`. `minstret` + 1. |
| CSR instruction | `rd` gets the old CSR value (if `rd` is not `x0`); the CSR gets its new value (if the instruction writes); `minstret` + 1 unless the instruction wrote `minstret` or `minstreth`. |
| MRET | `mstatus` update of section 3.3; `minstret` + 1; flush; restart at `mepc`. |
| FENCE.I | `minstret` + 1; flush; restart at `pc + 4`. |
| Exception carrier | Trap entry of section 3.3; no `minstret` increment; flush; restart at `mtvec`. |
| Interrupt carrier | Trap entry of section 3.4 with the cause the carrier brought; no `minstret` increment; flush; restart at `mtvec`. |

Increments of `minstret` are subject to `mcountinhibit.IR` as it was before the instruction.
The CSR read value goes to the register-file write port only; it is not a forwarding source.
WB never stalls. An instruction spends exactly one cycle there.

### 5.8 Pipeline control

A stage is *valid* when it holds an instruction (carriers count), otherwise it holds a bubble.

**Wait conditions**

| Name | True when |
|---|---|
| `mem_wait` | MEM holds an instruction whose data request has been transferred and `dmem_rsp_valid_i` is 0. |
| `ex_wait` | EX holds a mul/div instruction that is not done, or EX holds a load or store (not a carrier) whose request is not transferred in this cycle. |
| `id_wait` | Load-use hold: EX holds an instruction whose ID/EX class is load (whether or not its address turns out to be misaligned) with destination `rd` (not `x0`), and the instruction in ID, as decoded, reads `rd` as `rs1` or `rs2`. The register reads are the ones RVFI reports (section 4.7): an entry with its fetch-error bit set, or an illegal word, reads nothing. The hold applies whether or not an interrupt is requested. Or CSR hold: EX, MEM or WB holds a CSR instruction that is not a carrier. |

**Advance rules** (stalls are rigid: a stage that cannot advance holds everything behind it)

| Transfer | Happens when | Otherwise |
|---|---|---|
| MEM to WB | not `mem_wait` | WB receives a bubble |
| EX to MEM | not `mem_wait` and not `ex_wait` | if MEM advanced, MEM receives a bubble |
| ID to EX (the FIFO head is popped) | ID is valid, not `mem_wait`, not `ex_wait`, not `id_wait`, and no redirect or commit flush in this cycle | if EX advanced, EX receives a bubble |

The table is about instructions, that is, about the valid bits. The other fields of ID/EX load whenever EX
advances and those of EX/MEM whenever MEM does not wait, whether or not an instruction comes with
them. So a bubble may carry the fields of an instruction that stayed behind or was squashed. Everything
that reads a field looks at the valid bit too. The exceptions are two outputs that mean nothing while their own valid is
0: the payload of the data request (section 4.2) and the record of the trace port (section 4.7).

Bubbles are not squeezed out: when MEM waits, EX and ID hold even if EX contains a bubble. This
costs nothing with a one-cycle memory (MEM then never waits) and it makes the load-use
argument simple: the consumer of a load enters EX in exactly the cycle the load enters WB.

**Rule S1: when EX may present a data request**

`dmem_req_valid_o` is 1 exactly when all of these hold:

1. EX holds a load or store that is not a carrier.
2. MEM does not hold a flush-class instruction, and WB does not hold a flush-class
   instruction.
3. Either MEM does not hold an instruction waiting for a data response, or the response is
   arriving in this cycle with `dmem_rsp_err_i` = 0.

Condition 2 uses registered state. Condition 3 is the input-to-output path of section 4.6.
Once the three conditions hold they keep holding until the request is transferred (nothing
older can become flush class any more), which is what makes rule P2 true for the data
interface.

**Flushes**

| Flush | Raised by | Squashes | Restart | Lost cycles (`FETCH_DEPTH` = 3) |
|---|---|---|---|---|
| Redirect | EX: taken branch, JAL, JALR | the FIFO (including the instruction in ID), in-flight fetches | target | 2 |
| Commit flush | WB: any flush-class instruction | the FIFO, in-flight fetches, EX, MEM | from WB (section 5.2) | 4 |

- A commit flush overrides waits. It can never find an instruction in MEM that is waiting for
  a data response, because rule S1 would not have let that instruction make its request.
- A redirect from EX and a commit flush never occur in the same cycle (section 5.5); this is
  asserted. A commit flush can follow a redirect (H25) by one cycle, or by more if the access
  waits for its response: the target path may then have filled the FIFO. That happens only when
  the load or store directly ahead of a taken transfer gets an error response.
- A commit flush aborts a mul/div operation in progress.

### 5.9 Forwarding

For each of the two operands of the instruction in EX, first match wins:

1. `rs` is `x0`: the value is 0.
2. MEM holds a valid instruction that writes `rs`, is not a load, is not a CSR instruction and
   is not a carrier: take the EX/MEM result register (ALU result, mul/div result or link
   value).
3. WB holds a valid instruction that writes `rs`, is not a CSR instruction and is not a
   carrier: take the MEM/WB result register (which may be load data).
4. Otherwise: the value in the ID/EX operand register (read in ID, possibly through the
   write-through path, possibly captured during a wait).

Store data is an operand like any other and uses the same muxes; it is needed in EX because
that is where the request is made.

The register numbers are not compared in EX. The four selects (MEM or WB, for each operand) are
flops that load whenever EX advances (section 5.8): MEM is selected if the instruction then
in EX writes the operand's register, WB if the one then in MEM does. Because stalls are rigid,
these two are in MEM and WB in the instruction's first cycle in EX. From the second cycle on the
selects are 0 and the captured operands are used (H6). While EX holds a bubble a select can be 1 and
means nothing.

The rules above therefore hold for every instruction that is not going to be dropped, and only for
those. In two cases a select can be set for a producer that rules 2 and 3 exclude, and in both the
instruction in EX is dropped:

- The producer is squashed after the select was made. Only an instruction older than both can do
  that, and it squashes the one in EX as well.
- The producer becomes a carrier in EX, after the select was made: a JALR with a misaligned target,
  or a load or store with a misaligned address. The instruction in EX then sees its result register
  instead of the old register value, and may leave EX in another cycle than with the old value. The
  commit flush of the producer drops it, and rule S1 keeps it from making a request until then.

An interrupt carrier has the operands and selects of the instruction it replaces. Nothing uses its
result, because `mtval` is 0 for an interrupt.

Both forwarding sources are registers. Case 2 excludes loads: the load-use hold and the rigid
stall rule guarantee that the instruction in EX never needs the result of an instruction of
class load that is still in MEM. CSR instructions are excluded from both cases because of the
CSR hold: while one is in MEM or WB, EX holds a bubble, so there is nothing to forward to, and
the exclusion keeps the CSR read multiplexer out of the forwarding paths. Both facts are
asserted in the RTL and checked formally.

### 5.10 Hazard table

| # | Situation | Resolution | Cost in cycles (`FETCH_DEPTH` = 3, one-cycle memories) |
|---|---|---|---|
| H1 | EX needs a register written by the instruction in MEM (not a load) | Forward the EX/MEM result | 0 |
| H2 | EX needs a register written by the instruction in WB | Forward the MEM/WB result | 0 |
| H3 | Both MEM and WB write the register EX needs | MEM wins (it is the younger producer) | 0 |
| H4 | ID reads a register that WB writes in the same cycle | Write-through of the MEM/WB result. Not relied on while WB holds a CSR instruction: nothing leaves ID then (H13) | 0 |
| H5 | ID needs a register written by a load that is in EX | Load-use hold: hold ID, bubble into EX; the value is then forwarded from WB | 1 |
| H6 | An instruction waits in EX while the producers of its operands leave MEM and WB | Operand capture: forwarded values are written back into ID/EX every waiting cycle | 0 |
| H7 | Taken branch, JAL or JALR in EX | Redirect: squash ID and in-flight fetches | 2 |
| H8 | Mul/div in EX | `ex_wait` until done | section 5.11 |
| H9 | Data request not accepted (`dmem_req_ready_i` = 0) | `ex_wait` | wait states |
| H10 | Data response not yet received | `mem_wait`: MEM, EX and ID hold | wait states |
| H11 | Load or store in EX directly behind another memory instruction | Request presented in the cycle the older response arrives | 0 |
| H12 | Load or store in EX behind a flush-class instruction, or behind an access that is faulting in this cycle | Rule S1: request suppressed; the instruction is squashed by the commit flush | none (it is discarded) |
| H13 | CSR instruction in EX, MEM or WB | CSR hold: nothing leaves ID until it has committed | 3 |
| H14 | MRET or FENCE.I | Commit flush | 4 |
| H15 | Synchronous exception | Commit flush to `mtvec` | 4 |
| H16 | Interrupt | The instruction leaving ID becomes a carrier; commit flush to `mtvec` | 5 (the carrier's slot plus 4) |
| H17 | Instruction reads `rd` of the CSR instruction ahead of it | CSR hold: it reads the register file after the write | included in H13 |
| H18 | Interrupt enable or pending state changed by a CSR instruction or MRET just ahead | CSR hold, or squash and decode again after MRET; the request is evaluated on the new state | included in H13, H14 |
| H19 | Load from an address written by a store just ahead | None needed: accesses reach the bus one at a time, in program order | 0 |
| H20 | `x0` as source or destination | Never forwarded, never written, always reads 0 | 0 |
| H21 | Branch or jump in EX behind a flush-class instruction | Redirect suppressed; the instruction is squashed by the commit flush | none |
| H22 | Taken branch or jump held in EX by `mem_wait` | Redirect raised once, in the first EX cycle | the larger of 2 and the wait: the target is fetched while the branch waits |
| H23 | Consumer of a load that is still waiting in MEM, two instructions behind it or behind a bubble | Rigid stall: it reaches EX when the load reaches WB | wait states only |
| H24 | Mul/div finishes while MEM waits; mul/div aborted by a commit flush | The unit holds its result until the instruction leaves EX; an abort returns it to idle | wait states only |
| H25 | Redirect or commit flush with fetch responses outstanding or arriving in the same cycle; commit flush one or more cycles after a redirect | Section 5.3, redirect rules 2 to 5 | 0 with one-cycle memories on both interfaces |
| H26 | Redirect while a fetch request is presented but not accepted | The old request is completed and its response discarded, then the target is requested | wait states |

### 5.11 Multiply/divide unit

One unit, in EX, shared registers, started when a mul/div instruction that is not a carrier
enters EX. Operands are latched in the first cycle. Keeping that cycle free of arithmetic
keeps the forwarding muxes out of the multiplier and subtracter paths; it is a candidate for
the timing work of section 9.1 in the other direction (remove the cycle, lengthen the path).
The instruction leaves EX at the end of the unit's last cycle; the result of that cycle goes
straight into the EX/MEM result field and is forwarded from there like an ALU result.

The unit runs regardless of `mem_wait`. If EX cannot advance when the last cycle completes,
the unit holds its result and its done state until the instruction leaves EX. A commit flush
returns it to idle from any state.

**Multiply.** Shift-and-add, `MUL_STEP` bits of the multiplier per cycle, least significant
first. The multiplicand is extended by one bit (sign-extended for MULH and MULHSU, zero-
extended for MULHU; for MUL it does not matter). Each cycle adds `multiplicand * digit` to the
high part of the product register and shifts the whole register right by `MUL_STEP` bits
(arithmetic shift). Every digit is unsigned except the last one, which is taken as a signed
two's-complement digit when the multiplier is signed (MULH). The digit's partial products and
the high part are reduced by carry-save adders to two words, and one carry-propagate adder adds
these; the RTL spells this out because synthesis otherwise puts two such adders in series. The last of the
`MD_WIDTH / MUL_STEP` iterations completes the double-width product; MUL returns the low half,
the others the high half. That iteration is not written back: its result goes through the
multiplier, the adder and the result multiplexers straight to EX/MEM, and while the
instruction is held the register keeps its value and the same path delivers the result again.

**Divide.** Restoring division on magnitudes, one quotient bit per cycle. After the latch
cycle, a preparation cycle takes absolute values for DIV and REM; `MD_WIDTH` iterations
follow; a final cycle fixes the signs and delivers the result. The quotient is negated when
the operand signs differ and the divisor is not zero. The remainder takes the sign of the
dividend. With these two rules the division-by-zero and overflow results of section 3.1 come
out of the datapath. The condition on the divisor in the first rule is the only thing done for
them; there is no separate path for these results.

**Latency** (cycles the instruction occupies EX when MEM does not wait; confirmed in M2 by the
unit test, by proof on the unit and by the cycle costs of the directed test for H8; any change
from this table is recorded in section 16):

| Operation | Cycles in EX | FULL (`MUL_STEP` = 8) |
|---|---|---|
| MUL, MULH, MULHSU, MULHU | 1 + 32 / `MUL_STEP` | 5 |
| DIV, DIVU, REM, REMU | 1 + 1 + 32 + 1 | 35 |

Latency does not depend on operand values. Fixed latency is chosen for simpler verification
and for fixed cycle counts in directed tests and formal depth planning; no requirement of
this core needs data-independent timing. The cost is that dividing small numbers is as slow
as dividing large ones.

`MUL_STEP` trades cycles against logic depth and area: each doubling halves the iteration
count and roughly doubles the number of partial products added per cycle. Estimated cost of
the baseline values, to be replaced by measurements in M5: published deltas for a comparable
core [2] imply several thousand multiplies per CoreMark iteration, so four lost cycles per
multiply cost on the order of 8% of CoreMark/MHz, and eight lost cycles (`MUL_STEP` = 4)
about twice that. Dhrystone executes one multiply and one divide per run; the 35-cycle divide
costs it roughly 7 to 9% of DMIPS/MHz. The value 8 is a starting point. It is swept in the
physical-design milestone, and the final choice is the one that maximises CoreMark per second
at signoff, not CoreMark/MHz alone.

For riscv-formal runs with `RISCV_FORMAL_ALTOPS` defined, the unit returns the framework's
substitute function of the operands instead of the real product or quotient. The handshake
and the latency are unchanged. Section 8.4 says what that does and does not establish, and
what happens if the divide latency makes those checks too slow.

### 5.12 CSR unit, traps and interrupts

All CSR state lives in `rvp_csr`. It is read and written only by the instruction in WB, with
one exception: the interrupt request is read in ID.

**Interrupt sequencing.** An interrupt needs an instruction boundary and a PC for `mepc`. The
core obtains both by converting one real instruction into an interrupt carrier:

1. `irq_req` = `mstatus.MIE` and (`mip & mie` is not zero). All three terms are registers.
2. While `irq_req` is 1, each instruction that leaves ID does so as an interrupt carrier. It
   has had no effect on anything yet, and as a carrier it will have none. The carrier takes
   with it the highest-priority cause pending and enabled in that cycle.
3. The first carrier to reach WB takes the trap with the cause it carries. Its commit flush
   discards the younger carriers, and trap entry clears `mstatus.MIE`, which ends the request.

Why the decision made in ID is still right at commit: between the cycle a carrier leaves ID
and the cycle it reaches WB, `mstatus` and `mie` cannot change. The instructions that change
them are CSR instructions, MRET and trap entries. A CSR instruction ahead holds ID until it
has committed, so no carrier is created behind it before its write has taken effect. An MRET
or a trap ahead is flush class and squashes the carrier; the instruction is decoded again
under the new state. Only `mip` can change in between, since it follows inputs; section 3.4
states what that means for software.

If ID holds no instruction (for example while a slow fetch is in progress), no carrier is
created until one arrives.

**Trap vector.** Direct mode: the handler address is `{mtvec.BASE, 2'b00}` for every cause.

### 5.13 Timer block

`rvp_timer` is a bus slave on the data side inside the top-level wrapper. It provides the
machine timer and the software interrupt at the addresses of the conventional CLINT layout:

| Offset from `TIMER_BASE` | Register | Reset | Access |
|---|---|---|---|
| `0x0000` | `msip`: bit 0 drives `irq_soft_i`; bits 31:1 read 0 and ignore writes | 0 | RW |
| `0x4000`, `0x4004` | `mtimecmp` low and high words | all ones | RW |
| `0xBFF8`, `0xBFFC` | `mtime` low and high words | 0 | RW |

- `mtime` increases by 1 every clock cycle. `irq_timer_i` is the registered value of
  `mtime >= mtimecmp` (unsigned, 64 bits), so no interrupt is pending out of reset. The
  clock frequency is not known to the hardware; software converts ticks to time.
- A write to either word of `mtime` replaces the increment of the whole 64-bit counter in
  that cycle: the strobed bytes take the written value and every other byte of both words
  keeps its value. (The same rule as for `mcycle`, section 3.2.)
- Requests in the timer's 64 KiB region go to the timer and never appear on the macro's data
  pins. Any other offset in the region returns an error response.
- The timer block takes a request in the cycle in which it is presented and responds in the next
  cycle, like a one-cycle RAM. When the macro presents it is section 4.8.
  Writes use the byte strobes and take effect at the clock edge at which the request is
  transferred. Reads return the whole word as it was in the cycle the request was
  transferred.
- The timer is reset by the same synchronised reset as the core.
- Cost: the region decode sits behind the EX adder on the request-valid pin and on the timer's own
  request input (section 4.8).

### 5.14 Cycle costs

These follow from the sections above. The table and the formula are for `FETCH_DEPTH` = 3
with one-cycle memories on both interfaces, that is, for FULL with the zero-wait memory
model. They are the figures the directed cycle-cost tests check (section 8.2).

| Event | Cycles lost |
|---|---|
| Taken branch, JAL, JALR | 2 |
| Load followed directly by a consumer of its result | 1 |
| Multiply (`MUL_STEP` = 8) | 4 (5 in EX instead of 1) |
| Divide or remainder | 34 |
| CSR instruction | 3 |
| MRET, FENCE.I | 4 |
| Synchronous exception entry | 4, counted from the trapping instruction's commit |
| Interrupt entry | 5 (the displaced instruction's slot plus 4) |
| Everything else | 0 |

So:

`CPI = 1 + 2 * f_taken + 1 * f_loaduse + 4 * f_mul + 34 * f_div + 3 * f_csr + 4 * f_flush`

where each `f` is the fraction of executed instructions of that kind. With 12% taken control
transfers and 5% load-use pairs the formula gives about 1.3 before multiplies and divides;
branch-heavy code (up to 20% taken, 10% load-use) reaches 1.5. These are estimates from the
formula. Measured: 1.46 on CoreMark and 1.35 on Dhrystone with `-O2`; `results/bench/cpi.txt` has the
fractions, and the formula accounts for every cycle of both programs.

**Other depths.** With `FETCH_DEPTH` = 2 or 1 the fetch unit delivers two instructions or one
instruction every three cycles (section 5.3). The base is then 1.5 or 3 cycles per
instruction, and the idle fetch slots absorb part of each cost. With one entry the costs are
fixed: 0 for a taken transfer and for a load-use pair, 1 for a CSR instruction, 2 for MRET,
FENCE.I and an exception entry, 5 for an interrupt entry, and for a multiply or a divide the
cycles in EX less three, but not less than 0 (two cycles less than in the table; 0 for a
multiply with `MUL_STEP` = 16 or 32). With two entries each cost is the three-entry figure or one
less, depending on where the instruction falls in the fetch pattern of two requests and a
gap, so no fixed figure is specified. These figures come from cycle models of the rules
written during the review of revision 0.2, not from RTL. The one-entry figures are checked by
directed tests when a configuration runs with `FETCH_DEPTH` = 1, and section 16 records any
correction.

## 6. Reset and unknown values

**Reset state.** All pipeline valid bits 0, `fetch_en` 0, fetch FIFO empty with no outstanding
requests, discard count 0, hold register empty, redirect-done flag 0, mul/div idle, all CSRs
at their reset values, `fetch_pc` and `head_pc` equal to `RESET_PC`.

**Reset domain.**

- The synchroniser (`rvp_rst_sync`, two flops) sits in the top-level wrapper. Its own flops
  are reset asynchronously by the pad signal and shift in a constant 1, so assertion is
  immediate and release takes two clock edges.
- Constraints: the path from the reset pad to the synchroniser flops, and from the external
  interrupt pad to the first flop of its synchroniser, is asynchronous by intent and is
  declared as such. The synchronised reset is a normal timed net: static timing checks
  recovery and removal on every reset pin, at every corner, and the worst of each is
  reported with the results.
- Those checks cover the release. Assertion is asynchronous: outputs can change in the middle
  of a cycle, a bus transfer in progress is cut off, and memory contents written in that
  cycle are not guaranteed.

**Which flops are reset.**

- Every flop outside the register file has an asynchronous reset, including pipeline payloads
  and operand registers that a valid bit already qualifies. Reasons:
  1. The two target cell libraries differ. sky130 has a plain flop (20.0 um^2) and a reset
     flop (25.0 um^2). The IHP library used by the open Tiny Tapeout shuttle has only flops
     with a reset pin, so there an unreset register saves nothing and costs a tie cell.
  2. An asynchronous reset uses the flop's own pin. A synchronous reset would put a gate in
     front of every D input, and on IHP it would need the tie cell as well.
  3. Gate-level simulation starts from a fully known state, apart from the register file, and
     one RTL style serves both libraries.
- The price on sky130 is 5 um^2 for each flop that would otherwise need no reset (pipeline
  payloads, fetch FIFO words and mul/div data registers, roughly 500 to 550 flops): about
  2,500 to 2,800 um^2, an estimated 1 to 2% of the macro's cell area. The CSRs, the timer,
  the PCs and the control flops need their reset values anyway. That is accepted for
  reason 3.
- The register file is the exception, controlled by `RF_RESET`. It is the largest block of
  flops (992 in FULL), so on sky130 leaving it unreset saves about another 5,000 um^2. On IHP
  it is reset, for reason 1. Both settings are measured in the physical-design milestones and
  the table in section 2 is updated if the numbers disagree with this reasoning.

**Unknown values.** With `RF_RESET` = 0 the register file holds unknown values until written.
An unknown register value can enter EX through any instruction that reads the register,
including a wrong-path instruction that is later squashed behind a flush-class instruction.
A squashed instruction cannot pass it on to architectural state or to the data bus: it makes
no data request (rule S1) and writes nothing. It raises no redirect either, with one
exception: a branch or jump directly behind a load or store raises its redirect before that
access is known to fault, because the gate of section 5.5 uses registered state (section
4.3). If such a branch or jump reads a register that was never written, the fetch address,
and for a conditional branch the fetch state behind it, are unknown in a four-state
simulation, although the architectural result is still right. The start-up code therefore
writes `x1` to `x31` before the first load or store and before anything reads them. "Anything"
includes a squashed instruction: a wrong-path load or store that uses an unwritten register as
its base, behind any flush-class instruction, makes the stall and fetch state and the valid bits of ID/EX and EX/MEM
unknown for the one or two cycles until the commit flush clears it. No request valid and no qualified output
becomes unknown then, but some RTL assertions fail in a four-state simulation, because they look
at that state. Every test program obeys the rule, and check 2 below relies on it. The redirect is deliberately not
gated on `dmem_rsp_err_i`: that would add an input-to-output path to the instruction request
(section 4.6). Checks:

1. RTL simulation under Verilator with the register file initialised to random values,
   different on every seed, with the lockstep comparison on (the reference model is given the
   same initial values).
2. A four-state RTL run under Icarus Verilog and the gate-level simulation of the final
   netlist, both from reset, asserting that from the first clock edge after reset release
   neither request valid is ever unknown, and that no output qualified by a valid is unknown
   while that valid is 1. The programs include a load and a store that receive error
   responses, each directly followed by a JALR and by a taken conditional branch.
3. A reset in the middle of a run, at RTL and at gate level, followed by a normal run.
4. A count of flop cell types in the synthesised netlist, which must show unreset flops in
   the register file only.

An unknown value at gate level is treated as a bug until a written analysis shows it to be
simulator pessimism; such an analysis is recorded with the limitations. The formal runs add
evidence of a different kind: they start every unreset flop from an arbitrary value.

One such analysis was needed. In the final netlist `dmem_req_we_o`, `dmem_req_strb_o` and
`dmem_req_wdata_o` are unknown in some cycles in which `dmem_req_valid_o` is 0 and the RTL shows
numbers. The data fields of ID/EX load whenever the stage can take something (section 5.8), also a word
that was fetched behind the end of the program or came with an error response, and in a four-state
simulation these words are unknown. The RTL decodes an unknown word by the default branches of
its case statements and gets a number; gates pass the unknown on. On silicon the word is some number,
and so are the three outputs, with no meaning while the valid is 0. The evidence: with numbers in place
of the unknown words the netlist and the RTL agree on every pin in every cycle, and the equivalence
proof of section 9.1 holds for every value of the inputs. The comparison in section 9.1 is made both ways.

## 7. Modules and coding rules

| File | Module | Contents |
|---|---|---|
| `rtl/rvp_pkg.sv` | package | Opcodes, CSR addresses, cause codes, control-bundle types |
| `rtl/rvp_core.sv` | `rvp_core` | The pipeline: stage registers, forwarding, stall and flush control |
| `rtl/rvp_fetch.sv` | `rvp_fetch` | IF: request generation, fetch FIFO, redirect handling |
| `rtl/rvp_decode.sv` | `rvp_decode` | Instruction decoder and immediate generator (combinational) |
| `rtl/rvp_regfile.sv` | `rvp_regfile` | 31 or 15 registers, two read ports, one write port. The write-through mux has its own bypass-data input, driven with the MEM/WB result (section 5.4) |
| `rtl/rvp_alu.sv` | `rvp_alu` | ALU and barrel shifter (combinational) |
| `rtl/rvp_muldiv.sv` | `rvp_muldiv` | Multiply/divide unit |
| `rtl/rvp_csr.sv` | `rvp_csr` | CSR registers, trap entry and return, interrupt request |
| `rtl/rvp_rvfi.sv` | `rvp_rvfi` | RVFI observer: the registers that carry trace data to the port. Instantiated only with `RVP_RVFI` |
| `rtl/rvp_timer.sv` | `rvp_timer` | `mtime`, `mtimecmp`, `msip` as a data-bus slave |
| `rtl/rvp_rst_sync.sv` | `rvp_rst_sync` | Two-flop reset synchroniser |
| `rtl/rvp_sync2.sv` | `rvp_sync2` | Two-flop synchroniser for the external interrupt |
| `rtl/rvp_full_top.sv` | `rvp_full_top` | FULL macro (section 4.8) |
| `rtl/rvp_qspi_bridge.sv` | `rvp_qspi_bridge` | TINY: serial-memory bridge (section 10.2, `docs/bridge.md`) |
| `rtl/rvp_tiny_sys.sv` | `rvp_tiny_sys` | TINY: core, bridge, timer, GPIO, address decode, synchronisers |
| `flow/tiny/src/project.v` | `tt_um_dcgursoy_rv32e` | TINY: Tiny Tapeout wrapper, wires only |

Coding rules:

1. One language subset for every tool. The RTL must be accepted unchanged by Verilator 5.054
   (simulation, and `--lint-only -Wall` with no warning switched off for the core files), by
   Icarus Verilog 13.0 with `-g2012`, and by the built-in Yosys Verilog front end, which is
   what riscv-formal and the default LibreLane synthesis step use. The subset is established
   by measurement: `scripts/selftest/sv_subset.sv` exercises every allowed construct and is
   run through all of these tools, including both Yosys builds in use, as part of
   `make test`. Results so far:
   - Accepted by all: `logic`, `always_ff` with asynchronous reset, `always_comb`, packages
     with parameters, enumerations, packed structs and functions, package items named with
     explicit scope (`rvp_pkg::name`), struct-typed ports, size casts, unpacked arrays,
     `.name` port connections, generate-if, `for` loops in `always_ff`, `casez`, `$clog2`,
     signed multiplication, an elaboration-time `$error` inside generate-if (the parameter
     checks of section 2), and immediate `assert` and `cover` statements in a block clocked
     by `clk_i` and enabled by `rst_ni`.
   - No common spelling, so not used: a package constant inside a package function (Yosys
     needs the scope and otherwise makes an undriven wire with only a warning; Icarus
     rejects the scope there), and a conditional operator with two enumeration literals as
     its arms (Icarus asks for a cast). The scripts treat the Yosys warnings "implicitly
     declared" and "used but has no driver" as errors.
   - Rejected by the Yosys front end, so not used: `import` in any position, `return` in a
     function (the result is assigned to the function name instead), and
     `assert (...) else $error(...)`.
   - Rejected by Icarus Verilog and by the Yosys front end, so not used in anything they
     read: `bind` and `assert property`. Verilator accepts `bind`, and rule 4 uses it in a
     file only Verilator reads.
   - Stops SBY, so not used: assertions in the else branch of a block that has an
     asynchronous reset.
   - Tool behaviour the build scripts allow for. Verilator reports an elaboration-time
     `$error` as the warning USERERROR and builds past it when warnings are not fatal, so
     every Verilator command passes `-Werror-USERERROR`. An assertion block reads `rst_ni`
     in a clocked block, which Verilator reports as SYNCASYNCNET; lint therefore runs twice,
     once without `RVP_ASSERT` and with every warning on, and once with `RVP_ASSERT` and that
     one warning off. Icarus prints a failed assertion and exits with status 0, so the run
     scripts search its log. The self-test builds a variant with a false assertion and
     requires both simulators and SBY to report it.
   - Not used by rule: `unique` and `priority` (the Yosys front end turns them into
     attributes that can make synthesis differ from simulation; plain `case` with a `default`
     arm is used), interfaces, assignment patterns (`'{...}`), `inside`, type parameters,
     unpacked-array assignment, assertions with sequences.
2. No latches, no clock gating cells, no negative-edge flops, no `initial` blocks in
   synthesised code, no tristates.
3. Sequential logic only in `always_ff` with the reset style of section 6. Combinational logic
   in `always_comb` or `assign`, with defaults assigned first so no path can infer a latch.
4. Assertions are guarded by `RVP_ASSERT` and use the form measured under rule 1.
   Pipeline-event coverage lives in a separate module that the testbench attaches to the core
   with a `bind` statement in a file only the Verilator build reads; nothing that Yosys or
   Icarus reads uses a hierarchical reference. The property module of
   `formal/props/` declares wires under the hierarchical names of the registers it looks at,
   with the Yosys attribute `hierconn`, which `flatten` connects; the RTL knows nothing of it. The protocol checker is an ordinary module
   instantiated on the interface pins. The synthesised design contains none of these. The
   number of assertions in the elaborated formal design is checked against the expected
   count, so a wrong macro name cannot silently remove them.
5. One module per file, the file named after the module, with a header comment saying which
   section of this document it implements.
6. The Tiny Tapeout wrapper is written so that the plain Yosys Verilog front end accepts it
   and is listed first in the source list, because the Tiny Tapeout tools check its ports
   that way.

## 8. Verification plan

Each layer below catches a different class of bug. The matrix in 8.7 shows which property is
covered by which layer. Detailed test lists live in `docs/verification.md`, written during M1.

### 8.1 Devices under test and simulation environment

| Layer | Device under test |
|---|---|
| riscv-formal and project properties | `rvp_core` in both configurations; `rvp_muldiv` and `rvp_timer` alone; the wrapper logic of `rvp_full_top` with the core replaced by any core that keeps the interface rules |
| RTL simulation: directed tests, architecture tests, random lockstep, benchmarks | `rvp_full_top` with `RVP_RVFI` from M3 on. `rvp_core` with `RVP_RVFI` in M1 and M2, before the CSRs and the timer exist, and afterwards for the tests that drive all three interrupt inputs directly (section 8.2). For the TINY core configuration, the same two devices with the TINY parameters |
| TINY system tests | the Tiny Tapeout top with flash and RAM models |
| Gate level | the `rvp_full_top` netlist (no RVFI); the Tiny Tapeout top netlist |

**Testbench.** One SystemVerilog top (`tb/tb_top.sv`) holds the memory models, the protocol
checker, the end-of-test logic and a pin-trace writer. Verilator 5.054 and Icarus Verilog
13.0 both run it. Under Verilator a lockstep checker written in C++ and linked with Spike
attaches through DPI; Icarus runs are self-checking only.

- Memory models obey section 4.2 with three timing modes: zero-wait (ready always 1,
  response next cycle); random (ready and response delay drawn per access from a seeded
  generator, new requests accepted while earlier responses are pending); and slow (long
  fixed delays, for timeout and liveness testing). Address ranges can be configured to
  return error responses.
- The protocol checker is instantiated in the testbench on the pins of both interfaces (it
  is not bound; section 7, rule 1). It asserts the core's rules on the DUT and the slave's
  rules on the testbench's own memory models, so a broken model cannot hide a bug. The same
  module is instantiated in the formal wrappers, where its slave-side rules become
  assumptions. For rule P7 the memory models drive random values, and in the Icarus runs
  unknown values, on the response data and error signals whenever the rule lets the core
  ignore them.
- A bus scoreboard checks that every transferred data request matches exactly one RVFI
  record, in order: address, direction, strobes, write data, and the lanes read.
- Programs end by writing to a `tohost` address; a watchdog ends a hung simulation as a
  failure.

**Lockstep comparison with Spike.** For every `rvfi_valid` pulse the reference executes one
instruction, and the checker compares PC, instruction word, destination register and value,
memory address, data and byte mask, trap status and next PC. A mismatch stops the simulation
in that cycle and prints both sides. Spike keeps its own memory image, loaded with the same
program; store data and load data are compared.

- Synchronous traps: the trapping record steps the reference once; it must trap on the same
  PC and retire nothing. `mepc`, `mcause`, `mtval` and `mstatus` are compared through the CSR
  groups of the next record.
- Interrupts: the reference does not predict them. On `rvfi_ext_irq_valid` the checker writes
  `rvfi_ext_irq_mip` into the reference's `mip`, steps it once, and requires that it enters
  the trap with the same cause and retires nothing; then it clears the bits again. This is
  the method of the lowRISC Ibex co-simulation environment [7], adapted to upstream Spike,
  which has no hook for it: the trap-without-retirement case is detected from the
  reference's own instruction counter. The stepping method has been tried on the pinned
  Spike: `scripts/selftest/spike_step.cc`, part of `make test`, steps Spike as a library and
  shows a synchronous trap, a bus error injected by the harness and an interrupt injected
  through `mip` each taking one step in which nothing retires.

**Reference-model reconciliation.** The reference is upstream Spike at the pinned commit,
built with the ISA string of section 2, privilege modes `m`, zero PMP regions, zero triggers
and WFI as a no-op. Spike and this core make different legal choices in a few places. Every
known difference is listed here with the one way it is handled. Construction and generator
constraints are preferred over fix-ups. Anything outside the table is a failure; a new row is
a specification change recorded in section 16.

| Item | This core | Spike at the pin | Handling |
|---|---|---|---|
| `misa` writes | ignored | can clear extension bits | never generated in lockstep; a self-checking directed test covers it |
| `mtvec` bit 0 | reads 0, direct mode | kept, vectored mode works | generator writes only values with bits 1:0 zero; self-checking test for the read-back |
| `mcause` values with unsupported codes | low five bits kept | all bits kept | never generated; rule in section 3.2 |
| `mcountinhibit` | `CY`, `IR` writable | read-only zero without Zicntr | writes, and counter reads after an inhibit, are kept out of lockstep; self-checking directed tests. The external tests that do so run without the comparison (`docs/verification.md`) |
| `marchid`, `mimpid` | 0 and 1 | 5 and 0 | reads kept out of lockstep; self-checking test of the constants |
| Trigger CSRs `0x7A0` to `0x7A8` | absent, trap | present, read 0 | never generated in lockstep; self-checking test that they trap |
| `mip` reads | registered inputs | not driven by the testbench except at an interrupt | value copied from the DUT and counted; a property checks that `mip` equals the registered inputs |
| `mcycle`, `mcycleh` reads | cycle count | instruction count | value copied from the DUT and counted; a directed test checks `mcycle` against a testbench cycle counter |
| Timer registers (`mtime`) | cycle count | Spike's own device is not used | read data copied from the DUT and counted; timer unit tests check the register itself |
| RV32E, CSR instruction with `rd` above 15 | traps, CSR unchanged | writes the CSR, then traps | never run in lockstep; self-checking test and a formal property that no CSR changes |
| RV32E, FENCE with upper register fields | executes | executes (Sail traps) | not generated |

Every copied value is counted and the counts are reported per run, so a growing number of
fix-ups is visible.

### 8.2 Test layers

| Layer | What | Purpose |
|---|---|---|
| Unit | ALU, mul/div, fetch unit under random protocol stimulus, decoder against a table, timer registers and compare across the 32-bit boundary, address decode and error response | Find datapath bugs where they are cheap to debug |
| Directed | Hand-written assembly, self-checking and run in lockstep: one test per hazard-table row (H1 to H26), per exception cause, per interrupt source with the arrival time swept over every cycle of a fixed instruction sequence and with the input dropped again before the decision (during a CSR hold, a load-use hold and a divide) and after it (carrier in EX, MEM and WB), CSR access rules, the cycle costs of section 5.14 | Each hazard row, exception cause and interrupt source has a directed test; 8.8 measures on seeded faults how well the layers detect broken rules |
| Architecture tests | The official `riscv-arch-test` suites (details below) | Conformance to the ISA as RISC-V International tests it |
| riscv-tests | The `rv32ui`, `rv32um`, `rv32mi` assembly tests from `riscv-software-src/riscv-tests`, FULL only | A second, independent test source |
| Random | Constrained-random programs from a generator in this repository (section 8.3), in lockstep, each program under several memory timing seeds | Find the interactions nobody wrote a directed test for |
| Compiled programs | CoreMark, Dhrystone and a few small C programs, in lockstep under random memory timing, both configurations | Realistic instruction sequences; exercises the compiler's code patterns |
| Formal | Section 8.4 | Exhaustive over inputs within a bound |
| Gate level | Final netlist with the PDK cell models (section 9.1) | Synthesis and place and route preserved function; reset really initialises the design |

Every test list runs in both the zero-wait and the random memory mode, except the cycle-cost
tests, which are defined for the zero-wait mode and `FETCH_DEPTH` = 3 and so run on FULL
(section 5.14). With the TINY parameters the directed tests check function, the interrupt
latencies of section 3.4, which hold at every depth, and the one-entry costs of section 5.14
when `FETCH_DEPTH` is 1. Both configurations run in every regression from M1 on, TINY with
`FETCH_DEPTH` = 1 and with 2; TINY is not left for the end.

**Interrupt stimulus by device.** On `rvp_full_top` the testbench drives only `irq_ext_i`.
The timer interrupt is positioned by the program through `mtimecmp`, in steps of one cycle,
and the software interrupt through `msip`. Sweeps that move all three inputs cycle by cycle,
and the random stimulus on all three, run on `rvp_core`.

**Parameter sweep.** A short regression (unit checks, the directed set and a short random
run, seeds 1 to 20) covers legal parameter values outside the two configurations: `RV32E` = 0 with `EXT_M`
= 0, `RV32E` = 1 with `EXT_M` = 1, `FETCH_DEPTH` 1 and 2 with the FULL parameters, and
`RF_RESET` inverted in each configuration. With `BTB_ENTRIES` = 16 the core runs the simulation suites of FULL
except the architecture tests, `inject` and FreeRTOS, with 4 the directed tests and the random programs ([predictor.md](predictor.md) section 8). Each parameter check of section 2 is also shown to
stop elaboration, with one illegal value per parameter.

**Applicability.** A test for a feature that section 3 declares absent is *not applicable*.
That is decided in this document or in `docs/verification.md` before the test is first run,
with the line of section 3 that makes it so, and it is reported with the results. It is
different from skipping a test that fails. Known cases, from reading the test sources:

| Test | Status | Reason |
|---|---|---|
| `rv32ui` `ma_data` | not applicable | expects misaligned data accesses to succeed; section 3.3 traps |
| `rv32mi` `zicntr` | not applicable | Zicntr is not claimed (section 3.6) |
| `rv32mi` `pmpaddr` | not applicable | no PMP (section 1.2) |
| `rv32mi` `breakpoint` | not applicable | writes `tselect` and expects no trap; no trigger module (section 3.6) |
| every riscv-tests test on TINY | not applicable | the stock environment uses `x16` to `x31` |

A hazard row that cannot occur in a given memory mode or at a given `FETCH_DEPTH` is handled
the same way: decided in advance from the rules, and confirmed by the row's cover point.

| Case | Rows that cannot occur | Tested instead |
|---|---|---|
| Zero-wait memory mode, any configuration | H9, H10, H22, H23, H26 and the first half of H24 need wait states; so does H6 without the M extension. So does cover row 28 (the second half of H25, a commit flush some cycles after a redirect), because only a wait in MEM keeps the two apart | a directed test with ready and response delays fixed by the test |
| TINY with `FETCH_DEPTH` = 1, zero-wait | H1, H2, H3, H5, H11, H12, H21: one instruction enters EX every third cycle, so neighbouring instructions are never in adjacent stages. H25: the next fetch is requested in the cycle the instruction is in EX, so nothing is outstanding when a redirect or a flush happens. Cover row 27 (a multiply or divide aborted by a commit flush) needs neighbours too, and the M extension | the same directed tests with wait states: random, and a fast instruction side with a slow data side, which lets the instructions close up |
| TINY with `FETCH_DEPTH` = 2, zero-wait | H3: three instructions are never in adjacent stages | the same |
| `FETCH_DEPTH` = 1 or 2 with the M extension, zero-wait (parameter sweep only) | none of the rows above is impossible, because the instructions behind a multiply or divide close up; a test need not show them either | the same |

A directed test for a hazard row counts as passed only if the row's cover point was hit in
that run.

The table is completed for every test of the three suites, and for the architecture-test
groups, before the first RTL run of the milestone that needs it. The riscv-tests and
riscv-test-env commits are pinned in `scripts/versions.env` at M1. In M1, before CSRs exist,
riscv-tests run under a project-owned start-up header (no CSR access, `tohost` write) and are
labelled as a modified environment; from M3 the stock environment is used.

**Architecture tests in detail.** The maintained framework is ACT4 (the `act4` branch of
`riscv-arch-test`; RISCOF and the ACT3 flow are deprecated) [6]. ACT4 builds self-checking
ELF files: it runs each test on the Sail reference model, configured to describe this core,
and compiles the expected results into the test. The testbench runs each ELF and reports
pass or fail.

- FULL: the I, M, Zmmul, Zicsr and Zifencei suites and the machine-mode privileged groups
  (`Sm`, `Exceptions_Sm`, `Interrupts_Sm`), with the privileged version of section 2. In M1
  the I suite runs under a configuration without CSRs, labelled as such.
- The configuration given to the framework (a UDB YAML file and a Sail JSON file) states what
  section 3 states. Each parameter is traceable to a line of this document. A feature is
  never declared absent to avoid a failing test.
- Before the first run of the `Sm` groups, the bins whose expected value depends on how
  `mcause` treats unsupported codes are listed; if any exist they go into the applicability
  table with the reason and are reported.
- TINY: ACT4 contains RV32E tests but cannot yet be configured for an E base (its
  configuration database has no E). Route, decided in M1: a project driver calls the
  framework's own per-test build steps for every test of group E and replaces only the
  selection step that needs the database (`docs/verification.md` 3.2). If that fails, TINY
  runs the RV32E suite of the frozen ACT3 branch with reference signatures from the same Sail
  version, and the write-up says that this is the deprecated suite.
  The privileged groups use only `x0` to `x15`; whether they can be run on TINY under an
  I-base description (labelled as such) is settled at the same time. What has no
  architecture-test source for TINY is covered by the directed and random layers and listed.
- Results are reported with the suite commit, the Sail version, the groups selected and the
  number of tests in each. Passing is not a certification and is not described as one.

### 8.3 Constrained-random programs

The generator is a Python program in this repository, using only the standard library. Of the
existing open generators, riscv-dv is the established one; its SystemVerilog generator has
built under Verilator only since October 2026, needs a development Verilator commit, has no
RV32E target and no ready RV32IM machine-mode target. A generator written here covers both
configurations and every constraint in it can be explained. "Constrained" means:

- Programs always terminate: branches go forward only, except inside loops with a counted
  bound that the generator inserts itself.
- Operand values come from weighted classes, not uniform 32-bit values: 0, 1, -1,
  `0x7FFF_FFFF`, `0x8000_0000`, walking ones, small values, random. Branches and compares
  get equal operands with raised probability. Division profiles reach division by zero and
  `0x8000_0000 / -1`.
- Loads and stores address a data region that exists; a configurable fraction deliberately
  uses misaligned or unmapped addresses, with a trap handler that records the trap and resumes.
- Instruction mix is weighted, with the weights of the hazard-prone patterns raised: a load
  followed by a use at distance 1, 2 and 3; back-to-back memory instructions; branches whose
  operands come from the instruction just before; mul/div followed by a dependent instruction;
  CSR instructions next to anything; illegal instructions; ECALL and EBREAK.
- CSR accesses come from an allow-list built from the table of section 3.2: every CSR in it
  is read and written, except where a row of the reconciliation table in 8.1 says never
  generated or kept out of lockstep. Rows that restrict values (`mtvec`, `mcause`) restrict
  what is written.
- Interrupt stimulus comes from the testbench at random cycles, with handlers that return
  (section 8.2 says which inputs are driven on which device).
- Register reservation keeps the stack pointer and the handler's scratch registers intact.
- For TINY the generator restricts itself to `x0` to `x15`; the upper-register traps are
  tested by self-checking programs.

The full random regression is seeds 1 to 200 on `full`, `tiny1` and `tiny2`, each on the macro and
on `rvp_core`, each with five memory timings: 6,000 simulations. The size was set in M5 from
measured simulation speed so that it finishes well under an hour on the development machine
(section 13). The seeds are fixed in the repository so the run is reproducible; other seeds are
one argument of the same script.

A generator written by the designer shares the designer's blind spots. Section 8.8 describes
how its ability to find bugs is measured, and the rule under which a second, independent
generator becomes required.

### 8.4 Formal verification

Tools: SBY 0.72 with Yosys and the Boolector, Bitwuzla and Yices solvers from a pinned OSS CAD
Suite build; riscv-formal at a pinned commit [3].

**What riscv-formal checks and what a pass means.** Every riscv-formal check is a bounded model
check. For a depth entry N, the assertion is evaluated at exactly cycle N after a one-cycle
reset, for every sequence of inputs the wrapper allows. A pass means no counterexample exists
at that cycle. It says nothing about states that take more than N cycles to reach. Results are
reported as "no counterexample at depth N", with N stated per check. The word "proven" is
reserved for properties that pass in SBY's `prove` mode (k-induction), and then k is stated.
The short answer to "is the core formally verified" is therefore: the project's own
properties, listed below, say for any program and any memory timing that each instruction has the
effect of the ISA model (riscv-formal's where it has one, otherwise this project's), that registers, PC, CSRs and bus are consistent between instructions, and
that traps and interrupts are entered as section 3 says. Two of them do not hold for any timing: the interrupt latency and
the bound on the cycles without a commit have assumptions on the memories. `docs/formal.md` records for each
whether it is proven (engine, k) or bounded (depth). riscv-formal's own checks are run as they are,
independently written, up to a stated depth from reset. The multiply and divide arithmetic is
tested, not proven.

**Configuration.** `isa rv32im` for FULL, one retirement channel, with the framework defines
`RISCV_FORMAL_ALIGNED_MEM` and `RISCV_FORMAL_MEM_FAULT`, `RISCV_FORMAL_ALTOPS` for the M
checks, and two bus observers for the bus checks. The wrapper leaves free: instruction words,
read data, request readiness, response delay, error responses and the three interrupt inputs.
It assumes the slave rules P4 and P5 through the protocol checker, and a bound on response
delay and on request acceptance only in the liveness and hang checks. P7 is a rule for the
core: the response data and error inputs stay free whenever the rule lets the core ignore
them. P9, like P3, is structural (end of this section). The slave half of P8 is a constraint
on how reset is wired, not a checker property.

The `[csrs]` section of the configuration names `mscratch`, `mtval`, `mcycle` and `minstret`
only. Every CSR named there needs its own group on the trace port and gets a `csrw` check;
the framework's `csr_spec` option is not used, because it adds every standard CSR. `misa` is
not named: the instruction models then take the extensions as present, which is what the
constant `misa` of section 3.2 says.

| Check | Establishes (within its depth) |
|---|---|
| `insn_*` (45 checks) | Each RV32IM instruction, when it retires, has the register, PC and memory effects of the ISA model, and traps exactly when the model says |
| `reg` | A register read returns the last value written to that register (after a first write has been seen) |
| `pc_fwd` | Each instruction's PC is the next-PC of the previous one, except across a record with `rvfi_intr` |
| `pc_bwd`, `causal`, `unique` | Order bookkeeping that is trivially true for an in-order core with one channel; kept because it is cheap |
| `liveness`, `hang` | With the interrupt inputs free and bounded fairness on the two memory interfaces, the next instruction retires within the bound |
| `ill` | The all-zero instruction word traps and changes nothing |
| `fault` | A faulting access traps, writes nothing, reports the fault masks and sets `mcause` to 1, 5 or 7 |
| `bus_imem`, `bus_dmem` and their fault variants | What RVFI reports about fetched instructions and memory data is what was on the bus |
| `csrw` | CSR instruction semantics for `mscratch`, `mtval`, `mcycle`, `minstret` |
| `bus_dmem_io_read`, `bus_dmem_io_write`, `bus_dmem_io_order` and the two fault variants, with every data address declared I/O | Each retired access is one bus access, in order. The project-owned property under rule S1 below states the same and does not depend on this |
| `csrc_any` | `mscratch` reads back what was written |
| `cover` | One instruction, four instructions, and a trapping one among three can retire under the assumptions that every check has |

Three framework checks that revision 0.2 planned are not used. `csrc_inc` fails on a correct
core whose counters are writable: it tolerates a decrease only when the read retires in the
cycle after the write, and here the CSR hold puts several cycles between the two (the second
reviewer reproduced the failure pattern on the framework's own reference core with a longer
window). `csrc_zero` cannot fail when the trace port reports legalised values, as section
4.7 specifies, because its own assumption is then never met. And `csrc_zero` and `csrc_const`
each need a trace group for the CSR they name, which the read-only-zero and identification
registers do not have. Project-owned properties below take their place.

**Depths.** A hand-written cover task without the framework's step skipping finds the first
cycle at which the checked event can happen; the depth is that plus enough cycles for the
pipeline to be full of arbitrary instructions and for each interface to insert wait states.
The numbers, the cover results behind them, the solver and the run time of each check are
recorded in `docs/formal.md`. Depths above 255 are rejected by a script, because the
framework's cycle counter saturates there and such a check would pass vacuously.

Minimum depths implied by section 5.11: a divide fetched straight out of reset retires at
about cycle 41, so the four divide and remainder checks need at least that plus a stall
allowance, and the liveness window must exceed 35 plus the fairness bound plus a refill. The
consistency checks (`reg`, `pc_fwd`) at ordinary depths see a divide in progress but not its
completion; completion is covered by a property on the unit's handshake. If a check at these
depths does not finish within four hours on the development machine, the fallback is a
formal-only
parameter that shortens the unit's iteration count while keeping the handshake; section 5.11
and `docs/formal.md` then say so, and the full-length handshake is checked on the unit alone.

Known limits of riscv-formal that this project covers another way:

1. **Multiply and divide arithmetic.** The M checks run with `RISCV_FORMAL_ALTOPS`: the core
   and the model both replace the product or quotient with a cheap function of the operands,
   because SAT-based bounded checks of 32-bit multiplication do not finish in practical
   time. The checks then establish, within
   the bound, that the unit takes the right operands, delivers its result to the right
   register and stalls the pipeline correctly. They do not establish that the arithmetic is
   right. That is covered by:
   - an equivalence proof of `rvp_muldiv` against a reference built from the `*`, `/` and `%`
     operators with explicit sign extension and the two special cases of section 3.1, for
     `MD_WIDTH` = 8 with every legal `MUL_STEP` (1, 2, 4, 8). These cover one iteration, several
     iterations, and the signed last digit. Each check includes an abort by commit flush in any
     cycle followed by a new operation. In the reference a product is the sum of the digit
     products; that this equals `*` is checked for all operand pairs by simulation;
   - simulation of the unit against the same operators: every operand pair of every operation
     at 8 bits with `MUL_STEP` 1, 2, 4 and 8; corner values and random operands at 16 and 32 bits
     (all pairs are 2^32 at 16 bits, which is out of reach);
   - at 32 bits, the lockstep runs against Spike and the architecture tests.
   The claim is: the algorithm is checked at those widths and steps; the 32-bit instance is
   tested, not proven. The checks are rerun for the `MUL_STEP` chosen in M6.
2. **CSRs with read-only or WARL bits** (`mstatus`, `mie`, `mip`, `mtvec`, `mepc`, `mcause`,
   `misa`, `mcountinhibit`). The trace port reports the legalised value, and the framework's
   `csrw` check has no per-CSR mask, so these get project-owned checks: for each writable
   register, the value read by the next CSR instruction that reads it equals the written
   value under the mask of section 3.2, provided no trap entry and no MRET lies between the
   two; for `misa` and `mip` a write leaves the value read unchanged (`misa` constant, `mip`
   equal to the registered inputs).
3. **Trap and interrupt behaviour.** riscv-formal checks each reported record against its
   model and the PC chain between records, except across a record with `rvfi_intr`. It
   cannot detect an instruction lost or executed twice around an interrupt, and it does not
   check `mepc`, `mcause`, `mtval`, `mstatus` or the vector. Project-owned properties below
   close this.
4. **Instructions outside the model** (FENCE, FENCE.I, ECALL, EBREAK, MRET, WFI, and CSR
   addresses outside the table). A completeness check asserts that nothing outside the
   supported instruction list retires without a trap, and separate properties give these
   instructions their specified effect.
5. **RV32E.** riscv-formal has no RV32E model. TINY is checked with the RV32I models under the
   assumption that the instructions a check looks at name only `x0` to `x15` (the checked
   instruction in the `insn` and `csrw` checks; every CSR-instruction record in `csrc_any`, which
   otherwise takes a trapping `csrrw x17, mscratch, x1` for a write), plus a property that an
   instruction whose register fields, as listed per format in section 3.1, exceed 15 traps
   with cause 2 and changes no register and no CSR.

**Project-owned properties** (SBY, in `formal/props/`), each attempted first in `prove` mode
and labelled in `docs/formal.md` as proven (engine, k) or bounded (depth):

- Instruction semantics: riscv-formal's instruction check with its model of 37 RV32I instructions and M,
  unmodified, applied to every record of an instruction the model knows instead of the one at the checked cycle. It needs no
  statement about earlier cycles, so induction closes it. Multiply and divide appear with
  `RISCV_FORMAL_ALTOPS`, as in the bounded checks.
- Interface: rules P2, P6 and P8 on both interfaces; at most `FETCH_DEPTH` fetch requests and
  at most one data request outstanding; the fetch FIFO never overflows; after a redirect the
  next instruction delivered is the target; a redirect from EX and a commit flush are never
  raised in the same cycle.
- Rule S1: no data request is presented while an older instruction in MEM or WB is flush
  class; a commit flush never coincides with an instruction in MEM that is waiting for a
  response; every transferred data request belongs to an instruction that commits or itself
  faults; each record with a memory mask or a fault mask corresponds to exactly one
  transferred data request, in order, and no transferred request lacks a record.
- Forwarding: EX never needs the result of an instruction of class load in MEM; EX holds a
  bubble whenever MEM or WB holds a CSR instruction; no instruction leaves ID in a cycle in
  which WB holds a CSR instruction that is not a carrier; when an instruction leaves ID and
  WB writes a register it reads, the operand stored equals the value written; each forwarding
  select equals the comparison of the register numbers in the first cycle in EX and is 0 after it.
  The properties about operands in EX leave out an instruction that is going to be dropped
  (section 5.9).
- CSRs without a trace group: a CSR instruction that retires without a trap at `0x310`,
  `0x323` to `0x33F`, `0xB03` to `0xB1F` or `0xB83` to `0xB9F` reports `rvfi_rd_wdata` = 0;
  at `0xF11`, `0xF12`, `0xF14` and `0xF15` it reports 0 and at `0xF13` it reports 1; a CSR
  instruction that would write at `0xF11` to `0xF15` traps; a write to a writes-ignored CSR
  retires without a trap and changes no CSR group.
- Counters: for consecutive records n and n+1, the `minstret` value read at n+1 equals the
  value after n, plus 1 if record n retired without a trap, did not write `minstret` or
  `minstreth`, and `mcountinhibit.IR` was 0 before it. The `mcycle` value read at n+1 equals
  the value after n plus the number of cycles in which `mcountinhibit.CY` was 0, counted
  from the commit cycle of n (left out if n wrote `mcycle` or `mcycleh`) up to but not
  including the commit cycle of n+1.
- `x0` is never written. At most one commit per cycle.
- Traps: at an exception entry `mepc` equals `rvfi_pc_rdata` of the trapping record, and
  `mcause`, `mtval` and `mstatus` have the values of section 3.3; `rvfi_intr` is 1 exactly on
  the first record after a trap entry, and its PC is `{mtvec.BASE, 2'b00}` as it was at the
  entry; MRET has the effect of section 3.3.
- Interrupts: at an interrupt entry `mepc` equals `rvfi_pc_wdata` of the last reported
  record; `mstatus.MIE` and the enable bit of the reported cause were 1 in the commit cycle;
  the cause was pending in the decision cycle, and no higher-priority cause was pending and
  enabled in that cycle; an interrupt carrier that reaches WB enters the trap with the cause
  it carries, whatever `mip` holds by then; a request that is gone before any instruction
  leaves decode causes no trap and loses no instruction; after an MRET or a CSR write that
  leaves an enabled interrupt pending, with stable inputs, the next event is the interrupt
  entry and not another instruction; and the latency of section 3.4, with one-cycle memories and
  no multiply or divide in EX: if `irq_req` is 1 from cycle `c` until an instruction leaves decode, the fetch
  request for the handler is presented at most 7 cycles later. With wait states or a multiply or divide in EX
  the latency is checked in simulation and has no proven bound.
- Mul/div handshake at full length: start, busy, done and abort.
- Progress: with the fairness bounds of the liveness checks, an instruction or a trap entry commits
  at least once in a fixed number of cycles without the mul/div unit working; the count starts again when the unit works.
  The bound has to be one that induction closes; it need not be the smallest one.
- Timer block: registers, responses and interrupt outputs equal a model of section 5.13 for any
  sequence of requests.
- Wrapper: no request for the timer's region appears on the pins and every other one does; to
  the core the timer and the pins together keep rules P4 and P5; the reset is released at the
  second clock edge; the external interrupt arrives two cycles late.

**Rules outside what simulation or bounded checks can see.** P3 and the claim of section 4.6
are structural. `make test` extracts every combinational input-to-output path from the
synthesised netlist, leaving out asynchronous reset arcs, and fails unless the list is
exactly the documented one. P9 is structural on the slave side: the formal wrappers drive the
response inputs from unconstrained signals with no path from the request outputs, and the
testbench memory models, the timer and the TINY bridge drive them from registers.

### 8.5 Coverage

- Code coverage from Verilator: line, branch, toggle and expression, merged over the whole
  regression, per configuration. The observer, the testbench and assertion-only code are
  excluded from the denominator by file, and the exclusion list is in `tb/coverage.vlt`.
- Functional coverage is counted in C++ (`tb/func_cover.cc`), so it does not depend on the
  simulator's coverage features. A module bound to the core under Verilator (section 7, rule 4)
  hands it what the stages hold in every cycle and every RVFI record. Every bin has a name. The
  report script holds the list of planned names: a bin that is planned and never hit needs an
  explanation, and a bin that is hit and not planned is an error. The hazard rows and the latency
  situations come from the modules the directed tests use.
  - every instruction, crossed with the forwarding source of each operand (none, MEM, WB,
    write-through);
  - every hazard-table row;
  - every exception cause; every interrupt source, crossed with the class of instruction it
    displaced and with what EX and MEM were doing (waiting or not);
  - each wait condition alone and every pair together;
  - a redirect suppressed because MEM or WB holds a flush-class instruction (H21), and a
    commit flush in the cycle after a redirect; the two in the same cycle cannot occur and
    are covered by an assertion instead;
  - an interrupt input dropped before the decision (during a CSR hold, a load-use hold and a
    divide) and after it (carrier in EX, MEM and WB);
  - back-to-back memory accesses for all four load/store orders, with and without an error on
    the first;
  - an instruction one and two places behind a CSR instruction that reads its `rd`;
  - mul/div aborted in each phase, followed by another mul/div;
  - each CSR read and written; each illegal CSR access kind.
- Every hole in the final report is listed in `docs/coverage_holes.tsv` with one of three
  explanations: unreachable (with the formal run or structural argument that shows it),
  reachable but not worth a test (with the reason), or a test was added and the hole closed.
  A bounded cover run that fails to hit a point is not accepted as proof of unreachability.
  Toggle holes may be explained per signal group.

### 8.6 Bug log and review

- Every real bug found after a block first passes its own tests is logged in `docs/bugs.md`:
  symptom, root cause, fix, and the test that now catches it. If no existing test would have
  caught it, a test is added first and shown failing.
- A failing test is never weakened, skipped or deleted, and no violation is waived, to obtain
  a pass. If something cannot be fixed it is reported to the owner with the evidence. "Not
  applicable" (section 8.2) is a statement about the specification made in advance, not a
  way around this rule.
- After M1, M2 and M3, after the RTL changes of M6, and after M7 (the bridge), the RTL is reviewed by independent
  reviewers who are given this document and the RTL, not the testbench or the author's
  reasoning. Their findings are triaged; confirmed ones are fixed and logged.

### 8.7 Coverage of properties by layer

| Property | Directed | Arch tests | Random lockstep | riscv-formal (bounded) | Project formal |
|---|---|---|---|---|---|
| Instruction semantics, base ISA | yes | yes | yes | `insn_*` | the same models on every record |
| Multiply/divide arithmetic | yes | yes | yes | no (ALTOPS) | equivalence at reduced width |
| Forwarding and stalls | yes | | yes | `reg`, `insn_*` | forwarding invariants |
| PC sequencing, flushes | yes | | yes | `pc_fwd` | redirect delivers the target |
| Exceptions: cause, `mepc`, `mtval` | yes | yes | yes | `ill`, `fault` | trap-entry properties |
| Interrupts | yes | yes | yes | none beyond record consistency | entry, enable, ordering and latency properties |
| CSR access rules | yes | yes | yes, within the allow-list | `csrw` for `mscratch`, `mtval` and the counters; `csrc_any` for `mscratch` | masked CSR checks; constants of the CSRs without a trace group; counter increments; absent addresses trap |
| Memory protocol, core side | | | yes (protocol checker, bus scoreboard) | `bus_*` | P2, P6, P7, P8, S1; one transfer per reported access; P3 structural |
| Memory protocol, slave side | | | checker on the testbench models | P4 and P5 assumed | P4 and P5 assumed; P9 structural |
| No hang | watchdog | watchdog | watchdog | `liveness`, `hang` | progress within a fixed number of cycles |
| Timer, address decode, synchronisers | unit and directed tests on `rvp_full_top` | interrupt group | yes | | timer unit properties |
| TINY bridge, GPIO, wrapper | unit tests against independently written flash and RAM models; system runs | | system runs | | protocol, pin rules and response bounds of the bridge proven by induction |
| Trace port does not affect the core | pin traces of the builds with and without `RVP_RVFI` are identical on the directed set | | | | |
| Netlist passes the gate-level set with the RTL pin trace | sections 9.1 and 9.2 | | | | |

### 8.8 Checking the checkers

A check that cannot fail proves nothing. The plan includes evidence that each layer can.

- **Formal results.** A result counts only if the check directory holds a PASS marker. FAIL,
  UNKNOWN, TIMEOUT, ERROR or a missing marker fails `make test`; the generated makefile's exit
  status is not used, because it is zero for a failing check. The solver's pre-check for
  contradictory assumptions is never disabled. Cover runs show for most assumption sets that the checked
  events can be reached; `docs/formal.md`, section 5, names the sets without one and those for which a seeded fault shows the same. For every generated check the assumption block of its `.sby` file is
  extracted and compared with the expected values (check name to assumptions) in `scripts/rvfi.py`;
  a difference fails `make test`. `docs/formal.md` has the same table for readers. The table shows that the fairness bounds appear only in
  `liveness` and `hang` (and in the project's own progress property), and the `x0` to `x15` assumption only in the TINY `insn`, `csrw` and
  `csrc_any` checks.
- **Tools.** The self-test builds a variant of its small design with one assertion made
  false and requires both simulators and SBY to report it, runs an SBY cover check, and
  requires every tool to reject an illegal parameter value with the check's own message.
- **Lockstep.** An error-injection switch corrupts one DUT value at a chosen retirement and
  the run must report a mismatch at that retirement.
- **Seeded faults.** In M4 and M5, 10 to 20 hand-written RTL faults taken from the hazard
  table (MEM and WB forwarding priority swapped, load-use hold removed, a flush class dropped
  from rule S1, operand capture removed, wrong `mepc` for a carrier, CSR hold shortened by a
  cycle, and similar) are each run against the directed tests alone, the fixed-seed random
  regression alone, and the formal checks alone. A fault meant for a property group of the core has to be found by a
  statement of that group, with the assertions in the RTL and the other groups removed from the run. Which layer catches each, and how quickly,
  is recorded in `results/`. The RTL without a fault runs through the same script first and no layer
  may report anything. A faulty core often hangs, so these runs end after a million cycles, half
  the usual watchdog, and the directed tests run under Verilator only. If any fault escapes the random regression, a second generator
  for FULL (riscv-dv) becomes required instead of optional.
- **Testbench models.** The protocol checker's slave-side assertions run against the memory
  models in every simulation.

## 9. Physical design plan

### 9.1 FULL

| Item | Choice |
|---|---|
| PDK and library | sky130A, `sky130_fd_sc_hd` |
| Flow | LibreLane 3.1.1, `Classic` flow, tools as pinned by that release [4] |
| Design | `rvp_full_top`, FULL parameters, no RVFI |
| Clock | `clk_i`, single domain |
| Signoff corners | The nine the PDK configuration defines: `tt_025C_1v80`, `ss_100C_1v60`, `ff_n40C_1v95`, each with nominal, minimum and maximum interconnect |

Why sky130: it is the flow's default PDK with the widest test coverage, and its default
configuration already is the signoff target of this project: nine corners, setup and hold
enforced at all of them, three extraction corners, two independent DRC engines, an XOR between
their outputs, and LVS.

**Definition of signoff clean.** A run counts as clean only if all of these hold, and the
results script fails otherwise:

- The flow exits with status 0, which covers every check it gates on, including power-grid
  violations.
- Magic DRC errors 0, KLayout DRC errors 0, Magic-versus-KLayout XOR differences 0.
- LVS errors 0. Illegal overlaps 0. Disconnected pins 0. Detailed-routing DRC errors 0.
- Antenna violations 0 (the OpenROAD check on the routed design). The flow only reports
  these, so the script checks the metric.
- Setup and hold: worst slack not negative at each of the nine corners. Recovery and removal
  likewise.
- Maximum slew and maximum capacitance violations 0 at each corner. The flow treats these as
  warnings by default; the configuration turns them into errors. Maximum fanout violations 0,
  or each one listed.
- At each corner: no unconstrained endpoint, unclocked register or input without a delay
  outside a listed exception set (the two asynchronous pads), no combinational loop, complete
  parasitic annotation except for pins that drive nothing. The script finds both exceptions in the
  final netlist itself: the only endpoint without a constraint is the flop behind the external
  interrupt pad, and a driver without parasitics has no load.
- No lint errors. Lint warnings are listed and each one is either fixed or explained.

No `ERROR_ON_*` switch is turned off and no check is waived. If a violation cannot be closed
by design or flow changes, the run is reported as not clean, with the violation. Two things
this flow does not check for a standalone macro on this PDK are metal density and maximum wire
length; the write-up says so and claims neither. IR drop is reported from the flow's
vectorless analysis and labelled as such.

**Constraints.** A hand-written SDC used for both implementation and signoff. Because it
replaces the flow's fallback constraints, it restates every margin, and the table is printed
with every Fmax:

| Item | Value |
|---|---|
| Clock | `clk_i` and a virtual clock for the ports, period from the flow's `CLOCK_PERIOD` |
| Clock uncertainty, derating, clock transition | the flow's defaults for this PDK (0.25 ns, 5%, 0.15 ns), stated explicitly |
| Input and output delay | 20% of the period each, maximum; a stated minimum for hold |
| Driving cell and output load | stated |
| Maximum transition, capacitance, fanout | 0.75 ns, 0.2 pF and 10: the flow's values for this library (the liberty file's own transition limit is 1.5 ns), the same for implementation and signoff |
| Exceptions | the reset pad and the external interrupt pad to their synchronisers |

The virtual clock needs care in this flow. Unless the SDC says otherwise, the flow marks
every clock as propagated after clock-tree synthesis, which removes a network latency set on
the virtual clock and would mis-time every port path by the clock insertion delay. The
virtual clock therefore carries a source latency instead. The insertion delay differs between
the slow and the fast corner (by roughly a factor of two on this library, to be measured), so
the latency is set per corner: for signoff the SDC selects it by the corner name the flow
passes to each timing run (`_CURRENT_CORNER_NAME`), from a table generated from the clock
report of the previous signoff run of the same configuration. The implementation steps use
the value of the flow's default corner. A signoff result counts only if at every corner the
table value is within 50 ps of the insertion delay measured in that run; otherwise the table
is regenerated and the signoff timing step is rerun on the same layout. Before clock-tree
synthesis the real clock has no insertion delay yet, so output paths are optimised with the
latency as extra slack and input paths with it as a penalty. That bias is accepted and
stated; port paths are closed by the repair steps after clock-tree synthesis and after
routing. The latency used is printed per corner with every port-limited period, and one
input path and one output path are checked by hand at the slow and at the fast corner.

Because the memory request outputs come from EX-stage logic (sections 4.4 and 5.5), the worst
path may be a port path whose slack depends on the 20% budget. Two quantities are therefore
always reported side by side, at the slowest corner:

- `Fmax_r2r` = 1 / (T - worst register-to-register setup slack). This is a property of the
  core; the flow's own `timing__clock__fmax` metric, which is register-to-register only, is
  the cross-check.
- The port-limited period: T - (worst slack of the class) / (1 - f), with f = 0.2 for
  input-to-register and register-to-output paths and 0.4 for the path of section 4.6.

The headline period is the larger of the two, confirmed by a run that closes at that period,
and it is always quoted with the budget.

**Macro style.** Pins on fixed sides (instruction interface on one side, data interface on the
opposite one, clock, reset and interrupt on a third) from a pin-order file. Routing and power
straps stay below the top metal layer so that a parent design can route power over the macro.
The measured arrival time of each output group and required time of each input group at the
slow corner are published with the macro (section 4.2, timing note).

**Sweep.** In stages, one run at a time until memory use on the development machine is known:

1. Synthesis strategies compared with the flow's synthesis-exploration mode (minutes).
2. Clock period swept at one utilisation, from relaxed to failing, to find where timing
   closes.
3. Utilisation swept at the closing period and the next tighter one, placement density
   following utilisation, to show the trade between area, timing and routability.
4. A noise cluster at the chosen operating point (below).

For every run `results/full/` gets the resolved configuration, the metrics file and one row
in a table. The row names its sources: clock period; requested and achieved utilisation; die
and core area; logic cell count and area from the standard-cell metrics, with fill, tap,
decap and diode cells in their own columns (the plain instance count and area include them);
worst setup and hold slack per corner; both Fmax quantities; power from the per-corner power
report with the corner in the column name; violation counts; run time and peak memory. A row
that comes from a run stopped before DRC and LVS is labelled "post-route timing only". The measured
cost of a run is 30 to 90 minutes on a hosted runner with four cores and up to 3 GB. The runs behind the
tables are listed in `flow/full/runs.txt`: more than a hundred up to the post-route timing, and the full
flow for the candidates of the reported run.

Expectation, from other people's results and not a promise: published open-flow numbers for
small RV32 cores on this library are almost all typical-corner, around 80 to 125 MHz, and the
slow corner is about half as fast. A signoff Fmax of roughly 35 to 60 MHz would be in line
with them. A result far above that is treated as a constraint or reporting error until shown
otherwise.

**Noise.** Place and route is deterministic for identical inputs, but any RTL edit renames
nets and reorders logic, and a recent study of open flows measured changes of several percent
in achieved period from such equivalent inputs [8]. A before/after comparison from single
runs therefore proves little. Each comparison uses a cluster on each side. The members of a
cluster are equivalent variants of the same RTL (source file order shuffled, one instance
prefix renamed by script), the same variants on both sides, with small period steps added;
the number of members is stated. An identity of each member's final netlist is recorded, since a
cluster whose members came out identical is not evidence. The result is the median and the
range. An improvement is claimed only when the two ranges do not overlap and the timing
report shows a structural reason: a different worst path with fewer logic levels. The best of
several runs is never quoted as the result.

The clusters are run at three clocks. At 20 ns every version from the first change on meets the constraint, and
the flow stops repairing at that point, so the later changes cannot be told apart. The comparison that
decides whether a change counts is therefore made at 17 ns, which none of them meets. There the setup repair may not insert
buffers (`PL_RESIZER_SETUP_BUFFERING` off, for every version): in the baseline layouts at 20 ns this
move had put a chain of 38 small buffers into the worst path, 8 ns of delay that say nothing about the
RTL. Two of the three variants of the first clusters turned out to be the same layout with other names,
which the hash of the netlist had not shown because it covered the names. The script now compares the cells and
their neighbourhoods without names, and refuses a cluster in which two members differ in less than 5 % of them.
The clusters at 17 ns have five members: file order and instance prefix shuffled as before, and small
steps of the utilisation (44 to 45.5 %) in place of the period steps, the same five for every version.
The third set has the same members at 16 ns with the settings of the reported layout
(`flow/full/timing.json`), to see whether the order of the versions holds there. It does not in every
case: a change that counts at 17 ns is reported together with its result at the other two clocks and with
the net effect of all changes since the last one that lasted. All three sets are in the tables.

**Critical-path-driven RTL changes.** At least three.

- The baseline RTL and flow configuration are tagged at the end of M5, before any post-route
  report has been read, so the baseline cannot be chosen to make the improvements look good.
- A counted improvement is a structural RTL change that removes or shortens a path taken from
  a slow-corner post-route report: start point, end point and cell count before and after.
  It is judged in CoreMark per second, with both Fmax quantities, because some changes trade
  cycles for clock period. Parameter sweeps such as `MUL_STEP` are reported separately and do
  not count.
- Every path examined is tabled in `results/full/improvements.md`, including changes rejected
  because their cycle cost outweighed the gain. Any change that alters sections 4 or 5 is
  recorded in section 16 first.
- Candidates, to be confirmed by the reports and not decided in advance: the branch decision
  to fetch-address path (registering the redirect costs one cycle per taken transfer, about
  8 to 9% of CoreMark/MHz, and pays only if the period shrinks by more); the forwarding mux
  to adder to data-address path; the region decode to stall path of section 4.8 (done, rev 1.9); the
  commit-flush restart address; the multiplier step and its latch cycle. Resolving JAL in ID
  and predicting backward branches taken are performance candidates of the same kind,
  judged by the same criterion. Neither was built in M6; what came of the idea later is in [predictor.md](predictor.md).

**Power.** Two numbers, both labelled. The flow's vectorless estimate per corner is labelled
with its default activity. An activity-based estimate at the typical corner uses switching
activity recorded from a gate-level simulation of CoreMark on the final netlist, and is
quoted with the simulated clock period, the time window, the fraction of nets annotated, and
the notes that glitch power is not included and that it covers the standard cells of the
macro only.

**Gate-level simulation.** The testbench of section 8.1 runs on the final netlist with the
sky130 cell models in functional, unit-delay mode under Icarus Verilog 13.0, with the memory
models at the macro pins. Pass criteria: the self-check result of each program, and a pin
trace (every output of the two memory ports, in every cycle out of reset) identical to the RTL run of the same program, when memory
outside the program and the response fields that the core ignores are filled with numbers. Each program
except CoreMark runs a second time with unknown values there. Then the netlist may differ by an
unknown value on the write enable, the strobes or the write data in a cycle without a data request, for the
reason given in section 6, and in nothing else; the number of these cycles is reported. Test
set: smoke tests, directed tests and riscv-tests, the reset tests of
section 6, and one or two CoreMark iterations for the checksums. Longer runs and the activity
capture may use Verilator once it has matched Icarus on the short tests. This checks function
and reset behaviour; timing is signed off by the nine-corner static analysis, not by
simulation. A delay-annotated run may be added and would be described as delay-annotated
without timing checks, because the open-source simulators do not perform setup and hold
checks from SDF.

**Equivalence.** `scripts/equiv.sh RUN` proves that the routed netlist does the same as the RTL. The
flow's own step for this is experimental and expects a script written for the design, so the project
has one. Both sides are cut at the registers, which correspond by name, and ABC compares the logic
between them: outputs, next values, clocks and resets, with no assumption on the environment.
Together with equal reset values this is an induction over time, so it is a proof without a bound. What
synthesis changed in the registers (three constant bits, one duplicate, the state encoding of the
multiply/divide unit) is written down in the script and is part of the proof. The cells are taken as
their liberty functions; LVS relates those cells to the layout. `--faults N` changes N cells of the
netlist one at a time and requires a counterexample for each.

### 9.2 TINY

TINY follows the Tiny Tapeout project template for the chosen shuttle (section 10.4):
fixed die from the tile template, pins and power straps as the template dictates, routing
limited to the layers the shuttle allows. For the open shuttle [5]:

- With the LibreLane version and PDK that the Tiny Tapeout build pins, the build fails on a
  setup or hold violation at any of the PDK's three corners. The clock period must therefore
  close at the slow corner (1.08 V, 125 C) for the project to be submittable.
- The build does not gate antenna, maximum slew or maximum capacitance violations, and the
  template switches off the KLayout DRC and XOR steps (the Tiny Tapeout precheck runs the
  KLayout DRC deck on the submitted GDS, and runs neither LVS nor an antenna check for this
  PDK).
- The local runs keep those checks on, add the PDK's antenna deck, and apply the same
  "signoff clean" script as FULL, against the corner set the PDK provides: three corners and
  one extraction corner. IHP labels this PDK a preview. The write-up states the corner set as
  it is and does not call it more.
- Local TINY runs use the LibreLane version of the shuttle's build action, not the version
  used for FULL, and the two sets of results are tabled separately with their versions.
- Gate-level simulation for TINY follows the template's recipe: Icarus Verilog 13.0, the
  unpowered final netlist and the PDK's cell models (`sg13cmos5l_stdcell.v` and
  `sg13cmos5l_udp.v`). These models have no unit-delay mode, so the run is zero-delay. The
  pass criteria are those of section 9.1: the self-check result and a pin trace identical to
  the RTL run. A zero-delay netlist can race through the clock-tree buffers, so the smoke
  and reset tests run a second time with the models' specify delays and the typical-corner
  SDF; a difference between the two runs is treated as a bug.

## 10. TINY configuration

The target and the tile budget are decided (section 10.4). Section 10.2 is the system as built;
its serial-memory bridge is described state by state in `docs/bridge.md`.

### 10.1 Shuttle facts (read on 2026-12-25 [5])

| Item | Value |
|---|---|
| Open shuttle | TTIHP27a, the only one open |
| Process | IHP SG13CMOS5L, 130 nm, 1.2 V core, 3.3 V I/O. Signals route on Metal2 to Metal4; Metal4 is shared with power straps and pins |
| Deadline | 2027-03-08 20:00 UTC |
| Tile | 202.08 x 154.98 um; blocks of 1x1, 1x2, 2x2, 3x2, 4x2, 6x2, 8x2, 3x4, 4x4, 5x4 |
| Pins | `clk`, `rst_n`, 8 inputs, 8 outputs, 8 bidirectional |
| Price | EUR 80 per tile. Tiles alone ship no chip: a chip on a demo board is EUR 300 more (EUR 100 for one subsidised board per individual), plus EUR 15 shipping. Fees exclude taxes and duties |
| Working system, total before tax | 12 tiles (6x2 or 3x4): EUR 1,095 with the subsidised board, EUR 1,295 without. 8 tiles (4x2): EUR 775 or 975. Both include the memory Pmod, which is bought separately for EUR 20 with tax included |
| Availability | 178 of 560 tiles free on the day of reading. 240 more are held by programme reservations: 112 return to general sale a week before the deadline, 128 are held until the deadline. No carry-over to a later shuttle |
| Flow | LibreLane 3.1.0 through the Tiny Tapeout GitHub action. Designs are published under an Apache-2.0-compatible licence in a public repository |
| I/O speed and pad delay | not published for this pad frame |
| Next shuttles | GF180 in April 2027, sky130 in May 2027 (estimates, not open yet) |

### 10.2 System

```
              +---------------------------------------------------------------+
  clk, rst_n  |  tt_um_...                                                    |
  ----------> |   +----------+   imem    +---------------+                    |
              |   | rvp_core |---------> |               |  uio[7:0]          |
              |   | RV32E    |   dmem    | serial-memory | <----------------> |  QSPI Pmod:
              |   |          |---+-----> | bridge        |  CS0 SD0 SD1 SCK   |  16 MB flash,
              |   +----------+   |       +---------------+  SD2 SD3 CS1 CS2   |  2 x 8 MB RAM
              |        ^         |       +-------+                            |
              |        | irq     +-----> | timer |                            |
              |        +-----------------+-------+                            |
  ui_in[7:0]  |                  |       +-------+                            |  uo_out[7:0]
  ----------> |                  +-----> | GPIO  | -------------------------> |
              |                          +-------+                            |
              +---------------------------------------------------------------+
```

- The same `rvp_core` with `RV32E` = 1 and `EXT_M` = 0, the CSR set of section 3.2 unchanged,
  and the timer of section 5.13 unchanged.
- Code executes in place from the flash on the Tiny Tapeout QSPI Pmod; data lives in one of
  the Pmod's two RAMs. The pin assignment on `uio[7:0]` is the Pmod's. All eight pins are
  released while `rst_n` is low so the demo board can program the flash.
- One serial port is shared between fetch and data. The bridge accepts a request on either
  core interface, runs the transaction, and returns the response. Data requests have
  priority. A transaction that has started runs to its end. Sequential reads of the flash continue
  the open read instead of sending a new address, except past the end of the flash. The address decode is outside the bridge, in
  `rvp_tiny_sys`: it never routes an instruction request to a device with read side effects and
  answers unmapped addresses with an error, without touching the serial port.
- GPIO: eight outputs, eight inputs, memory mapped. A UART can be bit-banged on them in
  software; a hardware UART transmitter is an option if area allows.

**Address map.** Address bits 31:26 must be zero
and bits 25:24 select the region. `RESET_PC` is the start of the flash.

| Region | Addresses | Instruction interface | Data interface |
|---|---|---|---|
| Flash | `0x0000_0000` to `0x00FF_FFFF` | read | read; a write gets an error response |
| RAM | `0x0100_0000` to `0x017F_FFFF` (one 8 MB device) | error response | read and write |
| Timer | `0x0200_0000` to `0x0200_FFFF` (`TIMER_BASE`) | error response | section 5.13 |
| GPIO | `0x0300_0000` outputs, `0x0300_0004` inputs | error response | read and write |
| Anything else | | error response | error response |

**Bridge.** `rvp_qspi_bridge`; sequences, states and the data-sheet facts behind them are in
`docs/bridge.md`. What it guarantees:

- SPI command framing only: every flash read starts with a command byte and ends the
  continuous-read mode it could leave behind. All eight pins are released while `rst_n` is low.
- After reset it waits 150 us (3,750 cycles at 25 MHz), then sends the reset sequence (`66h`, `99h`)
  to both RAMs at once, first in quad framing and then in SPI framing, so that a RAM left in quad mode
  by another project is reset as well. Then it ends every mode another project can have left on in the flash: the
  continuous modes of the quad and the dual read, QPI mode, power-down and burst wrap. The 150 us are waited a second time
  behind the wake-up. A flash that is asleep in QPI mode, or busy with an erase or a program or suspended in one, is not recovered: that needs a power cycle.
  A flash with quad enable off and its `HOLD/RST` bit set is not supported, because the waits of the start-up hold it in reset.
- Flash reads use four data lines if the flash's quad-enable bit, read at start-up, is set, and one
  if it is clear. The bridge never writes the flash.
- SCK is the clock divided by two. `ui_in[7]`, sampled once at the end of the first 150 us, selects whether a
  read bit is taken one or two clock periods after the SCK edge that launches it, because the pad
  round-trip delay of the shuttle is not published: together the two settings cover a round trip of up
  to two periods, 80 ns at 25 MHz.
- A flash read is closed before any RAM access. A RAM transaction keeps the chip select low for at most
  57 cycles, whatever the core does; the RAM allows 8 us, so the clock must be at least 7.2 MHz.
- A request is transferred in the last cycle of its serial transaction (rule P2 makes the core hold
  it until then), and the response follows in the next cycle.
- Once start-up is over, a data request is transferred within 115 cycles, an instruction request with at
  most two data requests served in front of it within 180; with single-bit flash reads 259 and 396.

The protocol rules, the pin rules, the clocks of every frame, the word in each read answer and these bounds are proven for runs of any length
(section 8.4). The external interrupt of the core is `ui_in[6]`; both `ui_in[7:6]` are ordinary GPIO
inputs as well. The software interrupt comes from the timer block.

**Throughput**, measured in simulation. Cycles from the presentation of a request to its response:

| Access | Quad | Single-bit flash reads |
|---|---|---|
| Next instruction in sequence | 17 | 65 |
| Instruction at another address (taken branch, commit flush, after a data access) | 58 | 130 |
| Data read of the flash, not the next word | 58 | 130 |
| RAM read | 58 | 58 |
| RAM write of 4, 2, 1 bytes | 48, 40, 36 | the same |
| Timer, GPIO, error | 1 | 1 |

`FETCH_DEPTH` is 1 or 2. With 2 a taken transfer first completes one sequential read that is thrown
away, with 1 each instruction waits longer for its fetch to start. Measured from depth 1 to 2 with quad
reads: the self-test takes 7.9% fewer cycles, `median` 8.1% and `towers` 10.4%; with single-bit reads the
self-test takes 1.4% more. The product uses 2 if its layout closes in the tile budget.

Behind a serial memory the pipeline is idle most of the time and gains nothing over a multicycle
core. TINY exists to show that one codebase can be configured, verified and physically implemented
for a second, very different target; it is not the architecture to choose for Tiny Tapeout alone, and
the write-up says so. Rule P2 means the bridge cannot abandon a fetch.

### 10.3 Size estimate

These are estimates from other people's measured results, not measurements of this design.

- Flops: about 1,440 to 1,460 (register file 480, pipeline registers about 330, fetch about
  135, CSRs about 270 including the two 64-bit counters, timer about 130, bridge and GPIO
  about 90, or about 110 with the address decode and the flash data path of section 10.2).
- On this library a flop is 49 um^2 and a two-input NAND 7.3 um^2, about twice the sky130 reset
  flop (25.0) and NAND (3.75). Whole designs synthesised for both libraries came out 1.7 to 1.8
  times larger in the two cases found. Two measured designs bound the estimate: a multicycle
  RV32E system with CSRs, timer, UART and the same memory Pmod on this shuttle is 130,000 um^2
  after synthesis with 989 flops and fills a 4x2 block at 60%; a five-stage RV32I core with a
  QSPI bridge and no CSRs needed 6x2 on sky130.
- For TINY that gives roughly 160,000 to 215,000 um^2 after synthesis and about 20% more
  after place and route. A 4x2 block has 260,000 um^2 of core area, which would be 73 to
  100% full; designs on this process have routed at 65 to 74%. A 6x2 block (393,000 um^2) or
  a 3x4 block (444,000 um^2, nearly square) would be 43 to 66% full.
- So the plan is 12 tiles, and 4x2 is not expected to close without removing something the
  privileged specification requires. 6x2 is the first choice, the shape the measured
  five-stage design used; 3x4 is the alternative if the shuttle's layout has a free position
  for a block four tiles high.
- Trying a tile size costs nothing: the harden either closes or it does not. The first TINY
  place-and-route result replaces this section's estimates with a measurement.

### 10.4 Decisions

Taken on 2026-12-25, when the owner approved this document and accepted the recommendations made
with it.

1. TINY targets TTIHP27a, which fixes the PDK and puts a date of 2027-03-08 on the TINY
   milestone. Whether to submit, and to pay for it, stays the owner's decision; nothing is
   submitted or bought as part of this plan.
2. The tile budget is 12, as 6x2 first and 3x4 as the alternative. The 64-bit counters and
   the full timer stay in.
3. No hardware UART transmitter. It is reconsidered after the first TINY place-and-route run
   shows how much area is left.
4. The repository is public under the Apache License 2.0, which submission needs. The Tiny
   Tapeout build runs LibreLane in a container by default; this machine has no container
   runtime in the Linux environment, so the local TINY builds will try the tool's
   non-container mode inside a second Nix environment built from the LibreLane 3.1.0 tag
   (section 9.2; its tools have to be downloaded or built), and if that fails a container
   runtime has to be installed or enabled. This is tried with the unmodified template project
   in M1, not left for M7.

## 11. Benchmarks

- CoreMark (v1.02) and Dhrystone 2.1 run on the FULL RTL in Verilator with the zero-wait
  memory model. The sources are fetched by the setup script (CoreMark at a pinned commit and
  checked against its own checksum file; Dhrystone from the original netlib archive, checked
  by hash) and are not copied into this repository. Only the port files live here. The
  benchmark files are not modified; a score may be called CoreMark only on that condition [9].
- CoreMark port: the timer is `mcycle` and the tick rate is declared as 1,000,000 per second,
  that is, a nominal 1 MHz clock. The program's own "iterations per second" is then
  CoreMark/MHz directly, and 40 iterations satisfy the benchmark's ten-second rule by its own
  timer with unmodified sources. The validation checksums must match for a result to count.
  Floating point is enabled only for the benchmark's report line; the published CoreMark/MHz
  is `1e6 / cycles per iteration`, computed outside the program.
- Reported: iterations, total cycles, CoreMark/MHz, the compiler version, the exact flags, and
  the memory model, for two flag sets: plain `-O2`, and a tuned `-O3` set. Every number is
  labelled as simulated, not measured on silicon, and not EEMBC-certified.
- Dhrystone 2.1: two translation units, no inlining of its procedures, no link-time
  optimisation, built as C89 because the sources predate ANSI C. Its own timer is `mcycle` at a
  nominal 1 MHz, and the number of runs comes from standard input, as its sources ask. Reported as
  `DMIPS/MHz = 1e6 / (1757 x cycles per run)`, with the C library whose string functions were
  linked, since they move the number.
- A CoreMark score at a clock frequency is the product of a simulated figure and a timing
  analysis figure. It is quoted only with both factors shown, for the register-to-register
  Fmax and for the port-limited one, and with the label: core only, ideal one-cycle memory,
  I/O budget 20% of the period on each port.
- Expectation from published results for comparable cores (an estimate, replaced by the
  measurement): 2.0 to 2.9 CoreMark/MHz and 1.1 to 1.3 DMIPS/MHz [2]. A number outside those
  bands is explained before it is published.

## 12. Milestones and exit criteria

"Pass" always means: zero lockstep mismatches, every self-check passing, every formal check
with a PASS marker at its recorded depth. A failing or inconclusive result never satisfies a
criterion.

| | Milestone | Scope | Exit criteria |
|---|---|---|---|
| M0 | Specification | | This document approved by the owner. Tool environment rebuilt from the setup script; self-test and environment check pass. |
| M1 | Base ISA | RV32I and FENCE.I, without the SYSTEM opcode; both memory interfaces, the full pipeline control including exception carriers and the commit flush, the trace port without its CSR groups and extension signals, both configurations. There are no CSRs yet, so a trap restarts at address 0 and records nothing, and its cause and `mtval` are visible to no check except the project-owned property on cause 2; both are covered in full from M3. The device under test is `rvp_core` (section 8.1). | Lint clean. Unit tests pass. Directed tests for H1 to H7, H9 to H12, the FENCE.I half of H14, H15, H19 to H23, H25 and H26 pass, in both memory modes or as the applicability table of section 8.2 says for rows that need wait states, each with its cover point hit. Per-retirement lockstep with Spike runs (if linking Spike as a library proves impossible, the fallback is comparison against Spike's trace after the run, and the write-up says so). `rv32ui` (FULL, project start-up header) and the ACT4 I suite (configuration without CSRs) pass; applicability table complete for both; TINY architecture-test route decided. riscv-formal `insn`, `reg`, `pc_fwd`, `ill`, `fault` and bus checks, and the interface and S1 properties, pass. Base-ISA random profiles pass. A synthesis-only flow run is recorded as a sanity check. The unmodified Tiny Tapeout template project hardens, packages and passes the precheck and its gate-level test locally with the shuttle's LibreLane version, and the host route that worked is recorded. Independent review done and findings closed. |
| M2 | M extension | `rvp_muldiv` | Unit tests, the reduced-width equivalence checks and exhaustive simulations of section 8.4 pass. `rv32um` and the ACT4 M and Zmmul suites (under the same project start-up header and configuration without CSRs as in M1) and the riscv-formal M checks pass. H8 and H24 tests pass. Latency table of section 5.11 confirmed or corrected. Review. |
| M3 | Traps | CSRs and their groups on the trace port, all exceptions with their CSR effects, the three interrupts, timer, MRET, WFI; `rvp_full_top` with the address decode and the synchronisers | Directed trap and interrupt tests and H13, the MRET half of H14, H16 to H18 pass. Timer unit tests pass. The ACT4 Zicsr, Zifencei and privileged groups and `rv32mi` under the stock environment pass, per the applicability table. Lockstep with interrupts and random profiles with traps pass. CSR, trap and interrupt properties pass. Privileged-version row of section 2 settled. Review. |
| M4 | Formal | Depth calibration, induction attempts, both configurations | Every riscv-formal check and every project property passes, each labelled bounded (depth) or proven (engine, k) in `docs/formal.md`, with cover results. Seeded-fault table for the formal layer recorded. |
| M5 | Coverage | Random regression, coverage, benchmarks | The fixed-seed random regression passes with its seed count recorded. Code and functional coverage collected; every hole explained in `docs/coverage.md`. Seeded-fault results recorded. CoreMark and Dhrystone numbers in `results/` with valid checksums. The baseline for physical design is tagged. |
| M6 | FULL GDS | | A signoff-clean macro as defined in section 9.1. Sweep table. At least three counted path-driven RTL changes with their clusters. Gate-level pass criteria met. Power numbers. `docs/formal.md`, `docs/coverage.md` and the results regenerated on the final RTL commit, with its hash recorded. Review of the RTL changes. |
| M7 | TINY GDS | The bridge, GPIO and Tiny Tapeout wrapper of section 10 | The Tiny Tapeout tool's configuration, harden, submission-packaging, precheck and gate-level test steps pass locally with the LibreLane version of the shuttle's action and the template configuration; the extra checks of section 9.2 pass on that same GDS. Bridge unit tests against independently written flash and RAM models, the protocol checker on its core side, and full-system runs pass. `docs/formal.md` and `docs/coverage.md` regenerated for the final TINY parameters on the final commit, with its hash recorded; the proof of the bridge has a PASS marker. Nothing is submitted. |
| M8 | Write-up | | README with block diagram, layout image, results table and limitations; `docs/interview.md`; three resume bullets that use only numbers found in `results/`. |

Every milestone ends with: all earlier tests still passing, `PROGRESS.md` updated, a commit.
Work continues from one milestone to the next without waiting, except for anything that costs
money, needs an account or submits to a shuttle.

## 13. Repository layout and commands

```
docs/       spec.md (this file), verification.md, formal.md, coverage.md, bugs.md, freertos.md, interview.md
rtl/        the core and the two top levels
tb/         tb_top.sv, memory models, protocol checker, lockstep checker (C++), coverage module,
            random generator
sw/         start-up code, linker scripts, directed tests, benchmark ports, FreeRTOS programs
formal/     riscv-formal configuration and wrappers, project properties
flow/       full/ (LibreLane configuration, SDC, pin order), tiny/ (exported as a standalone
            Tiny Tapeout project tree with a generated source list, wrapper first)
fpga/       the FULL macro on an Artix-7 with block RAM and a serial port (fpga/README.md)
scripts/    setup.sh, versions.env, environment wrappers, self-test, result collection
results/    every number the README quotes, with the command that produced it
PROGRESS.md where the work stands, for whoever continues it
Makefile
```

| Command | Does |
|---|---|
| `scripts/setup.sh` | Rebuilds the tool environment from the versions pinned in `scripts/versions.env` |
| `make test` | Runs every test: tool self-test, lint, unit, directed, architecture, random with the fixed seeds, formal, the structural path check, the self-test of the FPGA system in simulation, FreeRTOS, and gate-level if a netlist exists |
| `make quick` | The subset of `make test` without the long runs: about an hour and a half on a busy laptop with three jobs, two thirds of it for the proofs |
| `make freertos` | Runs FreeRTOS on FULL and regenerates `results/freertos/` (`docs/freertos.md`) |
| `make fpga` | Regenerates `results/fpga/` and `results/predictor/arty*.txt`; needs Vivado (`fpga/README.md`) |
| `make reproduce` | Regenerates every number in `results/` except those that need Vivado (`results/fpga/`, `results/predictor/arty*.txt` and `results/cache/fpga.txt`), and fails if a regenerated number differs from the recorded one beyond a stated tolerance. A cached mode reuses place-and-route runs whose RTL commit, configuration hash and tool pins are unchanged; the full mode reruns them, and its duration is documented |

Build output, formal work directories and place-and-route runs are written outside the
repository (`scripts/paths.sh`), because the repository sits on a synchronised Windows folder.

Run-time budgets in this document refer to the development machine: a laptop with eight
hardware threads and 15 GB of memory available to the Linux environment (`PROGRESS.md` has the
details).

## 14. Design decisions

The choices where a reasonable engineer could choose otherwise. The section in brackets has
the detail and section 15 the alternatives. The owner approved all sixteen on 2026-12-25
without changes. A later change to any of them is recorded in section 16 with its reason.

1. **Commit in WB; CSR instructions are serialised by holding decode** (5.2). Three cycles
   per CSR instruction with the three-entry FIFO, no CSR forwarding, nothing fetched twice.
2. **Data requests are made from EX and are never speculative** (4.4, 5.8). This is what makes
   bus errors precise and memory-mapped devices with side effects safe.
3. **One combinational input-to-output dependence** on the data interface (4.6), accepted for
   full throughput with precise faults; a fallback is defined and its cost would be measured.
4. **Branches resolve in EX, predicted not taken, no predictor** (5.5). Two cycles per taken
   transfer in FULL. Early JAL, static prediction and a registered redirect are candidates for the
   timing work, decided by CoreMark per second at signoff. (Later: an optional branch target buffer, off by default,
   [predictor.md](predictor.md).)
5. **Bus errors are supported and precise on both interfaces** (3.3).
6. **All three machine interrupts, decided once in decode through a carrier instruction**
   (5.12). An interrupt whose input drops after the decision is still taken (3.4).
7. **Direct `mtvec` only, WFI as a no-op, Zifencei included; no compressed instructions, no
   Zicntr, no trigger or PMP registers** (1.2, 2, 3.6).
8. **Multiplier 8 bits per cycle (5 cycles) as a starting point, divider 35 cycles, both with
   fixed latency** (5.11).
9. **Asynchronous reset on every flop except the register file** (6).
10. **Three-entry fetch FIFO in FULL** (5.3), to keep the instruction request free of
    combinational input dependence.
11. **Timer inside the macro at the CLINT addresses** (5.13, 4.8), at the price of a decode
    behind the EX adder.
12. **FULL on sky130; TINY on the open Tiny Tapeout shuttle, IHP SG13CMOS5L** (9, 10).
13. **A restricted SystemVerilog subset accepted by all tools without a converter**,
    established by a self-test (7).
14. **Random program generator written for this project**, qualified by seeded faults (8.3,
    8.8).
15. **TINY keeps the 64-bit counters and timer the privileged specification requires**, which
    puts it at 12 tiles (10.3).
16. **Lockstep against upstream Spike with an explicit list of reconciled differences** (8.1).

## 15. Alternatives considered

| Topic | Alternative | Why not (for now) |
|---|---|---|
| Branch resolution | In ID, one-cycle penalty | Needs forwarding into ID and a second stall class; puts the comparison on the fetch path. |
| Early JAL, static prediction | JAL resolved in ID; backward branches predicted taken | JAL in ID: one adder and one more source on the fetch-address mux, saves a cycle per JAL. Backward-taken prediction: a few percent of CoreMark/MHz, adds a mispredict path. Deferred to keep one redirect source in M1; candidates for M6. Compared later with a branch target buffer, which gains more ([predictor.md](predictor.md) section 1). |
| Registered redirect | Fetch address from a register; three-cycle taken penalty | About 8 to 9% of CoreMark/MHz at 12% taken transfers; adopted only if it shortens the clock by more. |
| Fetch response bypass | Response visible to ID in the cycle it arrives when the FIFO is empty | Penalties of 1 and 3 cycles, but puts the instruction input with its external delay in front of decode and the register read. |
| Fetch kill | An output that lets the slave abandon a fetch | Would help the TINY serial memory after a redirect, but changes rules P2 and P4. Deferred. |
| Data request timing | Registered request from MEM, response in WB | All outputs registered, but the load value then arrives a stage later: either a two-cycle load-use penalty or a long path from the data input through forwarding into the ALU. |
| Overlapping data accesses | Never present a request until the previous response has been seen in an earlier cycle | Removes the input-to-output path but costs a cycle for every memory instruction that follows another. Kept as the fallback. |
| Bus errors | No error input; or imprecise errors delivered as an interrupt | The first drops three exception causes. The second is what some commercial cores do for pipelined buses, but imprecise faults are hard to test and to explain. |
| CSR timing | Flush everything behind every CSR instruction at commit (revision 0.1 of this document) | Four cycles and a refetch instead of three cycles; lets a wrong-path instruction compute with a stale register; in TINY every refetch is a new serial address phase. |
| CSR timing | Execute CSR instructions in EX with forwarding of CSR state | Faster handlers, but every CSR needs hazard analysis against in-flight writers and traps. |
| Interrupt point | Take the interrupt at the commit boundary of any instruction | Younger memory requests may already be on the bus; needs extra gating. The carrier avoids the case by construction. |
| Interrupt decision | Check the request again when the carrier commits, and cancel it if the input has dropped (revision 0.1) | Gives "pending at commit" exactly, but adds a cancel-and-refetch path, a seventh commit outcome and a hold-off flag to prevent starvation. The privileged specification does not require it. |
| Interrupt latency | Turn a multiply or divide in progress into the carrier | Cuts the worst case from about 40 cycles to about 7. Not needed by any requirement here; the unit is abortable, so it could be added. |
| Reset | Synchronous reset on control flops only | A gate on every D input, and on IHP a tie cell per unreset flop. |
| Multiplier | Single-cycle or three-cycle full multiplier | Much larger, and likely the critical path on these libraries. `MUL_STEP` keeps the trade-off adjustable and measurable. |
| Divider | Early termination; radix 4 | Early termination makes latency depend on the operands. Radix 4 halves the cycles for two subtract-and-compare levels per cycle and more verification. Division is rare in CoreMark; Dhrystone has one per run. |
| Register file | Latches or a RAM macro | Latches complicate timing analysis and formal; a macro complicates the open flow. Flops are the plain choice. |
| Compressed instructions | Implement C | IALIGN becomes 16: fetch realignment across words, different `mepc` and cause-0 rules, a different riscv-formal model set and test suites. Outside the brief (RV32IM). It would be the largest single throughput gain for TINY, where time goes into shifting instruction bits. |
| Unprivileged counters | Read-only `cycle` and `instret` shadows | Four address decodes, but `time` cannot be provided, so Zicntr still could not be claimed. |
| Timer placement | Outside the macro on the external bus | Removes the decode from the request-valid and ready paths, but the macro would then need an external block to raise the timer interrupt. |
| Random generator | riscv-dv as the only generator | No RV32E target and no ready RV32IM machine-mode target; needs a development Verilator. Kept as the second source for FULL if the seeded-fault results call for one. |
| SystemVerilog front end | The slang front end, or sv2v | slang is newer and not what riscv-formal's scripts or the Tiny Tapeout port check use; sv2v adds a conversion step between what is verified and what is synthesised. |

## 16. Changelog

| Rev | Date | Change |
|---|---|---|
| 0.1 | 2026-12-25 | First draft. |
| 0.2 | 2026-12-25 | After independent review of 0.1 (eight reviewers, 93 findings; the 78 findings of seven reviewers were each checked by a second reviewer, 61 confirmed and 17 confirmed in part, and the second reviewers added 11; the 15 findings of the interview-defence reviewer were not second-checked; the findings table is `docs/review/spec-rev0.1-findings.tsv`) and after the tool self-test. Changes to the design: CSR instructions are serialised by a hold in decode instead of a commit flush; the interrupt decision is made once in decode and no longer re-checked at commit; outstanding fetch requests are capped at `FETCH_DEPTH` including discarded ones, with rules for events in the same cycle; a fetch-enable flop keeps the request low in reset; the EX redirect is suppressed behind a flush-class instruction; forwarding sources are registers only; the multiply/divide unit's behaviour under `mem_wait` is defined; the hazard table is renumbered and extended from H1 to H20 to H1 to H26; `FETCH_DEPTH` is limited to 1 to 3; `rvp_full_top` gets an interface definition and a synchronised-reset output; TINY keeps the 64-bit counters and timer (`CNT_WIDTH` removed); `MD_WIDTH` added. Corrections: interrupt latency stated as a table; the trace port defined in full; section 2 made normative with legal values; reset domain and area arithmetic; coding rules from measurements. Plans: reference-model reconciliation table, applicability rule, checker self-tests, corrected riscv-formal descriptions and depth minimums, milestone exit criteria that can only be met by passing results, SDC contents, two Fmax quantities, expanded signoff definition, noise method with equivalent variants, baseline tagging; the statement about what the Tiny Tapeout flow enforces was wrong and is corrected; TINY size estimate redone. |
| 0.3 | 2026-12-25 | After a second independent review, of 0.2 (six reviewers, 56 findings, every one checked by a second reviewer: 50 confirmed, 6 confirmed in part, none rejected; no blocker, 13 major, several of them the same point seen by more than one reviewer; `docs/review/spec-rev0.2-findings.tsv`). Three reviewers wrote cycle models of the control rules and ran them against random programs; none found an architectural error (the largest run: 36,000 programs over the three FIFO depths and four bus timing modes, no failure, and seven seeded rule faults all detected). The design is unchanged. Corrections to normative text: the interrupt latency table and its precondition (a request can be withdrawn by an instruction already past decode); rule P8 now requires slaves to be reset with the core; P7 is a rule for the core; one way of counting cycles after reset; the over-fetch bounds are `FETCH_DEPTH` - 1 and + 1; the statement that a squashed instruction raises no redirect has one exception, with a software rule that follows from it; the cycle costs hold for `FETCH_DEPTH` = 3 only, and the other depths are stated; `mtime` and counter writes, `mtval` sources, the load-use hold, the write-through value under a CSR instruction and the redirect flag are made unambiguous; a redirect and a commit flush cannot coincide. Plans: the riscv-formal checks `csrc_inc`, `csrc_zero` and `csrc_const` are replaced by project-owned properties (the first fails on a correct core, the second cannot fail, the third lacks trace groups); FENCE.I moves to M1 so that `rv32ui` can pass there; TINY runs with both FIFO depths from M1; parameter sweep; per-corner virtual clock latency; numeric design-rule limits; TINY gate-level recipe; TINY address map; the Tiny Tapeout template is tried locally in M1. Coding rules from new measurements: `bind`, two assertion forms and assertions in asynchronous-reset blocks are rejected by one tool or another; the assertion form, the parameter check, `casez` and signed multiplication are now in the self-test. The count of the first review is corrected (93 findings, not 86). |
| 1.0 | 2026-12-25 | Approved by the owner without changes to the design. Decisions of section 10.4 recorded: TTIHP27a, 12 tiles, no UART transmitter, public repository under Apache-2.0. The edits of revision 0.3 were not reviewed again independently; the RTL reviews of M1 to M3, which work from this document, cover them. The cycle model of the largest review run is kept in `docs/review/cycle_model/`. |
| 1.1 | 2026-12-25 | During M1. No change to the design. Section 7: two more constructs without a spelling that all tools accept. Section 8.2: the TINY architecture tests come from ACT4 group E through a project driver, with the ACT3 suite kept as the fallback. |
| 1.2 | 2026-12-25 | During M1, before the directed tests were first run with the RTL. No change to the design. Section 8.2, rows that cannot occur: with `FETCH_DEPTH` = 1 and zero-wait memory H12, H21 and H25 cannot occur either, for the reason already given for the other rows; the wait-state mode that brings instructions into adjacent stages is named. |
| 1.3 | 2026-12-25 | During M1. No change to the design. Section 4.7: a faulting store shows its data on `rvfi_mem_wdata`; the text did not say, and the riscv-formal check `bus_dmem_io_write_fault` needs it (`docs/bugs.md`, entry 1). Section 7, rule 4: how the property module of `formal/props/` looks at registers inside the core without a hierarchical reference in the RTL. Section 8.4: the `bus_dmem_io_*` checks do allow every address to be declared I/O and are used. |
| 1.4 | 2026-12-26 | After the independent RTL review of M1 (four reviewers, `docs/review/rtl-m1-findings.tsv`) and during M2. No change to the design. Section 2: where parameters are checked and why the switches of `rvp_core` are integers (`docs/bugs.md`, entry 4); what `RVP_ASSERT` adds. Sections 5.2, 5.8 and H25: a commit flush can follow a redirect by more than one cycle when the faulting access waits; the text said one. Section 4.7: memory fields of records without an access. Section 6: which internal state can be unknown on a wrong path. Section 5.11: latency table confirmed. Section 8.4: the exhaustive simulation and the equivalence proof of the multiply/divide unit are done at 8 bits only; the reference of that proof is a sum of digit products, itself compared with `*` exhaustively. Section 12: the CSR groups and extension signals of the trace port come with M3. |
| 1.5 | 2026-12-26 | During M3. No change to the design. Section 2: the Machine ISA version is settled as 1.13. Section 5.11: the last multiply iteration is not written back (review finding M-2). Section 5.14: the cost of a multiply with one fetch entry for every `MUL_STEP` (M-3). Section 7: `rvp_sync2` is a module of its own. Section 8.1: external tests that touch a row of the reconciliation table run without the comparison with Spike. Section 8.4: properties of the timer block and of the wrapper logic; the assumption on `x0` to `x15` also belongs to the `csrw` checks of TINY. |
| 1.6 | 2026-12-26 | During M4 and M5. No change to the design. Section 2: `rvp_full_top` also checks a parameter (review finding T-2). Section 3.4: an exception, MRET or FENCE.I squashes an interrupt carrier that is already behind it and the decision is made anew (C-1, I-1); if one of them is in the pipeline, the oldest decides the latency and not the largest entry of the table (I-2). Section 4.7: `mip` is not chained between records (T-1). Section 8.4: riscv-formal's instruction models are also applied to every record and proven by induction. Section 8.5: how the functional bins are counted. |
| 1.7 | 2026-12-26 | During M4 to M6. No change to the design. Section 8.3: the size of the random regression. Section 8.4: a progress property, so that the absence of a hang is also shown by induction. Section 8.8: a control run without a fault, and the limits of the seeded-fault runs. Section 9.1: drivers without a load have no parasitics; how the exceptions are found. |
| 1.8 | 2026-12-26 | During M7. Section 10.2 describes the TINY system as built instead of as proposed: the bridge's guarantees are proven instead of planned, its start-up sequence resets a RAM left in quad mode, the address decode sits outside the bridge, the read-sample option is `ui_in[7]`, and the throughput is measured. Section 8.4: the bridge is proven by induction instead of checked to a bound. |
| 1.9 | 2026-12-26 | During M6, five changes that shorten paths of the slow-corner reports of FULL. No instruction takes a different number of cycles, with one exception named below. Section 5.9: the register numbers for the forwarding are compared in ID and the four selects are flops. Section 5.11: the partial products are reduced by carry-save adders before the one carry-propagate adder. Sections 5.4, 5.5: `pc + imm` of branches and JAL is added in ID. Section 5.5: the data address comes from the adder of the JALR target instead of from the ALU. Section 4.8: the region compare no longer decides the ready the core sees; a timer access takes one cycle more if the slave on the pins is not ready at that moment. An instruction in EX behind one that is going to flush may now see a wrong operand. It is dropped, makes no request and no redirect (rule S1), and the properties about operands in EX say so. After an independent review of the five changes, sections 4.8, 5.9, 5.13 and 8.4 say what the macro expects of `dmem_req_ready_i` and which instructions the forwarding rules hold for. |
| 1.10 | 2026-12-26 | During M6, after the first comparison layouts. No change to the design. Section 5.14: measured CPI. Section 9.1: the measured cost of a layout run and the plan; the comparison of RTL versions is made at 17 ns without buffer insertion in setup repair, with the reason; members of a cluster are told apart without their names, and small steps of the utilisation replace the period steps. |
| 1.11 | 2026-12-26 | During M6. No change to the design. Section 9.1: the routed netlist is proven equivalent to the RTL by a script of the project instead of by the optional step of the flow. |
| 1.12 | 2026-12-26 | During M6, a sixth change to the RTL for the same reason as in 1.9, with no effect on any cycle count or output. Section 5.4: the adder for `pc + imm` in ID no longer waits for the check for illegal instructions. The comparison layouts at 17 ns had shown that the change of 1.9 that put the adder there made the longest path of the synthesised logic deeper. |
| 1.13 | 2026-12-26 | During M6, a seventh change to the RTL, without an effect on any cycle count. Sections 5.4, 5.8, 5.9: the fields of ID/EX and EX/MEM load whenever their stage can take something, and only the valid bit depends on the holds, the redirect, the flush and the wait of EX. Before, the enable of about 270 flops waited for all of these, and that was the slowest path from a pin into a register. While its valid is 0, the payload of a data request and the record of the trace port can differ from before. Section 6: in a four-state simulation two more valid bits can be unknown in the cases described there. An independent review of this change and the one before proved the old and the new RTL equal. |
| 1.14 | 2026-12-26 | During M6. No change to the design. Section 9.1: a third set of clusters at 16 ns with the settings of the reported layout, how a change is reported whose gain does not hold at every clock, and the real number of layout runs. |
| 1.15 | 2026-12-26 | During M6. No change to the design. Sections 6 and 9.1: the gate-level comparison is made with defined and with unknown values in the environment. The first gate-level run of the final netlist failed the old criterion in 24 programs, because three outputs without a meaning are unknown there while the RTL shows 0; section 6 has the analysis. The comparison with defined values has no exception. |
| 1.16 | 2026-12-26 | During M7, after an independent review of the bridge (`docs/review/rtl-m7-findings.tsv`). No change to the design. Section 10.2 names two more states of the flash that the start-up does not end: power-down, which `docs/bridge.md` already listed, and burst wrap, which was missing in both (finding B-1, not fixed, `docs/bugs.md` entry 12). |
| 1.17 | 2026-12-26 | After the review of the bridge, a change of `rvp_qspi_bridge` (`docs/bugs.md`, entry 12). Section 10.2: the start-up ends every mode of the flash named there, instead of asking for a power cycle; an open read is not continued past the end of the flash. FULL and the core are not affected. |
| 1.18 | 2026-12-27 | After a final check of the documents against the files. No change to the design. Section 5.11: the one condition for division by zero is named. Section 8.2: the random part of the parameter sweep is seeds 1 to 20 (it had not been run); cover rows 27 and 28 are in the table of rows that cannot occur, as the script has had them. Section 8.4: which instructions riscv-formal's model has; the interrupt latency is proven for one-cycle memories without a multiply or divide only; how the progress bound counts; what the `cover` check asks. Section 8.5: the files with the exclusions and the holes. Section 8.8: not every assumption set has a cover run; for a group of the core a seeded fault counts only if a statement of that group finds it; where the expected assumptions are kept. Section 9.1: two criteria of the gate-level runs are worded as the scripts have checked them all along, which is less than the text said: the pin trace covers the two memory ports out of reset (the equivalence proof covers every output), and the set has riscv-tests and no architecture tests. Section 10.2: the full list of flash states that are not recovered, and what is proven about the frames. The criterion of at least three counted timing changes (section 9.1, M6) is unchanged; two meet it (`results/full/improvements.md`). |
| 1.19 | 2026-12-27 | After the project was finished: `rvp_full_top` on an FPGA. No change to the design. Section 13 names the new folder `fpga/`; its README describes the system around the macro. |
| 1.20 | 2026-12-28 | The table of commands in section 13 names `make fpga` and says that `make reproduce` leaves `results/fpga/` out. No change to the design. |
| 1.21 | 2026-12-28 | FreeRTOS runs on `rvp_full_top` in simulation. Section 13 names its programs, its document and `make freertos`. No change to the design. |
| 1.22 | 2026-12-29 | Section 13: `make reproduce` leaves out `results/cache/fpga.txt` as well, which needs Vivado; the line on `PROGRESS.md` is reworded. No change to the design. |
| 1.23 | 2026-12-30 | An optional branch target buffer, parameter `BTB_ENTRIES`, specified in `docs/predictor.md`. With the default 0 the core is the one from before, which is proven (`results/predictor/off.txt`). Section 1.2: what was added outside the baseline. Section 2: the parameter. Section 4.3: the rule about over-fetch does not hold with the buffer. Section 13: `make fpga` also makes `results/predictor/arty*.txt`, and `make reproduce` leaves them out. Sections 8.2, 9.1, 14 and 15 point to the document. |

## 17. References

Read on 2026-12-25. Version pins for the tools are in `scripts/versions.env`.

1. The RISC-V Instruction Set Manual, Volume II: Privileged Architecture, machine-level ISA
   chapter (`riscv/riscv-isa-manual`, `src/priv/machine.adoc`, main branch). The two quoted
   clauses are from one sentence of its section on `mip` and `mie`.
2. lowRISC Ibex documentation: the configuration table in the README and
   `examples/sw/benchmarks/README.md` (CoreMark/MHz by configuration and the
   cycles-per-iteration formula); the VexRiscv and Hazard3 READMEs for further published
   figures.
3. YosysHQ riscv-formal at the pinned commit: `docs/`, `checks/`, `insns/`.
4. LibreLane 3.1.1: documentation and source at the release tag; open_pdks and IHP-Open-PDK at
   the commits that release pins.
5. Tiny Tapeout: the shuttle page and price calculator at app.tinytapeout.com, the
   specifications and FAQ at tinytapeout.com, and the `tt-support-tools`,
   `ttihp-verilog-template` and `tinytapeout-ihp-27a` repositories; the memory Pmod's
   documentation and the flash and RAM datasheets.
6. riscv-arch-test, branch `act4`, at the pinned commit; Sail RISC-V model 0.17.1.
7. Spike (`riscv-software-src/riscv-isa-sim`) at the pinned commit; the co-simulation
   documentation of lowRISC Ibex for the method.
8. Pilato, "Reproducible but Not Robust: An Empirical Study of Open-Source RTL-to-GDS Flows",
   arXiv:2612.09567. Read through a summary; its figures are to be re-read in the paper
   before they are quoted outside this plan.
9. EEMBC CoreMark repository and licence; the Dhrystone 2.1 distribution at netlib.
