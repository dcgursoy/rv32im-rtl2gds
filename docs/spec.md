# rvp: a five-stage RV32IM core. Specification

| | |
|---|---|
| Revision | 0.1 (draft for review) |
| Date | 2026-12-25 |
| Status | No RTL exists. RTL work starts when this document is approved. |

This document is the contract the RTL is written against and the reference the independent RTL
reviewers work from. Where the RTL and this document disagree, one of them has a bug, and the
fix is logged either in `docs/bugs.md` (RTL was wrong) or in the changelog in section 16 (the
specification was wrong or changed).

Sections 3 to 6 are normative. Sections 8 to 12 are plans. Section 14 lists the decisions I
made on your behalf that you are most likely to want to change; reading that section first is
the fastest way to review.

Module and file names use the prefix `rvp_` (RISC-V, pipelined).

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
5. A core whose correctness argument can be stated precisely: which properties are checked by
   simulation, which by bounded model checking and to what depth, and which are proven for all
   time by induction.
6. A physical implementation that is clean at signoff (DRC, LVS, antenna, setup and hold at
   every signoff corner), with the timing reports feeding back into the RTL.

### 1.2 Non-goals

- No compressed (C), atomic (A) or floating-point (F, D) extensions.
- No user or supervisor mode, no PMP, no debug module, no hardware performance counters beyond
  `mcycle` and `minstret`.
- No caches and no branch prediction in the baseline. Taken control transfers are resolved in
  EX and cost two cycles. Section 15 lists what could be added later; anything added changes
  this document first.
- No bus-standard wrapper (AXI, Wishbone, OBI). The interface in section 4 is close enough to
  OBI that a bridge is a small exercise, but none is delivered.
- Nothing is submitted to a shuttle by me. The TINY configuration is taken to a
  submission-ready GDS and stops there.

## 2. Configurations

Both configurations instantiate the same `rvp_core`. There is no `ifdef` on the configuration:
the differences are module parameters and which top-level wrapper is used. The only
compile-time define in the core is `RVP_RVFI`, which adds the RVFI trace port for simulation
and formal runs and is never set for synthesis.

| Parameter | Meaning | FULL | TINY (provisional, see section 10) |
|---|---|---|---|
| `RV32E` | 16 integer registers instead of 32; register fields above 15 are illegal | 0 | 1 |
| `EXT_M` | multiply/divide unit present; M opcodes legal | 1 | 0 |
| `MUL_STEP` | multiplier bits retired per cycle (1, 2, 4, 8, 16 or 32) | 8 | not used |
| `FETCH_DEPTH` | fetch FIFO entries (1 to 4) | 3 | 2 |
| `CNT_WIDTH` | width of `mcycle` and `minstret` (64, or 0 for none) | 64 | to be decided with the tile budget |
| `RF_RESET` | register file flops have a reset (section 6) | 0 | 1 |
| `RESET_PC` | PC after reset | `0x8000_0000` | `0x0000_0000` |
| top level | | `rvp_full_top`: core, timer, reset and interrupt synchronisers | `tt_um_*`: core, timer, serial-memory bridge, GPIO |
| ISA string | | `RV32IM_Zicsr_Zifencei` | `RV32E_Zicsr_Zifencei` |

The TINY column is a proposal. Its final shape depends on the shuttle facts and the tile budget
you approve (section 10).

## 3. Architecture: what software sees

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
- With `RV32E`, any register field that the instruction format actually uses (`rs1`, `rs2`,
  `rd`) with a value above 15 makes the instruction illegal.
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
| `0x305` | `mtvec` | RW | 0 | `BASE` (bits 31:2). `MODE` reads 0: direct mode only. |
| `0x310` | `mstatush` | writes ignored | 0 | Reads 0. |
| `0x320` | `mcountinhibit` | RW | 0 | `CY` (bit 0) stops `mcycle`, `IR` (bit 2) stops `minstret`. |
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

Rules:

- Any CSR address not in the table raises an illegal-instruction exception. That includes the
  unprivileged counters (`cycle`, `time`, `instret`), `mcounteren`, `medeleg`, `mideleg`,
  `menvcfg`, the PMP registers and the debug and trigger registers.
- A CSR instruction that would write a read-only CSR (address bits 11:10 equal to `11`) raises
  an illegal-instruction exception. CSRRS and CSRRC with `rs1 = x0`, and CSRRSI and CSRRCI with
  a zero immediate, do not write and so are legal on read-only CSRs.
- "Writes ignored" means the write is legal, raises nothing and changes nothing.
- `mcause` is a WLRL field. Software may write any value whose code fits in five bits; other
  values are outside what WLRL guarantees and the random test generator does not produce them.
- If a CSR instruction writes `minstret` or `minstreth`, the written value replaces the
  increment for that instruction, so the next instruction reads exactly what was written.
  A write to `mcycle` or `mcycleh` replaces the increment in the cycle the write commits.
- `mcycle` counts every clock cycle out of reset, including stall cycles, unless
  `mcountinhibit.CY` is set. `minstret` counts instructions that retire without a trap, unless
  `mcountinhibit.IR` is set.

### 3.3 Synchronous exceptions

| Cause | Name | Detected in | `mepc` | `mtval` |
|---|---|---|---|---|
| 0 | Instruction address misaligned | EX, on a taken branch or a jump whose target has bit 1 set | PC of the branch or jump | The target address |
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
  raised on the jump or branch itself, so the link register is not written.
- If one instruction qualifies for several exceptions, the one detected in the earliest stage
  wins. That gives the priority order the privileged specification requires: fetch access
  fault, then illegal instruction, ECALL or EBREAK, then misaligned target, then misaligned
  data address, then data access fault.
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
- An interrupt is taken when `mstatus.MIE` is 1 and `mip & mie` is not zero, at an instruction
  boundary chosen by the core. The instruction at that boundary does not execute and its PC is
  written to `mepc`. `mcause` gets bit 31 set and the highest-priority cause that is pending
  and enabled in the cycle the trap is taken. `mtval` gets 0. The `mstatus` update is the same
  as for an exception.
- Guarantee: whenever the core takes an interrupt with cause `c`, `mip[c]`, `mie[c]` and
  `mstatus.MIE` are all 1 in the cycle the trap commits. The core never reports an interrupt
  that has already gone away (section 5.12 explains how).
- Latency: from the cycle a pending and enabled interrupt is visible in `mip` to the fetch
  request for the first handler instruction is three cycles, plus the time the instructions
  already in EX and MEM need to finish (at most one divide, plus memory wait states).

### 3.5 State after reset

- PC is `RESET_PC`. All CSRs hold the reset values in section 3.2. `mip` reflects its inputs
  from the second cycle after reset.
- The integer registers `x1` to `x31` hold unknown values after reset when `RF_RESET` is 0,
  and 0 when it is 1. Software must write a register before reading it in either case.
  (`x0` always reads 0.)
- No bus request is made while reset is asserted.

### 3.6 Implementation-defined choices, collected

| Item | Choice | Allowed because |
|---|---|---|
| `mtvec.MODE` | Direct only | `mtvec` is WARL |
| WFI | No-op | Privileged specification, WFI section |
| Misaligned data access | Trap | ISA manual lets the execution environment choose |
| `mtval` on illegal instruction | Instruction bits | Either this or 0 is allowed |
| `mtval` on EBREAK | PC | Matches both reference models (checked in milestone M3) |
| `mhpmcounter*`, `mhpmevent*` | Read-only zero | Privileged specification, hardware performance monitor section |
| Unprivileged counter CSRs | Absent (illegal) | Zicntr is not claimed |
| `x1` to `x31` at reset | Undefined | ISA manual does not define them |

## 4. Interfaces

Signal names end in `_i` for inputs and `_o` for outputs. Active-low signals have an `n`
before the direction suffix.

### 4.1 Clock and reset

| Signal | Dir | Description |
|---|---|---|
| `clk_i` | in | Single clock. Every flop is rising-edge triggered. No clock gating, no latches. |
| `rst_ni` | in | Active-low reset. Asserted asynchronously, released synchronously to `clk_i`. |

Flops in `rvp_core` use an asynchronous active-low reset (`negedge rst_ni` in the sensitivity
list). The core requires that `rst_ni` is released synchronously to `clk_i`. The top-level
wrappers (`rvp_full_top` and the Tiny Tapeout wrapper) contain the usual two-flop reset
synchroniser, so the pad-level reset may be asserted and released at any time; it must be held
low for at least four clock cycles. Section 6 gives the reasons for this reset style.

### 4.2 Memory interface protocol

Both memory interfaces use the same two-channel protocol: a request channel with valid and
ready, and a response channel with valid only.

