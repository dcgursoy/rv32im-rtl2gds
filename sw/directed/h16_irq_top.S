// The timer block and the interrupts of the macro: registers, error responses, a timer interrupt
// placed on every cycle of a sequence through mtimecmp, the software interrupt through msip, and
// the external one through its synchroniser (docs/spec.md sections 4.8, 5.13).
// needs: timer
#include "test.h"
#include "trap.h"
#ifdef EXT_M
#define SWEEP 80
#else
#define SWEEP 50
#endif

.macro WAIT_IRQ cause
1:lw   x7, IRQ_COUNT(x0)
  beqz x7, 1b
  CHECK(x7, 1)
  sw   x0, IRQ_COUNT(x0)
  lw   x7, IRQ_CAUSE(x0)
  CHECK(x7, \cause)
.endm

TEST_BEGIN
  ROW(16)
  TRAP_SETUP
  la   x9, buf
  li   x1, TIMER
  li   x2, TIMER + MTIMECMP

  TEST(1)                       // reset values, widths, byte and halfword access
  lw   x8, 0(x1)
  CHECK(x8, 0)
  lw   x8, 0(x2)
  CHECK(x8, -1)
  lw   x8, 4(x2)
  CHECK(x8, -1)
  li   x7, 0x89ABCDEF
  sw   x7, 0(x2)
  li   x8, 0x11
  sb   x8, 1(x2)
  li   x8, 0x2233
  sh   x8, 2(x2)
  lw   x8, 0(x2)
  CHECK(x8, 0x223311EF)
  lbu  x8, 1(x2)
  CHECK(x8, 0x11)
  lh   x8, 2(x2)
  CHECK(x8, 0x2233)
  lw   x8, 4(x2)
  CHECK(x8, -1)
  li   x7, -2                   // only bit 0 of msip exists
  sw   x7, 0(x1)
  lw   x8, 0(x1)
  CHECK(x8, 0)
  csrr x8, mip
  CHECK(x8, 0)

  TEST(2)                       // mtime runs; a write to it sticks
  li   x7, TIMER + MTIME
  lw   x8, 0(x7)
  lw   x10, 0(x7)
  bleu x10, x8, fail
  li   x8, 5
  sw   x8, 4(x7)
  lw   x10, 4(x7)
  CHECK(x10, 5)
  li   x8, -1                   // and carries into the high word
  sw   x8, 0(x7)
  nop
  lw   x10, 4(x7)
  CHECK(x10, 6)
  sw   x0, 4(x7)

  TEST(3)                       // offsets without a register
  .irp off, 0x0004, 0x0008, 0x3FFC, 0x4008, 0x8000, 0xBFF0, 0xBFF4, 0xC000, 0xFFFC
  li   x10, TIMER + \off
  mv   x11, x10
  li   x8, 0x99
  TRAPS 5, 0, lw x8, 0(x10)
  TRAPS 7, 0, sw x8, 0(x10)
  CHECK(x8, 0x99)
  .endr
  li   x10, TIMER + 0x10000     // the neighbouring regions are outside: the bus answers
  mv   x11, x10
  TRAPS 5, 0, lw x8, 0(x10)
  li   x10, TIMER - 4
  mv   x11, x10
  TRAPS 5, 0, lw x8, 0(x10)

  // --- Timer interrupt on every cycle of the sequence ---
  li   x7, SRC_SOFT | SRC_TIMER | SRC_EXT
  csrw mie, x7
  csrsi mstatus, 8
  li   x15, 0
timer_loop:
  addi x3, x15, 0x100
  li   x7, -1
  sw   x7, 0(x2)
  sw   x0, 4(x2)
  li   x7, TIMER + MTIME
  lw   x8, 0(x7)
  add  x8, x8, x15
  addi x8, x8, 4
  sw   x8, 0(x2)
  SEQ
  WAIT_IRQ 0x80000007
  SEQ_CHECK
  addi x15, x15, 1
  li   x4, SWEEP
  bleu x15, x4, timer_loop

  // --- Software interrupt, 0 to 11 instructions ahead of the sequence ---
  li   x15, 0
soft_loop:
  addi x3, x15, 0x180
  la   x7, 2f
  slli x8, x15, 2
  add  x7, x7, x8
  li   x8, 1
  sw   x8, 0(x1)
  jr   x7
2:.rept 12
  nop
  .endr
  SEQ
  WAIT_IRQ 0x80000003
  SEQ_CHECK
  lw   x8, 0(x1)
  CHECK(x8, 0)
  addi x15, x15, 1
  li   x4, 12
  bne  x15, x4, soft_loop

  // --- External interrupt through the synchroniser ---
  li   x15, 0
ext_loop:
  addi x3, x15, 0x200
  slli x8, x15, 16
  li   x4, SRC_EXT
  or   x8, x8, x4
  li   x7, TB_IRQ
  sw   x8, TB_AT0(x7)
  SEQ
  WAIT_IRQ 0x8000000B
  SEQ_CHECK
  addi x15, x15, 1
  li   x4, SWEEP
  bleu x15, x4, ext_loop

  // --- All three together: external, software, timer ---
  li   x3, 0x300
  csrci mstatus, 8
  sw   x0, IRQ_ORDER(x0)
  li   x7, TB_IRQ
  li   x8, SRC_EXT
  sw   x8, TB_SET(x7)
  sw   x0, 4(x2)
  sw   x0, 0(x2)
  li   x8, 1
  sw   x8, 0(x1)
  .rept 8
  nop
  .endr
  csrr x8, mip
  CHECK(x8, 0x888)
  csrsi mstatus, 8
1:lw   x7, IRQ_COUNT(x0)
  li   x4, 3
  bne  x7, x4, 1b
  lw   x7, IRQ_ORDER(x0)
  CHECK(x7, 0xB37)
TEST_END
buf: .space 16
TRAP_CODE
