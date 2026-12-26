// H16, H18: interrupts that arrive in every cycle of a fixed sequence, from each of the three
// sources, held until serviced or withdrawn after a few cycles (docs/spec.md sections 3.4, 5.12).
// The testbench drives the three inputs of rvp_core. In zero-wait runs it also checks the
// latency of every interrupt against the table of section 3.4.
// device: core
#include "test.h"
#include "trap.h"
#ifdef EXT_M
#define SWEEP 90
#else
#define SWEEP 55
#endif

TEST_BEGIN
  ROW(16)
  TRAP_SETUP
  la   x9, buf
  li   x7, SRC_SOFT | SRC_TIMER | SRC_EXT
  csrw mie, x7
  csrsi mstatus, 8

  // x1: delay, x2: source, x13: source list position, x14: length, x15: interrupts taken
  li   x14, 0
  li   x15, 0
next_len:
  la   x13, sources
next_source:
  lw   x2, 0(x13)
  beqz x2, sources_done
  li   x1, 0
next_delay:
  addi x3, x1, 1                // the check number is the delay plus one
  sw   x0, IRQ_COUNT(x0)
  slli x4, x1, 16
  or   x4, x4, x2
  slli x7, x14, 24
  or   x4, x4, x7
  li   x7, TB_IRQ
  sw   x4, TB_AT0(x7)
  SEQ
  bnez x14, may_be_dropped

  // Held: it has to be taken, once, with the right cause.
1:lw   x7, IRQ_COUNT(x0)
  beqz x7, 1b
  lw   x7, IRQ_CAUSE(x0)
  andi x7, x7, 31
  li   x4, 1
  sll  x7, x4, x7
  CHECK_REG(x7, x2)
  EPC_CHECK
  j    checked

  // Withdrawn after x14 cycles: taken once or not at all.
may_be_dropped:
  li   x7, TB_IRQ
  sw   x2, TB_CLR(x7)
checked:
  SEQ_CHECK
  lw   x7, IRQ_COUNT(x0)
  li   x4, 1
  bgtu x7, x4, fail
  add  x15, x15, x7
  csrr x7, mstatus
  CHECK(x7, 0x1888)
  addi x1, x1, 1
  li   x4, SWEEP
  bleu x1, x4, next_delay
  addi x13, x13, 4
  beqz x14, next_source
sources_done:
  // Held, all three sources; then withdrawn after 1, 2, 3 and 6 cycles, one source each.
  addi x14, x14, 1
  li   x4, 4
  beq  x14, x4, 1f
  li   x4, 7
  beq  x14, x4, lengths_done
  j    next_len
1:li   x14, 6
  j    next_len
lengths_done:
  li   x3, 0x200
  li   x4, 3 * (SWEEP + 1)      // the held ones were all taken, some of the others as well
  bleu x15, x4, fail

  // --- Priority: all three in the same cycle ---
  li   x3, 0x201
  sw   x0, IRQ_COUNT(x0)
  sw   x0, IRQ_ORDER(x0)
  li   x7, TB_IRQ
  li   x4, SRC_SOFT | SRC_TIMER | SRC_EXT
  sw   x4, TB_SET(x7)
  SEQ
1:lw   x7, IRQ_COUNT(x0)
  li   x4, 3
  bne  x7, x4, 1b
  lw   x7, IRQ_ORDER(x0)
  li   x4, 0xB37                // external, software, timer
  bne  x7, x4, fail
  SEQ_CHECK

  // --- A request of higher priority that comes earlier, together or later ---
  // If it is late, the lower one is taken first and the higher one after MRET. The delays reach
  // from well before to well after, whatever the memories make of the distance of the two stores.
  la   x15, delays
  li   x14, 0                   // times the lower one came first
  li   x1, 0
1:lbu  x2, 0(x15)
  beqz x2, 4f
  addi x3, x1, 0x210
  sw   x0, IRQ_COUNT(x0)
  sw   x0, IRQ_ORDER(x0)
  slli x2, x2, 16
  li   x4, SRC_EXT
  or   x2, x2, x4
  li   x8, SRC_TIMER | (100 << 16)
  li   x7, TB_IRQ
  sw   x8, TB_AT0(x7)
  sw   x2, TB_AT1(x7)
2:lw   x7, IRQ_COUNT(x0)
  li   x4, 2
  bne  x7, x4, 2b
  lw   x7, IRQ_ORDER(x0)
  li   x4, 0xB7
  beq  x7, x4, 3f
  addi x14, x14, 1
  li   x4, 0x7B
  bne  x7, x4, fail
3:addi x1, x1, 1
  addi x15, x15, 1
  j    1b
4:beqz x14, fail
  beq  x14, x1, fail
TEST_END
buf: .space 16
sources: .word SRC_EXT, SRC_SOFT, SRC_TIMER, 0
delays: .byte 20, 40, 60, 80, 90, 94, 95, 96, 97, 98, 99, 100, 101, 102, 103, 104, 105, 110, 120, 0
  .balign 4
TRAP_CODE