| Rule | Statement |
|---|---|
| P1 | A request is transferred on a rising clock edge at which `req_valid` and `req_ready` are both 1. |
| P2 | Once `req_valid` is 1 it stays 1, and the request payload stays unchanged, until the request is transferred. The core never withdraws or changes a request it has presented. |
| P3 | `req_valid` never depends combinationally on `req_ready` of the same interface. The slave may make `req_ready` depend on `req_valid`. |
| P4 | Every transferred request gets exactly one response: one cycle with `rsp_valid` = 1. Responses come in request order. |
| P5 | A response comes no earlier than the cycle after its request was transferred. There is no upper bound in the protocol; the verification environment assumes one (section 8). |
| P6 | There is no response back-pressure. The core is always able to take a response to a request it has made. |
| P7 | `rsp_rdata` and `rsp_err` are meaningful only when `rsp_valid` is 1. When `rsp_err` is 1 the access failed and `rsp_rdata` is ignored. |
| P8 | During reset the core drives `req_valid` to 0. The slave must drop any outstanding request when reset is asserted. |
| P9 | The slave must not make `rsp_valid` or `rsp_err` depend combinationally on `req_valid` or the request payload. (A response belongs to an earlier request, so a correct slave has no reason to.) |

A one-cycle synchronous RAM satisfies these rules with `req_ready` tied to 1 and `rsp_valid`
equal to the registered request-transferred signal. It then serves one access per cycle.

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

- Up to `FETCH_DEPTH` fetch requests may be outstanding at once.
- Fetches are speculative. The core may fetch from an address it never executes (after a
  branch, a trap, or sequentially past the end of a program) and silently discards the
  response. Instruction memory must therefore have no read side effects, and an error response
  to a discarded fetch has no effect.

### 4.4 Data interface

| Signal | Dir | Width | Description |
|---|---|---|---|
| `dmem_req_valid_o` | out | 1 | Load or store request. |
| `dmem_req_ready_i` | in | 1 | |
| `dmem_req_addr_o` | out | 32 | Byte address of the access, as computed by the instruction. |
| `dmem_req_we_o` | out | 1 | 1 for a store, 0 for a load. |
| `dmem_req_strb_o` | out | 4 | Byte lanes used by the access, relative to the word that contains the address. Valid for loads and stores. |
| `dmem_req_wdata_o` | out | 32 | Store data, already shifted to the byte lanes in `strb`. Lanes not in `strb` are 0. |
| `dmem_rsp_valid_i` | in | 1 | |
| `dmem_rsp_rdata_i` | in | 32 | The whole word at `addr[31:2]`. The core picks the lanes it asked for. |
| `dmem_rsp_err_i` | in | 1 | Access failed; becomes a load or store access fault. |

- At most one data request is outstanding at a time. The core may present the next request in
  the same cycle in which the response to the previous one arrives, so back-to-back loads and
  stores do not lose a cycle.
- Data requests are not speculative. A request is presented only when it is certain that no
  older instruction will trap or otherwise redirect execution, so every transferred request
  belongs to an instruction that executes. A slave with read side effects (a FIFO, a
  clear-on-read status register) is safe on this interface.
- A store response carries `rsp_err` only; `rsp_rdata` is ignored.
- The slave uses `addr[31:2]` and `strb`. `addr[1:0]` duplicates information in `strb` and is
  provided for slaves that work in byte addresses (the serial-memory bridge in TINY).

### 4.5 Interrupt inputs

| Signal | Dir | Description |
|---|---|---|
| `irq_ext_i` | in | Machine external interrupt, level, synchronous to `clk_i` at the core boundary. |
| `irq_soft_i` | in | Machine software interrupt, level. |
| `irq_timer_i` | in | Machine timer interrupt, level. |

In `rvp_full_top` the timer and software interrupts come from the internal timer block
(section 5.13) and the external interrupt pin passes through a two-flop synchroniser.

### 4.6 Combinational paths from inputs to outputs

A hard macro is easier to integrate when no output depends combinationally on an input. The
core has exactly one such path, and it is deliberate:

- `dmem_rsp_valid_i` and `dmem_rsp_err_i` to `dmem_req_valid_o`.

It exists because a new data request may be presented in the cycle the previous response
arrives (full throughput), but only if that response is not an error (precise faults: the
younger access must not happen if the older one faulted). The path is two gates deep. Section
15 records the alternatives. If the place-and-route results show this path limiting the clock,
the fallback is to forbid the overlap, which costs one cycle for a memory instruction that
directly follows another one; that would be a specification change with a measured cost.

Every other output is a function of registers only. In particular the instruction request does
not depend on any input in the same cycle, which is why the fetch FIFO has three entries
(section 5.3).

### 4.7 RVFI trace port

With `RVP_RVFI` defined, `rvp_core` has the RISC-V Formal Interface as an extra output port,
one retirement channel (`NRET` = 1), driven from the commit stage:

`rvfi_valid`, `rvfi_order[63:0]`, `rvfi_insn[31:0]`, `rvfi_trap`, `rvfi_halt`, `rvfi_intr`,
`rvfi_mode[1:0]`, `rvfi_ixl[1:0]`, `rvfi_rs1_addr[4:0]`, `rvfi_rs2_addr[4:0]`,
`rvfi_rs1_rdata[31:0]`, `rvfi_rs2_rdata[31:0]`, `rvfi_rd_addr[4:0]`, `rvfi_rd_wdata[31:0]`,
`rvfi_pc_rdata[31:0]`, `rvfi_pc_wdata[31:0]`, `rvfi_mem_addr[31:0]`, `rvfi_mem_rmask[3:0]`,
`rvfi_mem_wmask[3:0]`, `rvfi_mem_rdata[31:0]`, `rvfi_mem_wdata[31:0]`, and the
`rvfi_csr_<name>_{rmask,wmask,rdata,wdata}` groups for the CSRs listed in section 8.4.

Conventions:

- One `rvfi_valid` pulse per instruction that reaches the commit stage and either retires or
  raises a synchronous exception. `rvfi_order` starts at 0 and increases by 1 per pulse.
- An instruction that raises an exception is reported with `rvfi_trap` = 1, `rvfi_rd_addr` = 0
  and both memory masks 0. `rvfi_pc_wdata` is the handler address.
- An instruction displaced by an interrupt is not reported at all, because it did not execute.
- `rvfi_intr` is 1 on the first instruction reported after any trap entry (exception or
  interrupt), that is, the first instruction of the handler.
- `rvfi_mode` is 3 and `rvfi_ixl` is 1 always. `rvfi_halt` is 0 always.
- `rvfi_rs1_rdata` and `rvfi_rs2_rdata` are the operand values the instruction actually used
  (after forwarding). A register the instruction does not read is reported with address 0.
- `rvfi_mem_addr` is the word address (bits 1:0 zero) and the masks are byte lanes, matching
  the data interface.
- The registers that exist only to carry RVFI data down the pipeline are inside the same
  `ifdef` and do not exist in the synthesised design.

## 5. Microarchitecture

### 5.1 Overview

```
              IF               ID               EX                MEM              WB
        +-----------+    +-----------+    +-------------+    +------------+    +-----------+
 imem   | fetch_pc  |    | decode    |    | forward mux |    | wait for   |    | COMMIT    |
 req <--| request   |    | immediate |    | ALU, compare|    | response   |    | regfile wr|
 imem   | fetch FIFO|--->| regfile rd|--->| target adder|--->| load align,|--->| CSR rd/wr |
 rsp -->| (head is  |    | load-use  |    | mul/div     |    | sign extend|    | trap, MRET|
        |  IF/ID)   |    | irq mark  |    | dmem request|    |            |    | RVFI      |
        +-----------+    +-----------+    +-------------+    +------------+    +-----------+
              ^                ^             |   ^   ^   dmem     |  ^ dmem          |
              |                |             |   |   |   req -->  |  | rsp           |
              |                |             |   |   +-- forward -+  |               |
              |                |             |   +------ forward ----|---------------+
              |                +------------ | -- write-through -----|---------------+
              +--- redirect: taken branch, --+                       |               |
              |    JAL, JALR (2 cycles)                              |               |
              +--- commit flush: trap, MRET, CSR, FENCE.I, (4 cycles) ---------------+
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
        chk[load-use check, irq mark]
    end
    subgraph EX
        fwd[forward muxes] --> alu[ALU, compare]
        fwd --> tgt[target adder]
        fwd --> md[mul/div]
        alu --> dreq([dmem request])
    end
    subgraph MEM
        drsp([dmem response]) --> ld[load align]
    end
    subgraph WB
        commit[commit: regfile, CSR, trap]
    end
    fifo --> dec --> fwd
    rf --> fwd
    alu --> ld
    md --> ld
    ld --> commit
    ld -. forward .-> fwd
    commit -. forward .-> fwd
    commit -. write-through .-> rf
    tgt -. redirect, 2 cycles .-> fpc
    commit -. commit flush, 4 cycles .-> fpc
```

What each stage does:

| Stage | Work | State it owns |
|---|---|---|
| IF | Issues fetch requests, buffers responses, tracks the PC of each buffered instruction. | `fetch_pc`, fetch FIFO, outstanding and discard counters, request hold register |
| ID | Decodes the instruction at the FIFO head, builds the immediate, reads the register file, detects illegal instructions, ECALL and EBREAK, checks for a load-use hazard, marks the instruction if an interrupt is requested. | none (the FIFO head is the IF/ID register) |
| EX | Selects operands (forwarding), runs the ALU, the branch comparison and the target adder, runs the mul/div unit, checks data and target alignment, presents the data request, redirects fetch on a taken control transfer. | ID/EX register, mul/div state |
| MEM | Waits for the data response, extracts and extends load data, records an access fault. | EX/MEM register |
| WB | Commits: writes the register file, performs CSR reads and writes, takes traps, executes MRET, flushes and redirects after any of those, emits RVFI. | MEM/WB register, CSRs |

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
   an address that WB supplies. The flush classes are:

   | Class | Restart address | Why it flushes |
   |---|---|---|
   | Exception carrier (any instruction with a recorded exception) | `mtvec` | trap |
   | Interrupt carrier (section 5.12) | `mtvec`, or its own PC if the interrupt has gone away | trap |
   | MRET | `mepc` | control transfer decided at commit |
   | Any CSR instruction | `pc + 4` | younger instructions may have read stale CSR state or the stale value of `rd` |
   | FENCE.I | `pc + 4` | younger instructions may be stale code |

