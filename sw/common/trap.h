// Trap handlers for the directed tests that look at CSRs or take interrupts. Included after
// test.h; both handlers use x0 to x15 only.
//
// Exceptions. `trap_vec` puts what the hardware recorded into registers and continues at x5
// with MRET:  x12 mcause   x13 mepc   x14 mtval   x15 mstatus   x6 count
//
// Interrupts. The handler keeps every register. It counts, records cause and mepc in memory,
// and removes the request. The words are in low memory, reachable from x0. A test that defines
// IRQ_RESTART has the labels restart_from and restart_to: an interrupt behind the first and not
// behind the second returns to restart_from. MRET itself needs that, because the interrupt
// overwrites the mepc it is about to use.

#ifndef TRAP_H
#define TRAP_H

#define SAVE4      0x80
#define SAVE7      0x84
#define IRQ_CAUSE  0x88           // mcause of the last interrupt
#define IRQ_COUNT  0x8c           // interrupts taken
#define IRQ_EPC    0x90           // mepc of the last interrupt
#define IRQ_ORDER  0x94           // codes of the interrupts taken, four bits each, latest lowest
#define IRQ_FLAG   0x98           // the program sets it where no interrupt may be taken
#define IRQ_BAD    0x9c           // set by the handler if it ran while the flag was set

// The interrupt stimulus of the testbench (tb/tb_top.sv)
#define TB_IRQ     0x10000000
#define TB_SET     4
#define TB_CLR     8
#define TB_AT0     0x10
#define TB_AT1     0x14
#define SRC_SOFT   0x008
#define SRC_TIMER  0x080
#define SRC_EXT    0x800

#define TIMER      0x02000000
#define MSIP       0x0000
#define MTIMECMP   0x4000
#define MTIMECMPH  0x4004
#define MTIME      0xBFF8
#define MTIMEH     0xBFFC

.macro TRAP_SETUP
  la   x4, trap_vec
  csrw mtvec, x4
  .irp word, IRQ_CAUSE, IRQ_COUNT, IRQ_EPC, IRQ_ORDER, IRQ_FLAG, IRQ_BAD
  sw   x0, \word(x0)            // memory is not initialised
  .endr
.endm

.macro TRAP_CODE
  .text
  .balign 4
trap_vec:
  sw   x4, SAVE4(x0)
  sw   x7, SAVE7(x0)
  csrr x4, mcause
  bltz x4, irq_entry
  mv   x12, x4
  csrr x13, mepc
  csrr x14, mtval
  csrr x15, mstatus
  csrw mepc, x5
  la   x5, unexpected
  addi x6, x6, 1
  lw   x7, SAVE7(x0)
  mret

irq_entry:
  sw   x4, IRQ_CAUSE(x0)
  andi x4, x4, 31
  lw   x7, IRQ_ORDER(x0)
  slli x7, x7, 4
  or   x7, x7, x4
  sw   x7, IRQ_ORDER(x0)
  lw   x7, IRQ_COUNT(x0)
  addi x7, x7, 1
  sw   x7, IRQ_COUNT(x0)
  csrr x7, mepc
  sw   x7, IRQ_EPC(x0)
#ifdef IRQ_RESTART
  la   x4, restart_from
  bleu x7, x4, 1f
  la   x4, restart_to
  bgtu x7, x4, 1f
  la   x4, restart_from
  csrw mepc, x4
1:lw   x4, IRQ_CAUSE(x0)
  andi x4, x4, 31
#endif
  lw   x7, IRQ_FLAG(x0)
  beqz x7, 1f
  sw   x7, IRQ_BAD(x0)
1:li   x7, 1
  sll  x4, x7, x4
#ifdef HAS_TIMER
  andi x7, x4, SRC_SOFT
  beqz x7, 1f
  li   x7, TIMER
  sw   x0, MSIP(x7)
1:andi x7, x4, SRC_TIMER
  beqz x7, 1f
  li   x7, TIMER + MTIMECMP
  sw   x7, 4(x7)                // a compare value far in the future
1:
#endif
  li   x7, TB_IRQ
  sw   x4, TB_CLR(x7)
  lw   x7, SAVE7(x0)
  lw   x4, SAVE4(x0)
  mret
.endm

// `insn` has to trap with `cause` and the mtval in x11; mepc is its address, and mstatus shows
// MIE off with the old MIE, as given by `mpie` (0 or 0x80), in MPIE.
.macro TRAPS cause, mpie, insn:vararg
  la   x5, 902f
901:
  \insn
  j    fail
902:
  CHECK(x12, \cause)
  la   x4, 901b
  bne  x13, x4, fail
  bne  x14, x11, fail
  CHECK(x15, 0x1800 + \mpie)
.endm

// The same for an instruction given as a word, which is then the mtval as well.
.macro ILLEGAL_WORD word
  li   x11, \word
  TRAPS 2, 0, .word \word
.endm

// A sequence with a load-use pair, CSR instructions, a taken branch, a jump, FENCE.I, a store and
// where possible a multiply and a divide. Uses x7, x8, x10, x11 and the word at x9; SEQ_CHECK
// knows the results. An interrupt may come anywhere in it.
.macro SEQ
801:
  li   x8, 3
  sw   x8, 0(x9)
  lw   x10, 0(x9)
  addi x10, x10, 1
  csrw mscratch, x10
  csrr x11, mscratch
  beq  x11, x10, 1f
  j    fail
1:add  x11, x11, x10
  lw   x7, 0(x9)
  add  x11, x11, x7
  fence.i
#ifdef EXT_M
  mul  x11, x11, x8
  divu x11, x11, x8
#endif
  sw   x11, 4(x9)
  jal  x7, 1f
  j    fail
1:lw   x10, 4(x9)
  add  x10, x10, x10
  csrrs x8, mscratch, x8
  nop
  nop
.endm

.macro SEQ_CHECK
  CHECK(x11, 11)
  CHECK(x10, 22)
  CHECK(x8, 4)
  csrr x8, mscratch
  CHECK(x8, 7)
.endm

// The last interrupt was taken in the sequence or behind it, never ahead of it.
.macro EPC_CHECK
  lw   x7, IRQ_EPC(x0)
  la   x4, 801b
  bltu x7, x4, fail
.endm

#endif
