// H18: the interrupt enable or the pending state changes just ahead of an instruction. The
// instruction behind a write that enables a pending interrupt, or behind such an MRET, does not
// execute before the interrupt is taken; behind a write that disables it, none is taken.
// device: core
#include "test.h"
#include "trap.h"

.macro RAISE bits
  li   x7, TB_IRQ
  li   x4, \bits
  sw   x4, TB_SET(x7)
  nop
  nop
  nop
.endm

// One interrupt was taken, at the numeric label \at.
.macro TAKEN_AT at
  lw   x7, IRQ_COUNT(x0)
  CHECK(x7, 1)
  sw   x0, IRQ_COUNT(x0)
  lw   x7, IRQ_EPC(x0)
  la   x4, \at
  bne  x7, x4, fail
.endm

.macro NONE_TAKEN
  lw   x7, IRQ_COUNT(x0)
  CHECK(x7, 0)
.endm

TEST_BEGIN
  ROW(18)
  TRAP_SETUP
  la   x9, buf
  li   x2, SRC_EXT

  TEST(1)                       // mstatus.MIE set by each form of write, request pending
  csrw mie, x2
  RAISE SRC_EXT
  NONE_TAKEN
  csrr x8, mip
  CHECK(x8, 0x800)
  csrsi mstatus, 8
1:nop
  TAKEN_AT 1b
  csrci mstatus, 8
  RAISE SRC_EXT
  li   x8, 0x1808
  csrw mstatus, x8
1:li   x8, 5
  TAKEN_AT 1b
  CHECK(x8, 5)

  TEST(2)                       // the enable bit in mie, MIE already set
  csrw mie, x0
  RAISE SRC_SOFT
  NONE_TAKEN
  csrsi mie, 8
1:nop
  TAKEN_AT 1b
  csrw mie, x0
  RAISE SRC_TIMER
  li   x8, SRC_TIMER
  csrs mie, x8
1:lw   x8, 0(x9)
  TAKEN_AT 1b
  lw   x7, IRQ_CAUSE(x0)
  CHECK(x7, 0x80000007)

  TEST(3)                       // MRET into a state with a pending interrupt
  csrci mstatus, 8
  csrw mie, x2
  RAISE SRC_EXT
  li   x8, 0x80
  csrs mstatus, x8
  la   x7, 1f
  csrw mepc, x7
  li   x8, 1
  mret
  j    fail
1:addi x8, x8, 1
  TAKEN_AT 1b
  CHECK(x8, 2)

  TEST(4)                       // MRET with MPIE = 0: none
  csrci mstatus, 8
  li   x8, 0x80
  csrc mstatus, x8
  RAISE SRC_EXT
  la   x7, 1f
  csrw mepc, x7
  mret
  j    fail
1:nop
  nop
  NONE_TAKEN
  csrsi mstatus, 8              // MPIE is 1 now; take it
1:nop
  TAKEN_AT 1b

  TEST(5)                       // a request that is enabled nowhere does not disturb WFI
  csrw mie, x0
  RAISE SRC_EXT
  wfi
  csrci mstatus, 8
  csrw mie, x2
  wfi
  NONE_TAKEN
  li   x7, TB_IRQ
  sw   x2, TB_CLR(x7)

  TEST(6)                       // pending while an exception is handled: taken after its MRET
  csrsi mstatus, 8
  la   x5, 1f
  csrci mstatus, 8
  RAISE SRC_EXT
  li   x8, 0x80
  csrs mstatus, x8
  la   x7, 2f
  csrw mepc, x7
  csrw mie, x0
  mret                          // MIE on, nothing enabled in mie
  j    fail
2:la   x4, late_enable
  csrw mtvec, x4
  ecall
  j    fail
late_enable:
  csrw mie, x2                  // inside the handler: MIE is off
  nop
  nop
  NONE_TAKEN
  la   x4, trap_vec
  csrw mtvec, x4
  la   x4, 1f
  csrw mepc, x4
  mret
  j    fail
1:nop
  TAKEN_AT 1b
  la   x5, unexpected

  // The interrupt arrives in every cycle around a section that MIE protects, and around one that
  // mie protects. The handler sets IRQ_BAD if it runs while the flag is up.
  li   x1, 0
1:addi x3, x1, 0x100
  slli x4, x1, 16
  or   x4, x4, x2
  li   x7, TB_IRQ
  li   x8, 1
  sw   x4, TB_AT0(x7)
  nop
  nop
  csrci mstatus, 8
  sw   x8, IRQ_FLAG(x0)
  lw   x10, 0(x9)
  addi x10, x10, 1
  sw   x0, IRQ_FLAG(x0)
  csrsi mstatus, 8
  nop
  nop
  csrrc x10, mie, x2
  sw   x8, IRQ_FLAG(x0)
  lw   x10, 0(x9)
  addi x10, x10, 1
  sw   x0, IRQ_FLAG(x0)
  csrs mie, x2
2:lw   x7, IRQ_COUNT(x0)
  beqz x7, 2b
  sw   x0, IRQ_COUNT(x0)
  lw   x7, IRQ_BAD(x0)
  bnez x7, fail
  addi x1, x1, 1
  li   x4, 48
  bleu x1, x4, 1b

  TEST(7)                       // software sees the inputs in mip whether enabled or not
  csrci mstatus, 8
  RAISE SRC_EXT | SRC_TIMER | SRC_SOFT
  csrr x8, mip
  CHECK(x8, 0x888)
  li   x4, SRC_TIMER
  li   x7, TB_IRQ
  sw   x4, TB_CLR(x7)
  nop
  nop
  nop
  csrr x8, mip
  CHECK(x8, 0x808)
  li   x4, SRC_EXT | SRC_SOFT
  sw   x4, TB_CLR(x7)
  nop
  nop
  nop
  csrr x8, mip
  CHECK(x8, 0)
TEST_END
buf: .space 16
TRAP_CODE