4. Everything in IF, ID, EX and MEM is therefore speculative and can be discarded by clearing
   valid bits. No stage other than WB needs an undo mechanism.

Consequences worth stating:

- CSR instructions read and write the CSR atomically in WB. There is no CSR forwarding and no
  CSR hazard logic. The price is four lost cycles per CSR instruction, which only matters in
  trap handlers.
- A trap costs the same four cycles regardless of the stage that detected the exception.
- The branch redirect from EX is speculative like everything else before WB. If an older
  instruction then flushes, the commit flush simply overrides it.

### 5.3 IF: fetch

State: `fetch_pc` (address of the next request to issue), a FIFO of `FETCH_DEPTH` entries each
holding an instruction word and an error bit, `head_pc` (PC of the entry at the FIFO head), a
count of outstanding requests, a count of outstanding requests whose responses must be
discarded, and a hold register for a request that has been presented but not yet accepted.

Behaviour:

- A new request is presented when the number of FIFO entries in use plus the number of
  outstanding requests whose responses will be kept is less than `FETCH_DEPTH`. This uses
  registered state only; it does not look at whether ID is taking an instruction in the same
  cycle. The FIFO can therefore never overflow, and the instruction request has no
  combinational dependence on stall conditions or on any input.
- With `FETCH_DEPTH` = 3 and a one-cycle memory this sustains one instruction per cycle: in
  steady state one entry is in use and one request is outstanding. With two entries the same
  rule delivers only two instructions every three cycles. That is the reason for the third
  entry.
- When a request is transferred, `fetch_pc` advances by 4.
- When a response arrives it is written to the FIFO tail, unless the discard count is not
  zero, in which case it is dropped and the discard count decreases.
- The FIFO head is the IF/ID pipeline register. ID decodes the head entry. `head_pc` advances
  by 4 when ID passes the instruction to EX.
- **Redirect** (from EX or from WB, WB has priority): the FIFO is emptied, every outstanding
  request is marked for discard, `head_pc` and `fetch_pc` are set from the target, and the
  request for the target is presented in the same cycle. Exception: if a request was already
  being presented and has not been accepted, rule P2 forbids changing it; it stays until
  accepted (its response will be discarded) and the target request follows.
- Guarantee: after a redirect to address T, the next instruction ID sees is the one fetched
  from T, with PC T.

### 5.4 ID: decode

- Full decode of the FIFO head into a control bundle (section 3.1 lists what is legal).
- Immediate generation for the I, S, B, U and J formats.
- Register file read, two ports, combinational. If WB is writing the register being read in
  the same cycle, the read returns the value being written (write-through). `x0` reads 0.
- An instruction that arrives with its fetch error bit set becomes an exception carrier with
  cause 1. An illegal instruction becomes a carrier with cause 2, ECALL with cause 11, EBREAK
  with cause 3.
- If an interrupt is requested (`mstatus.MIE` and `mip & mie` not zero, from the committed CSR
  state), the instruction leaving ID becomes an interrupt carrier instead of whatever it
  decoded to. This takes priority over the instruction's own exceptions.
- A carrier of either kind keeps its PC and its valid bit and loses every action: no register
  write, no memory access, no branch, no mul/div, no CSR access. It only travels to WB.
- Load-use check (hazard H5 in section 5.10).

### 5.5 EX: execute

- **Operand selection.** `rs1` and `rs2` values come, in priority order, from the MEM stage
  result, the WB stage write data, or the value read in ID (section 5.9).
- **ALU.** Add, subtract, the three bitwise operations, set-less-than signed and unsigned, and
  a 32-bit barrel shifter. Operand A is `rs1`, the PC or 0; operand B is `rs2`, the immediate
  or 4.
- **Branch comparison.** Equality and signed/unsigned less-than on the forwarded operands.
- **Target adder.** A second adder computes `pc + imm` for branches and JAL and `rs1 + imm`
  for JALR. The ALU computes the link value `pc + 4` for JAL and JALR and the data address
  `rs1 + imm` for loads and stores.
- **Redirect.** A taken branch, JAL or JALR that is not a carrier and whose target is aligned
  redirects IF to the target. The redirect is raised once, in the first cycle the instruction
  spends in EX, even if EX then has to wait.
- **Alignment checks.** A control transfer with a misaligned target, or a load or store with a
  misaligned address, turns the instruction into an exception carrier (causes 0, 4, 6). The
  carrier's result field holds the value for `mtval`.
- **Mul/div.** Section 5.11. The instruction stays in EX until the unit signals done.
- **Data request.** A load or store that is not a carrier presents its request from EX when
  rule S1 allows (section 5.8). The instruction moves to MEM in the cycle the request is
  transferred.
- **Operand capture.** In any cycle in which a valid instruction stays in EX, the forwarded
  operand values are written back into the ID/EX operand registers (hazard H6).

### 5.6 MEM: memory response

- An instruction that made a data request waits here for the response.
- Load data: the addressed byte or halfword is selected from `dmem_rsp_rdata_i` according to
  the low address bits, then sign- or zero-extended. This happens before the MEM/WB register
  so the WB forwarding path starts at a flop.
- If the response has `dmem_rsp_err_i` set, the instruction becomes an exception carrier
  (cause 5 or 7) with the data address as its `mtval` value.
- Instructions that made no request pass through in one cycle.

### 5.7 WB: commit

One of the following, for a valid instruction:

| Instruction in WB | Action |
|---|---|
| Ordinary | Write `rd` if the instruction has one and `rd` is not `x0`. `minstret` + 1. |
| CSR instruction | `rd` gets the old CSR value (if `rd` is not `x0`); the CSR gets its new value (if the instruction writes); `minstret` + 1 unless the instruction wrote `minstret`; flush; restart at `pc + 4`. |
| MRET | `mstatus` update of section 3.3; `minstret` + 1; flush; restart at `mepc`. |
| FENCE.I | `minstret` + 1; flush; restart at `pc + 4`. |
| Exception carrier | Trap entry of section 3.3; no `minstret` increment; flush; restart at `mtvec`. |
| Interrupt carrier, interrupt still pending and enabled | Trap entry of section 3.4; flush; restart at `mtvec`. |
| Interrupt carrier, interrupt no longer pending and enabled | Nothing commits; flush; restart at the carrier's own PC. |

WB never stalls. An instruction spends exactly one cycle there.

### 5.8 Pipeline control

Notation: a stage is *valid* when it holds an instruction (carriers count), otherwise it holds
a bubble.

**Wait conditions**

| Name | True when |
|---|---|
| `mem_wait` | MEM holds an instruction whose data request has been transferred and `dmem_rsp_valid_i` is 0. |
| `ex_wait` | EX holds a mul/div instruction that is not done, or EX holds a load or store (not a carrier) whose request is not transferred in this cycle. |
| `id_wait` | Load-use hazard: EX holds a load with destination `rd` (not `x0`), and the instruction in ID reads `rd` as `rs1` or `rs2`. |

**Advance rules** (stalls are rigid: a stage that cannot advance holds everything behind it)

| Transfer | Happens when | Otherwise |
|---|---|---|
| MEM to WB | not `mem_wait` | WB receives a bubble |
| EX to MEM | not `mem_wait` and not `ex_wait` | if MEM advanced, MEM receives a bubble |
| ID to EX | not `mem_wait`, not `ex_wait`, not `id_wait` | if EX advanced, EX receives a bubble |
| FIFO head to ID | same condition as ID to EX | ID keeps its instruction |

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

| Flush | Raised by | Squashes | Restart | Lost cycles |
|---|---|---|---|---|
| Redirect | EX: taken branch, JAL, JALR | FIFO (including the instruction in ID), in-flight fetches | target | 2 |
| Commit flush | WB: any flush-class instruction | FIFO, in-flight fetches, EX, MEM | from WB (section 5.2) | 4 |

- A commit flush overrides waits. It can never find an instruction in MEM that is waiting for
  a data response, because rule S1 would not have let that instruction make its request.
- A commit flush has priority over a redirect in the same cycle.
- A commit flush aborts a mul/div operation in progress.

### 5.9 Forwarding

For each of the two operands of the instruction in EX, first match wins:

1. `rs` is `x0`: the value is 0.
2. MEM holds a valid instruction that writes `rs`, is not a load, is not a CSR instruction and
   is not a carrier: take the MEM result (ALU result, mul/div result or link value).
3. WB holds a valid instruction that writes `rs` and is not a carrier: take the WB write data
   (which may be load data).
4. Otherwise: the value in the ID/EX operand register (read in ID, possibly through the
   write-through path, possibly captured during a wait).

Store data is an operand like any other and uses the same muxes; it is needed in EX because
that is where the request is made.

Case 2 excludes loads. The load-use stall and the rigid stall rule guarantee that the
instruction in EX never needs the result of a load that is still in MEM; this is asserted in
the RTL and checked formally. Case 2 also excludes CSR instructions, whose `rd` value does not
exist until WB. An instruction that follows a CSR instruction and reads its `rd` computes with
a stale value, is squashed by the CSR instruction's commit flush, and is refetched.

### 5.10 Hazard table

| # | Situation | Resolution | Cost in cycles |
|---|---|---|---|
| H1 | EX needs a register written by the instruction in MEM (not a load) | Forward the MEM result | 0 |
| H2 | EX needs a register written by the instruction in WB | Forward the WB write data | 0 |
| H3 | Both MEM and WB write the register EX needs | MEM wins (it is the younger producer) | 0 |
| H4 | ID reads a register that WB writes in the same cycle | Write-through in the register file read | 0 |
| H5 | ID needs a register written by a load that is in EX | `id_wait`: hold ID, bubble into EX; the value is then forwarded from WB | 1 |
| H6 | An instruction waits in EX while the producers of its operands leave MEM and WB | Operand capture: forwarded values are written back into ID/EX every waiting cycle | 0 |
| H7 | Taken branch, JAL or JALR in EX | Redirect: squash ID and in-flight fetches | 2 |
| H8 | Mul/div in EX | `ex_wait` until done | section 5.11 |
| H9 | Data request not accepted (`dmem_req_ready_i` = 0) | `ex_wait` | wait states |
| H10 | Data response not yet received | `mem_wait`: MEM, EX and ID hold | wait states |
| H11 | Load or store in EX directly behind another memory instruction | Request presented in the cycle the older response arrives | 0 |
| H12 | Load or store in EX behind a flush-class instruction, or behind an access that is faulting in this cycle | Rule S1: request suppressed; the instruction is squashed by the commit flush | none (it is discarded) |
| H13 | CSR instruction, MRET or FENCE.I | Commit flush | 4 |
| H14 | Exception or interrupt | Commit flush to `mtvec` | 4 |
| H15 | Instruction reads `rd` of a CSR instruction ahead of it | Not forwarded; squashed and refetched by H13 | included in H13 |
| H16 | CSR read after CSR write, or interrupt enable changed by an instruction still in the pipeline | Cannot occur: CSR state changes only in WB and the change flushes everything younger | 0 |
| H17 | Load from an address written by a store just ahead | None needed: accesses reach the bus one at a time, in program order | 0 |
| H18 | `x0` as source or destination | Never forwarded, never written, always reads 0 | 0 |
| H19 | Branch in EX behind an instruction that later flushes | Redirect happens speculatively; the commit flush overrides it | 0 |
| H20 | Redirect while a fetch request is presented but not accepted | Old request is completed and its response discarded, then the target is requested | wait states |

### 5.11 Multiply/divide unit

One unit, in EX, shared registers, started when a mul/div instruction that is not a carrier
enters EX. Operands are latched in the first cycle. The instruction leaves EX at the end of
the unit's last cycle; the result of that cycle goes straight into the EX/MEM result field
and is forwarded from there like an ALU result.

**Multiply.** Shift-and-add, `MUL_STEP` bits of the multiplier per cycle, least significant
first. The multiplicand is extended to 33 bits (sign-extended for MULH and MULHSU, zero-
extended for MULHU; for MUL it does not matter). Each cycle adds `multiplicand * digit` to the
high part of the product register and shifts the whole register right by `MUL_STEP` bits
(arithmetic shift). Every digit is unsigned except the last one, which is taken as a signed
two's-complement digit when the multiplier is signed (MULH). After `32 / MUL_STEP` iterations
the register holds the 64-bit product; MUL returns the low half, the others the high half.

**Divide.** Restoring division on magnitudes, one quotient bit per cycle. After the latch
cycle, a preparation cycle takes absolute values for DIV and REM; 32 iterations follow; a
final cycle fixes the signs and delivers the result. The quotient is negated when the operand
signs differ and the divisor is not zero. The remainder takes the sign of the dividend. With
these two rules the division-by-zero and overflow results of section 3.1 come out of the
datapath without special cases.

**Latency** (cycles the instruction occupies EX; the numbers are confirmed when milestone M2
is done and any change from this table is recorded in section 16):

| Operation | Cycles in EX | FULL (`MUL_STEP` = 8) |
|---|---|---|
| MUL, MULH, MULHSU, MULHU | 1 + `32 / MUL_STEP` | 5 |
| DIV, DIVU, REM, REMU | 1 + 1 + 32 + 1 | 35 |

Latency does not depend on operand values. There is no early termination. This keeps the unit
simple to verify and free of data-dependent timing; the cost is that dividing small numbers is
as slow as dividing large ones.

`MUL_STEP` trades cycles against logic depth and area: each doubling halves the iteration
count and roughly doubles the number of partial products added per cycle. It matters for the
benchmark. Published figures for a comparable core imply that CoreMark executes several
thousand multiplies per iteration (to be counted on the reference model in M5), so four lost
cycles per multiply cost on the order of 8% of the score and nine would cost about twice
that. The value 8 is a starting point. It is swept in the physical-design milestone, where
the multiplier step may turn out to set the clock period, and the final choice is the one
that maximises CoreMark per second at signoff, not CoreMark/MHz alone.

For riscv-formal runs with `RISCV_FORMAL_ALTOPS` defined, the unit returns the framework's
substitute function of the operands instead of the real product or quotient, with unchanged
timing. Section 8.4 says what that does and does not prove.

### 5.12 CSR unit, traps and interrupts

All CSR state lives in `rvp_csr`. It is read and written only by the instruction in WB.

**Interrupt sequencing.** An interrupt needs an instruction boundary and a PC for `mepc`. The
core obtains both by converting one real instruction into an interrupt carrier:

1. `irq_req` = `mstatus.MIE` and (`mip & mie` is not zero). All three terms are registers.
2. While `irq_req` is 1, each instruction that leaves ID does so as an interrupt carrier. It
   has had no effect on anything yet, and as a carrier it will have none.
3. The first carrier to reach WB is checked again. If `irq_req` is still 1, the trap is taken
   with the highest-priority cause pending and enabled at that moment. If it is 0, the carrier
   is not a trap: fetch restarts at the carrier's own PC and the instruction executes normally
   on its second pass.
4. Either way the commit flush discards the younger carriers.

Why the second check is enough to make the decision exact: between the cycle a carrier was
marked and the cycle it reaches WB, `mstatus` and `mie` cannot have changed, because any
instruction that changes them is flush class and would have squashed the carrier. Only `mip`
can change, since it follows inputs. So the check in WB sees the committed interrupt-enable
state that program order requires, and the guarantee in section 3.4 follows.

If ID holds no instruction (for example while a slow fetch is in progress), no carrier is
created until one arrives.

**Trap vector.** Direct mode: the handler address is `{mtvec.BASE, 2'b00}` for every cause.

### 5.13 Timer block

`rvp_timer` is a bus slave on the data side inside the top-level wrapper. It provides the
machine timer and the software interrupt at the addresses of the conventional CLINT layout:

| Offset from `TIMER_BASE` (default `0x0200_0000`) | Register | Access |
|---|---|---|
| `0x0000` | `msip`: bit 0 drives `irq_soft_i` | RW |
| `0x4000`, `0x4004` | `mtimecmp` low and high words | RW |
| `0xBFF8`, `0xBFFC` | `mtime` low and high words | RW |

- `mtime` increases by 1 every clock cycle. `irq_timer_i` is the registered value of
  `mtime >= mtimecmp` (unsigned, 64 bits). `mtimecmp` resets to all ones, so no interrupt is
  pending out of reset.
- The wrapper decodes `dmem_req_addr_o[31:16]`. Requests in the timer's 64 KiB region go to
  the timer and never appear on the macro's data pins. Any other offset in the region returns
  an error response. Everything else goes to the external data interface unchanged.
- The timer responds in the cycle after the request, like a one-cycle RAM. Writes use the byte
  strobes. Reads return the whole word.

### 5.14 Cycle costs

These follow from the sections above and are the figures the verification environment checks
with directed tests.

| Event | Cycles lost |
|---|---|
| Taken branch, JAL, JALR | 2 |
| Load followed directly by a consumer of its result | 1 |
| Multiply (`MUL_STEP` = 8) | 4 (5 in EX instead of 1) |
| Divide or remainder | 34 |
| CSR instruction, MRET, FENCE.I | 4 |
| Trap entry | 4 |
| Everything else with a one-cycle memory | 0 |

So, with a one-cycle memory:

`CPI = 1 + 2 * f_taken + 1 * f_loaduse + 4 * f_mul + 34 * f_div + 4 * f_flush`

where each `f` is the fraction of executed instructions of that kind. For compiled integer
code, typical values (about 12% taken control transfers, 5% load-use pairs) put the CPI
between 1.3 and 1.5 before multiplies and divides are counted. That is an estimate from the
formula. The measured figure comes from the benchmark runs in milestone M5 and replaces this
sentence.

## 6. Reset and unknown values

- The reset state is: all pipeline valid bits 0, fetch FIFO empty with no outstanding
  requests, mul/div idle, all CSRs at their reset values, `fetch_pc` and `head_pc` equal to
  `RESET_PC`.
- **Every flop outside the register file has an asynchronous reset**, including pipeline
  payloads and operand registers that a valid bit already qualifies. Reasons:
  1. The two target cell libraries differ. sky130 has a plain flop that is about 20% smaller
     than its reset flop. The IHP library used by the open Tiny Tapeout shuttle has only
     flops with a reset pin, so there an unreset register saves nothing and costs a tie cell
     per flop. Resetting everything is free on IHP and costs about 1% of the area on sky130.
  2. An asynchronous reset uses the flop's own pin. A synchronous reset would put a gate in
     front of every D input, and on IHP it would need the tie cell as well.
  3. Gate-level simulation starts from a fully known state, apart from the register file.
- **The register file is the one exception, controlled by `RF_RESET`.** It is the largest
  block of flops (992 in FULL), so on sky130 leaving it unreset is worth having. On IHP it is
  reset, for reason 1. Both settings are measured in the physical-design milestones and the
  table in section 2 is updated if the numbers disagree with this reasoning.
- With `RF_RESET` = 0 the register file holds unknown values until written. The only way an
  unknown value can reach a control decision is a program that reads a register before
  writing it. Checks:
  1. RTL simulation under Verilator with the register file initialised to random values,
     different on every seed, with the lockstep comparison on (the reference model is given
     the same initial values).
  2. Gate-level simulation of the final netlist from reset, with an assertion that no `X`
     appears on any interface output while its valid is 1. The startup code clears all
     registers first.
- Reset release is timed: the wrapper's synchroniser launches the release from a flop, so the
  static timing analysis checks recovery and removal on every reset pin like any other path.

## 7. Modules and coding rules

| File | Module | Contents |
|---|---|---|
| `rtl/rvp_pkg.sv` | package | Opcodes, CSR addresses, cause codes, control-bundle types |
| `rtl/rvp_core.sv` | `rvp_core` | The pipeline: stage registers, forwarding, stall and flush control, RVFI |
| `rtl/rvp_fetch.sv` | `rvp_fetch` | IF: request generation, fetch FIFO, redirect handling |
| `rtl/rvp_decode.sv` | `rvp_decode` | Instruction decoder and immediate generator (combinational) |
| `rtl/rvp_regfile.sv` | `rvp_regfile` | 31 or 15 registers, two read ports with write-through, one write port |
| `rtl/rvp_alu.sv` | `rvp_alu` | ALU and barrel shifter (combinational) |
| `rtl/rvp_muldiv.sv` | `rvp_muldiv` | Multiply/divide unit |
| `rtl/rvp_csr.sv` | `rvp_csr` | CSR registers, trap entry and return, interrupt request |
| `rtl/rvp_timer.sv` | `rvp_timer` | `mtime`, `mtimecmp`, `msip` as a data-bus slave |
| `rtl/rvp_rst_sync.sv` | `rvp_rst_sync` | Two-flop reset synchroniser |
| `rtl/rvp_full_top.sv` | `rvp_full_top` | FULL macro: core, timer, address decode, synchronisers |
| `rtl/tiny/*.sv` | `tt_um_...` and helpers | TINY: Tiny Tapeout wrapper, serial-memory bridge, GPIO (section 10) |

Coding rules:

1. One language subset for every tool. The RTL must be accepted unchanged by Verilator 5.054
   (simulation and `--lint-only -Wall` with no warnings waived in bulk), by Icarus Verilog 13.0
   with `-g2012` (gate-level and four-state runs), and by the built-in Yosys front end
   (`read_verilog -sv`), which is what both riscv-formal and the default LibreLane synthesis
   step use. That means: `logic`, `always_ff`, `always_comb`, packages, `typedef enum`, packed
   structs, `unique case`, functions. It excludes interfaces, assignment patterns (`'{...}`),
   `inside`, type parameters, unpacked-array assignment and SystemVerilog assertions with
   sequences. A small file that exercises every allowed construct is run through all three
   tools at the start of milestone M1, before real RTL is written; whatever one tool rejects
   comes off the list.
2. No latches, no clock gating cells, no negative-edge flops, no `initial` blocks in
   synthesised code, no tristates.
3. Sequential logic only in `always_ff` with the reset style of section 6. Combinational logic
   in `always_comb` or `assign`, with defaults assigned first so no path can infer a latch.
4. Assertions and coverage live in separate files bound from the testbench or formal wrapper,
   or inside `` `ifdef `` blocks that synthesis never defines. The synthesised design contains
   none.
5. Every module has a header comment saying which section of this document it implements.

## 8. Verification plan

Each layer below catches a different class of bug. The matrix in 8.7 shows which property is
covered by which layer. Detailed test lists live in `docs/verification.md`, written during M1.

### 8.1 Simulation environment

- Simulator: Verilator 5.054, C++ testbench in `tb/`. Icarus Verilog 13.0 for gate-level runs.
- Memory models that obey section 4.2 with three timing modes: zero-wait (ready always 1,
  response next cycle); random (ready and response delay drawn per access from a seeded
  generator); and slow (long fixed delays, for timeout and liveness testing). Address ranges
  can be configured to return error responses.
- The RVFI port is the observation point. A monitor records every retirement.
- **Lockstep comparison with Spike.** Spike is linked into the testbench as a library. For
  every `rvfi_valid` pulse the reference model executes one instruction, and the testbench
  compares PC, instruction word, destination register and value, memory address, data and
  byte mask, and trap status. A mismatch stops the simulation in that cycle and prints both
  sides. Interrupts are not predicted by the reference: when the DUT takes one, the testbench
  gives the reference the same pending bits at the same instruction boundary, so both take
  the same trap (the method the lowRISC Ibex co-simulation environment uses). Values that
  legitimately differ between a cycle-accurate core and an instruction-accurate model
  (`mcycle`, and reads of the memory-mapped `mtime`) are copied from the DUT into the
  reference and counted; every other difference is a failure.
- Programs end by writing to a `tohost` address; a watchdog ends a hung simulation as a
  failure.

### 8.2 Test layers

| Layer | What | Purpose |
|---|---|---|
| Unit | ALU, mul/div (every operation, all operand pairs at 8 bits, corner values and random vectors at 32 bits against a C model), fetch unit under random protocol stimulus, decoder against a table | Find datapath bugs where they are cheap to debug |
| Directed | Hand-written assembly, self-checking and run in lockstep: one test per hazard-table row (H1 to H20), per exception cause, per interrupt source with the arrival time swept over every cycle of a fixed instruction sequence, CSR access rules, the cycle costs of section 5.14 measured with `mcycle` | Each rule in sections 3 to 5 has a test that fails if the rule is broken |
| Architecture tests | The official `riscv-arch-test` suites (details below the table) | Conformance to the ISA as RISC-V International tests it |
| riscv-tests | The `rv32ui`, `rv32um`, `rv32mi` assembly tests from `riscv-software-src/riscv-tests` | Cheap second opinion, widely recognised |
| Random | Constrained-random programs from a generator in this repository (section 8.3), in lockstep, each program under several memory timing seeds | Find the interactions nobody wrote a directed test for |
| Formal | Section 8.4 | Exhaustive over inputs within a bound |
| Gate level | Final netlist with the PDK cell models: smoke tests, a subset of directed and architecture tests, a shortened CoreMark | Synthesis and place-and-route preserved function; reset really initialises the design |

Every test list runs in both the zero-wait and the random memory mode. Both configurations run
in every regression from M1 on; TINY is not left for the end.

**Architecture tests in detail.** The maintained framework is ACT4 (the `act4` branch of
`riscv-arch-test`; RISCOF and the ACT3 flow are deprecated). ACT4 builds self-checking ELF
files: it runs each test on the Sail reference model, configured to describe this core, and
compiles the expected results into the test. The testbench only has to run each ELF and
report pass or fail.

- FULL: the I, M, Zmmul, Zicsr and Zifencei suites and the machine-mode privileged groups
  (`Sm`, `Exceptions_Sm`, `Interrupts_Sm`), with the privileged specification version declared
  as 1.12.
- The configuration given to the framework (a UDB YAML file and a Sail JSON file) states what
  section 3 states: misaligned accesses trap, `mtval` holds the address or the instruction
  bits, `mtvec` is direct only, no PMP, no user mode, counters as implemented. Each parameter
  is traceable to a line of this document. A feature is never declared absent to avoid a
  failing test.
- TINY: ACT4 contains RV32E tests but cannot yet be configured for an E base (its
  configuration database has no E). If that is still so at M3, TINY runs the RV32E suite of
  the frozen ACT3 branch, with reference signatures from the same Sail version, and the
  write-up says that this is the deprecated suite. The privileged tests use only `x0` to
  `x15` and are run on TINY through the FULL-style flow where the framework permits.
- Results are reported with the suite commit, the Sail version, the groups selected and the
  number of tests in each. Passing is not a certification and is not described as one.

### 8.3 Constrained-random programs

The generator is a Python program in this repository, using only the standard library. Of the
existing open generators, riscv-dv is the serious one; its SystemVerilog generator has built
under Verilator only since October 2026, needs a development Verilator commit, has no RV32E
target and no ready RV32IM machine-mode target. A generator written here covers both
configurations and every constraint in it can be explained. Its weakness is that it shares
my blind spots, so riscv-dv stays on the list as an optional second source of stimulus for
FULL, to be decided after M1. "Constrained" means:

- Programs always terminate: branches go forward only, except inside loops with a counted
  bound that the generator inserts itself.
- Loads and stores address a data region that exists; a configurable fraction deliberately
  uses misaligned or unmapped addresses, with a trap handler that records the trap and resumes.
- Instruction mix is weighted, with the weights of the hazard-prone patterns raised: a load
  followed by a use at distance 1, 2 and 3; back-to-back memory instructions; branches whose
  operands come from the instruction just before; mul/div followed by a dependent instruction;
  CSR instructions next to anything; illegal instructions; ECALL and EBREAK.
- Interrupt stimulus comes from the testbench at random cycles, with handlers that return.
- Register reservation keeps the stack pointer and the handler's scratch registers intact.
- For TINY the generator restricts itself to `x0` to `x15` and separately tests that the upper
  registers trap.

Regression size is set in M5 from measured simulation speed so that the full random regression
finishes in under an hour on this machine. The seeds are fixed in the repository so the run is
reproducible; a separate nightly-style target uses fresh seeds and logs any seed that fails.

### 8.4 Formal verification

Tools: SBY 0.72 with Yosys and the Boolector, Bitwuzla and Yices solvers from a pinned OSS CAD
Suite build; riscv-formal at a pinned commit.

**What riscv-formal checks and what a pass means.** Every riscv-formal check is a bounded model
check. For a depth entry N, the assertion is evaluated at exactly cycle N after a one-cycle
reset, for every sequence of inputs the wrapper allows. A pass means no counterexample exists
at that cycle. It says nothing about states that take more than N cycles to reach. Results are
reported as "no counterexample at depth N", with N stated per check. The word "proven" is
reserved for properties that pass in SBY's `prove` mode (k-induction), and then k is stated.

Planned riscv-formal configuration for FULL (`isa rv32im`, one retirement channel):

| Check | Establishes (within its depth) |
|---|---|
| `insn_*` (45 checks) | Each RV32IM instruction, when it retires, has the register, PC and memory effects of the ISA model |
| `reg` | A register read returns the last value written to that register |
| `pc_fwd`, `pc_bwd` | Each instruction's PC is the next-PC of the previous one, except across a trap entry |
| `causal` | No instruction reads a register before an earlier instruction's write to it has happened |
| `unique` | No instruction retires twice |
| `liveness`, `hang` | Under bounded fairness on the two memory interfaces, the next instruction retires within the bound |
| `ill` | The all-zero instruction word traps and changes nothing |
| `bus_imem`, `bus_dmem` and their fault variants | What RVFI reports about fetched instructions and memory data is what was on the bus; an error response leads to a trap |
| `csrw`, `csrc_*` | CSR instruction semantics, for the CSRs whose every bit is writable (`mscratch`, `mtval`, the counters) |
| `cover` | Used to find the depths: the earliest cycle at which N instructions can have retired |

How the depths are chosen: a cover run finds the first cycle at which the checked event can
happen; the depth is that plus enough cycles for the pipeline to be full of arbitrary
instructions and for each interface to insert wait states. The numbers, the cover results
behind them, the solver and the run time of each check are recorded in `docs/formal.md` in M4.

Known limits of riscv-formal that this project has to cover another way:

1. **Multiply and divide arithmetic.** The M checks run with `RISCV_FORMAL_ALTOPS`: the core
   and the model both replace the product or quotient with a cheap function of the operands,
   because SAT solvers cannot handle 32-bit multiplication. The checks then establish that the
   unit takes the right operands, delivers its result to the right register and stalls the
   pipeline correctly. They do not establish that the arithmetic is right. That is covered by:
   a complete equivalence check of `rvp_muldiv` against the `*`, `/` and `%` operators at a
   reduced operand width (the same parameterised RTL, 8-bit operands, every operation); and at
   32 bits by corner-value and random-vector simulation against a C model, plus the lockstep
   runs. The 32-bit datapath is therefore tested, not proven, and the write-up says so.
2. **CSRs with read-only or WARL bits** (`mstatus`, `mie`, `mtvec`, `mepc`, `misa`, `mcause`).
   The framework's `csrw` check assumes every bit is writable. These get project-owned checks
   with a per-CSR mask.
3. **Trap and interrupt behaviour.** riscv-formal checks that a displaced instruction does not
   retire and that the PC chain is consistent. It does not check `mepc`, `mcause`, `mtval`,
   `mstatus` or the vector. Project-owned properties cover: the CSR state after every trap
   entry; MRET; the interrupt guarantee of section 3.4; and bounded interrupt latency under
   fairness.
4. **Instructions outside the model** (FENCE, FENCE.I, ECALL, EBREAK, MRET, WFI). A
   completeness check asserts that nothing outside the supported instruction list retires
   without a trap, and separate properties give these six their specified effect.
5. **RV32E.** riscv-formal has no RV32E model. TINY is checked with the RV32I models under the
   assumption that the checked instruction names only `x0` to `x15`, plus a property that any
   instruction naming `x16` to `x31` traps.

Project-owned properties (SBY, in `formal/props/`), each attempted first in `prove` mode and
reported as bounded if induction does not close:

- Interface protocol: rules P2, P4, P6 and P8 of section 4.2 as seen from the core; at most one
  data request outstanding; the fetch FIFO never overflows.
- Rule S1: no data request is presented while an older instruction in MEM or WB is flush
  class.
- A commit flush never coincides with an instruction in MEM that is waiting for a response.
- The forwarding invariant of section 5.9.
- `x0` is never written. At most one commit per cycle.

### 8.5 Coverage

- Code coverage from Verilator: line, branch, toggle and expression, merged over the whole
  regression, per configuration.
- Functional coverage, sampled on RVFI and on pipeline control signals by a coverage module
  that is not part of the synthesised design:
  - every instruction, crossed with the forwarding source of each operand (none, MEM, WB,
    write-through);
  - every hazard-table row;
  - every exception cause; every interrupt source, crossed with the class of instruction it
    displaced and with what EX and MEM were doing (waiting or not);
  - each wait condition alone and every pair together;
  - redirect and commit flush in the same cycle;
  - back-to-back memory accesses for all four load/store orders, with and without an error on
    the first;
  - each CSR read and written; each illegal CSR access kind.
- Every hole in the final report is listed in `docs/coverage.md` with one of three
  explanations: unreachable (with the formal run or structural argument that shows it),
  reachable but not worth a test (with the reason), or a test was added and the hole closed.
  A bounded cover run that fails to hit a point is not accepted as proof of unreachability.

### 8.6 Bug log and review

- Every real bug found after a block first passes its own tests is logged in `docs/bugs.md`:
  symptom, root cause, fix, and the test that now catches it. If no existing test would have
  caught it, a test is added first and shown failing.
- A failing test is never weakened, skipped or deleted, and no violation is waived, to obtain
  a pass. If something cannot be fixed it is reported to you with the evidence.
- After M1, M2 and M3 the RTL is reviewed by independent reviewers who are given this document
  and the RTL, not the testbench or my reasoning. Their findings are triaged; confirmed ones
  are fixed and logged.

### 8.7 Coverage of properties by layer

| Property | Directed | Arch tests | Random lockstep | riscv-formal (bounded) | Project formal |
|---|---|---|---|---|---|
| Instruction semantics, base ISA | yes | yes | yes | `insn_*` | |
| Multiply/divide arithmetic | yes | yes | yes | no (ALTOPS) | equivalence at 8 bits |
| Forwarding and stalls | yes | | yes | `reg`, `causal` | forwarding invariant |
| PC sequencing, flushes | yes | | yes | `pc_fwd`, `unique` | |
| Exceptions: cause, `mepc`, `mtval` | yes | yes | yes | `ill`, bus fault checks | trap-entry properties |
| Interrupts | yes | | yes | squash consistency only | guarantee and bounded latency |
| CSR access rules | yes | yes | yes | `csrw` for plain CSRs | masked CSR checks |
| Memory protocol | | | yes (random timing) | `bus_*` | P2, P4, P6, P8, S1 |
| No hang | watchdog | watchdog | watchdog | `liveness`, `hang` | |
| Netlist equals RTL in function | gate-level simulation of a subset of all of the above | | | | |

## 9. Physical design plan

### 9.1 FULL

| Item | Choice |
|---|---|
| PDK and library | sky130A, `sky130_fd_sc_hd` |
| Flow | LibreLane 3.1.1, `Classic` flow, tools as pinned by that release |
| Design | `rvp_full_top`, FULL parameters, no RVFI |
| Clock | `clk_i`, single domain |
| Signoff corners | The nine the PDK configuration defines: `tt_025C_1v80`, `ss_100C_1v60`, `ff_n40C_1v95`, each with nominal, minimum and maximum interconnect |

Why sky130: it is the flow's default PDK with the widest test coverage, and its default
configuration already is the signoff target of this project: nine corners, setup and hold
enforced at all of them, three extraction corners, two independent DRC engines, an XOR between
their outputs, and LVS.

**Definition of signoff clean.** A run counts as clean only if all of these hold in its final
metrics, and the results script fails otherwise:

- Magic DRC errors 0, KLayout DRC errors 0, Magic-versus-KLayout XOR differences 0.
- LVS errors 0. Illegal overlaps 0. Disconnected pins 0. Detailed-routing DRC errors 0.
- Antenna violations 0 (the OpenROAD check on the routed design). The flow itself only reports
  these, so the script checks the metric.
- Setup and hold: worst slack not negative at each of the nine corners.
- Maximum slew and maximum capacitance violations 0 at each corner. The flow treats these as
  warnings by default; the configuration turns them into errors.
- No lint errors. Lint warnings are listed and each one is either fixed or explained.

No `ERROR_ON_*` switch is turned off and no check is waived. If a violation cannot be closed
by design or flow changes, the run is reported as not clean, with the violation. One thing
this flow does not check for a standalone macro is metal density; the write-up will say so
and will not claim it.

**Constraints.** A hand-written SDC used for both implementation and signoff. Inputs and
outputs are budgeted at 20% of the clock period each as external delay, on a virtual clock,
which is the flow's default budget and a reasonable assumption for a memory with registered
outputs next to the macro. The single input-to-output path (section 4.6) is constrained by
both budgets. Because the memory request outputs come from EX-stage logic (sections 4.4 and
5.5), the worst path may be a port path whose slack depends on that budget. So two numbers
are always reported side by side: the register-to-register limit, which is a property of the
core, and the worst port path under the stated budget.

**Macro style.** Pins on fixed sides (instruction interface on one side, data interface on the
opposite one, clock, reset and interrupt on a third) from a pin-order file. Routing and power
straps stay below the top metal layer so that a parent design can route power over the macro.

**Sweep.** In stages, one run at a time until memory use on this machine is known:

1. Synthesis strategies compared with the flow's synthesis-exploration mode (minutes).
2. Clock period swept at one utilisation, from relaxed to failing, to find where timing
   closes.
3. Utilisation swept at the closing period and the next tighter one, placement density
   following utilisation, to show the trade between area, timing and routability.
4. A noise cluster at the chosen operating point (below).

For every run `results/full/` gets the resolved configuration, the metrics file and one row
in a table: clock period, utilisation, die and core area, cell count, cell area, worst setup
and hold slack per corner, Fmax, power, violation counts, run time and peak memory. A row
that comes from a run stopped before DRC and LVS is labelled "post-route timing only".

**Fmax** is quoted only from a clean run, from static timing on the routed design with
extracted parasitics, at the slowest of the nine corners:
`Fmax = 1 / (clock period - worst setup slack)`. The flow's own `timing__clock__fmax` metric is
recorded next to it as a cross-check, and the headline figure is confirmed by a run that
closes at that period. Typical-corner and pre-route numbers are labelled as such wherever
they appear and never called Fmax.

Expectation, from other people's results and not a promise: published open-flow numbers for
small RV32 cores on this library are almost all typical-corner, around 80 to 125 MHz, and the
slow corner is about half as fast. A signoff Fmax of roughly 35 to 60 MHz would be in line
with them. A result far above that should be treated as a constraint or reporting error until
shown otherwise.

**Noise.** Place and route is deterministic for identical inputs, but any RTL edit renames
nets and reorders logic, and a recent study of open flows measured changes of several percent
in achieved period from such equivalent inputs. A before/after comparison from single runs
therefore proves little. Each comparison uses a cluster of five runs on each side (the target
period and four small perturbations of it, everything else equal) and reports the median and
the range. An improvement is claimed only when the two ranges do not overlap and the timing
report shows a structural reason: a different worst path with fewer logic levels. The best
of several runs is never quoted as the result. Five runs per side is a compromise for a
laptop and is stated as one.

**Power.** Two numbers, both labelled: the flow's vectorless estimate per corner, and an
activity-based estimate at the typical corner using switching activity recorded from a
gate-level simulation of CoreMark on the final netlist.

**Critical-path-driven RTL changes.** At least three. For each: the baseline cluster; the
worst path from the slowest-corner report, traced to RTL signals; the change and what it
costs in cycles; the rerun cluster at the same settings; and a before/after row (Fmax median
and range, area, cell count, power, CoreMark/MHz) in `results/full/improvements.md`. Any change that alters section 4 or 5 is
recorded in section 16 first. Likely candidates, to be confirmed by the reports and not
decided in advance: the branch decision to fetch-address path, the forwarding mux to adder to
data-address path, the multiplier step, and the input-to-output path of section 4.6.

**Gate-level simulation.** The final netlist with the sky130 cell models in functional,
unit-delay mode under Icarus Verilog 13.0, reusing the RTL testbench at the macro pins. This
checks function and reset behaviour; timing is signed off by the nine-corner static analysis,
not by simulation. An SDF-annotated run may be added and would be described as
delay-annotated without timing checks, because the free simulators do not perform setup and
hold checks from SDF.

### 9.2 TINY

TINY follows the Tiny Tapeout project template for the shuttle you choose (section 10): fixed
die from the tile template, pins and power straps as the template dictates, routing limited to
the layers the shuttle allows. Tiny Tapeout's own flow does not enforce slow-corner setup or
zero antenna violations and switches off the KLayout DRC step to save time. For this project
the local runs keep those checks on and the same "signoff clean" script is applied, against
the corner set the PDK configuration provides. For the IHP process that is three corners with
one extraction corner, and the PDK is labelled a preview by IHP; the write-up will state the
corner set as it is and will not call it more.

## 10. TINY configuration (provisional)

This section is a proposal. It becomes normative after you have seen the shuttle report and
chosen a tile budget.

### 10.1 Shuttle facts (read on 2026-12-25)

| Item | Value |
|---|---|
| Open shuttle | TTIHP27a, the only one open |
| Process | IHP SG13CMOS5L, 130 nm, 1.2 V core, 3.3 V I/O; routing on Metal1 to Metal4 |
| Deadline | 2027-03-08 20:00 UTC |
| Tile | 202.08 x 154.98 um; blocks of 1x1, 1x2, 2x2, 3x2, 4x2, 6x2, 8x2, 3x4, 4x4, 5x4 |
| Pins | `clk`, `rst_n`, 8 inputs, 8 outputs, 8 bidirectional |
| Price | EUR 80 per tile; a chip on a demo board is EUR 300 extra (EUR 100 for one subsidised board per individual), EUR 15 shipping |
| Flow | LibreLane 3.1.0 through the Tiny Tapeout GitHub action |
| Next shuttles | GF180 in April 2027, sky130 in May 2027 (estimates, not open yet) |

### 10.2 Proposed system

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

- The same `rvp_core` with `RV32E` = 1 and `EXT_M` = 0.
- Code executes in place from the flash on the Tiny Tapeout QSPI Pmod; data lives in one of
  the Pmod's two RAMs. The pin assignment on `uio[7:0]` is the Pmod's. All eight pins are
  released while `rst_n` is low so the demo board can program the flash.
- One serial port is shared between fetch and data. The bridge accepts a request on either
  core interface, runs the QSPI transaction, and returns the response. Data requests have
  priority. Sequential fetches continue the open flash read instead of sending a new address.
- GPIO: eight outputs, eight inputs, memory mapped. A UART can be bit-banged on them in
  software; a hardware UART transmitter is an option if area allows.
- Timer as in section 5.13, with narrower counters if the area needs it.

An honest note on the architecture: behind a serial memory, a fetch takes tens of clock
cycles, so the five-stage pipeline is idle most of the time and gains nothing over a
multicycle core. TINY exists to show that one codebase can be configured, verified and
physically implemented for a second, very different target. It is not the architecture one
would choose for Tiny Tapeout alone, and the write-up will say so.

### 10.3 Size estimate

These are estimates from other people's measured results, not measurements of this design.

- Flops: about 1,250 (register file 480, pipeline registers about 330, fetch about 165, CSRs
  about 140, timer about 66, bridge and GPIO about 70).
- On the IHP library a flop is 49 um^2 and a two-input NAND 7.3 um^2. Scaling the closest
  published design (a five-stage RV32I core with a QSPI bridge on a sky130 shuttle, which
  needed 6x2 tiles there) gives roughly 150,000 to 190,000 um^2 of standard cells after
  synthesis for TINY on IHP.
- A 6x2 block has 393,000 um^2 of core area (about 45% utilisation after synthesis, EUR 960).
  A 4x2 block has 260,000 um^2 (about 65 to 70% after synthesis, before buffers and clock
  tree, EUR 640). With only four routing layers, 4x2 is a stretch and 6x2 is the safe plan.
- Trying a tile size costs nothing: the harden either closes or it does not. The first TINY
  place-and-route result replaces this section's estimates with a measurement.

### 10.4 Decisions needed from you

1. Whether TINY should target TTIHP27a (which fixes the PDK and puts a date of 2027-03-08 on
   the TINY milestone), or a later shuttle on another PDK, or no particular shuttle.
2. The tile budget to design for (6x2 planned, 4x2 as a stretch goal, or a hard limit).
3. Whether TINY should carry a multiplier (not proposed), 64-bit counters (not proposed) and a
   hardware UART (optional).

## 11. Benchmarks

- CoreMark (v1.02) and Dhrystone 2.1 run on the FULL RTL in Verilator with the zero-wait
  memory model. The sources are fetched by the setup script (CoreMark at a pinned commit and
  checked against its own checksum file; Dhrystone from the original netlib archive, checked
  by hash) and are not copied into this repository. Only the port files live here. The
  benchmark files are not modified; a score may be called CoreMark only on that condition.
- CoreMark port: the timer is `mcycle` and the tick rate is declared as 1,000,000 per second,
  that is, a nominal 1 MHz clock. The program's own "iterations per second" is then
  CoreMark/MHz directly, and 40 iterations satisfy the benchmark's ten-second rule by its own
  timer with unmodified sources. The validation checksums must match for a result to count.
- Reported: iterations, total cycles, CoreMark/MHz (`1e6 / cycles per iteration`), the
  compiler version, the exact flags, and the memory model, for two flag sets: plain `-O2`,
  and a tuned `-O3` set. Every number is labelled as simulated, not measured on silicon, and
  not EEMBC-certified.
- Dhrystone 2.1: two translation units, no inlining of its procedures, no link-time
  optimisation, built as C89 because the sources predate ANSI C. Reported as
  `DMIPS/MHz = 1e6 / (1757 x cycles per run)`, with the C library whose string functions were
  linked, since they move the number.
- A CoreMark score at a clock frequency is the product of a simulated figure and a timing
  analysis figure. It is quoted only with both factors shown.
- Expectation from published results for comparable cores (an estimate, replaced by the
  measurement): 2.0 to 2.9 CoreMark/MHz and 1.1 to 1.3 DMIPS/MHz. A number outside those
  bands is explained before it is published.

## 12. Milestones and exit criteria

| | Milestone | Exit criteria |
|---|---|---|
| M0 | Specification | This document approved by you. Tool environment rebuilt from the setup script. |
| M1 | Base ISA | RV32I pipeline with both memory interfaces and RVFI in both configurations. Lint clean. Unit and directed tests for every hazard-table row pass in both memory modes. Lockstep with Spike running. `rv32ui` and the architecture tests for I pass. Independent review done and findings closed. |
| M2 | M extension | Mul/div unit with unit tests, the 8-bit equivalence check, `rv32um` and the architecture tests for M. Latency table of section 5.11 confirmed or corrected. Review. |
| M3 | Traps | CSRs, all exceptions, three interrupt sources, timer. Directed trap and interrupt tests, the privilege, Zicsr and Zifencei architecture tests, `rv32mi`. Review. |
| M4 | Formal | riscv-formal checks and project properties run for both configurations; `docs/formal.md` lists every check with depth, solver, time and result. |
| M5 | Coverage | Random regression in place. Code and functional coverage collected; every hole explained in `docs/coverage.md`. CoreMark and Dhrystone numbers in `results/`. |
| M6 | FULL GDS | Signoff-clean macro. Sweep table. At least three path-driven RTL changes with before/after numbers. Gate-level simulation of the final netlist. Power numbers. |
| M7 | TINY GDS | After your sizing decision: signoff-clean block in the chosen tile size, passing the Tiny Tapeout precheck locally, gate-level simulation. Nothing is submitted. |
| M8 | Write-up | README with block diagram, layout image, results table and limitations; `docs/interview.md`; three resume bullets that use only numbers found in `results/`. |

Every milestone ends with: all earlier tests still passing, `PROGRESS.md` updated, a commit.
Work continues from one milestone to the next without waiting, except at M0 (this review),
at the TINY sizing decision, and for anything that costs money.

## 13. Repository layout and commands

```
docs/       spec.md (this file), verification.md, formal.md, coverage.md, bugs.md, interview.md
rtl/        the core and the two top levels
tb/         C++ testbench, memory models, lockstep checker, coverage module, random generator
sw/         start-up code, linker scripts, directed tests, benchmark ports
formal/     riscv-formal configuration and wrappers, project properties
flow/       full/ (LibreLane configuration, SDC, pin order), tiny/ (Tiny Tapeout project tree)
scripts/    setup.sh, versions.env, environment wrappers, result collection
results/    every number the README quotes, with the command that produced it
PROGRESS.md where the work stands, for resuming in a new session
Makefile
```

| Command | Does |
|---|---|
| `scripts/setup.sh` | Rebuilds the tool environment from the versions pinned in `scripts/versions.env` |
| `make test` | Runs every test: lint, unit, directed, architecture, random with the fixed seeds, formal, and gate-level if a netlist exists |
| `make quick` | The subset of `make test` that finishes in a few minutes |
| `make reproduce` | Regenerates every number in `results/` (benchmarks, coverage, formal table, place-and-route sweep) and fails if a regenerated number differs from the recorded one beyond a stated tolerance |

Build output, formal work directories and place-and-route runs are written outside the
repository (`scripts/paths.sh`), because the repository sits on a synchronised Windows folder.

## 14. Decisions for review

These are the choices I made where a reasonable engineer could choose otherwise. Each is one
line; the section in brackets has the detail.

1. **Commit in WB, and every CSR instruction flushes the pipeline** (5.2). Simple and easy to
   prove; costs four cycles per CSR instruction.
2. **Data requests are made from EX and are never speculative** (4.4, 5.8). This is what makes
   bus errors precise and memory-mapped devices with side effects safe.
3. **One combinational input-to-output path** on the data interface (4.6), accepted for full
   throughput with precise faults; a measured fallback exists.
4. **Branches resolve in EX, predicted not taken, no predictor** (5.5). Two cycles per taken
   branch, as your brief describes.
5. **Bus errors are supported and precise on both interfaces** (3.3). The alternative was no
   error input at all.
6. **All three machine interrupts, taken through a carrier instruction and re-checked at
   commit** (5.12). Your brief asked for the timer; external and software come almost free.
7. **Direct `mtvec` only, WFI as a no-op, Zifencei included, no compressed instructions, no
   counters beyond `mcycle` and `minstret`** (3.2, 3.6).
8. **Multiplier 8 bits per cycle (5 cycles) as a starting point, divider 35 cycles, both
   constant time** (5.11). The multiplier step is a parameter and is swept later.
9. **Asynchronous reset on every flop except the register file** (6), driven by the cell
   libraries of the two targets.
10. **Three-entry fetch FIFO in FULL** (5.3), to keep the instruction request free of
    combinational input dependence.
11. **Timer inside the macro at the CLINT addresses** (5.13).
12. **FULL on sky130; TINY on whatever shuttle you choose, IHP if it is the open one** (9, 10).
13. **A restricted SystemVerilog subset accepted by all tools without a converter** (7).
14. **Random program generator written for this project** (8.3).
15. **TINY as described in section 10**, pending your tile budget.

## 15. Alternatives considered

| Topic | Alternative | Why not (for now) |
|---|---|---|
| Branch resolution | In ID, one-cycle penalty | Needs forwarding into ID and a second stall class; puts the comparison on the fetch path. Could return as a measured experiment. |
| Static prediction, JAL in ID | Backward-taken prediction, early jump | Real gain in CoreMark/MHz, but outside the brief's "flush on taken branches". Listed as a possible later extension. |
| Data request timing | Registered request from MEM, response in WB | All outputs registered, but the load value then arrives a stage later: either a two-cycle load-use penalty or a long path from the data input through forwarding into the ALU. |
| Overlapping data accesses | Never present a request until the previous response has been seen in an earlier cycle | Removes the input-to-output path but costs a cycle for every memory instruction that follows another. Kept as the fallback. |
| Bus errors | No error input; or imprecise errors delivered as an interrupt | The first drops three exception causes. The second is what some commercial cores do for pipelined buses, but imprecise faults are hard to test and to explain. |
| CSR timing | Execute CSR instructions in EX with forwarding of CSR state | Faster handlers, but every CSR needs hazard analysis against in-flight writers and traps. |
| Interrupt point | Take the interrupt at the commit boundary of any instruction | Younger memory requests may already be on the bus; needs extra gating. The carrier avoids the case by construction. |
| Reset | Synchronous reset on control flops only | A gate on every D input, and on IHP a tie cell per unreset flop. |
| Multiplier | Single-cycle or three-cycle full multiplier | Much larger, and likely the critical path on these libraries. `MUL_STEP` keeps the trade-off adjustable and measurable. |
| Divider | Early termination, or radix 4 | Data-dependent timing, more verification. Division is rare in the target code. |
| Register file | Latches or a RAM macro | Latches complicate timing analysis and formal; a macro complicates the open flow. Flops are the plain choice. |
| Random generator | riscv-dv as the only generator | Builds with a development Verilator since late 2026, but has no RV32E target and no ready RV32IM machine-mode target. Kept as an optional second source for FULL. The other open generators are stale or immature. |
| SystemVerilog front end | The slang front end, or sv2v | slang is newer and not used by riscv-formal's scripts; sv2v adds a conversion step between what is verified and what is synthesised. |

## 16. Changelog

| Rev | Date | Change |
|---|---|---|
| 0.1 | 2026-12-25 | First draft for review. |
