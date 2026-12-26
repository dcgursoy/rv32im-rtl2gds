// H16, H15: an interrupt arrives in every cycle around an instruction that would itself trap or
// return: ECALL, EBREAK, an illegal word, a word from an address without memory, MRET. The
// interrupt displaces it; it is executed after the handler has returned, once, with the same
// result as without the interrupt.
// device: core
#define IRQ_RESTART
#include "test.h"
#include "trap.h"
#define BAD   0x40000000
#define SWEEP 24
#define SAVED 0xa0

// Around `insn`, which traps with `cause` and `mtval` (pc: its address): from each source, with
// every delay.
.macro AROUND number, cause, mtval, insn:vararg
  la   x13, sources
1:lw   x2, 0(x13)
  beqz x2, 5f
  li   x1, 0
2:addi x3, x1, 32 * \number
  sw   x0, IRQ_COUNT(x0)
  sw   x13, SAVED(x0)
  li   x6, 0
  la   x5, 3f
  li   x10, BAD
  slli x4, x1, 16
  or   x4, x4, x2
  li   x7, TB_IRQ
  sw   x4, TB_AT0(x7)
  nop
  nop
  nop
  nop
  \insn
  j    fail
3:CHECK(x6, 1)                  // the trap came once, whatever the interrupt did
  CHECK(x12, \cause)
  .ifc \mtval, pc
  CHECK_REG(x14, x13)
  .else
  CHECK(x14, \mtval)
  .endif
4:lw   x7, IRQ_COUNT(x0)        // the interrupt is held, so it comes, and comes once
  beqz x7, 4b
  CHECK(x7, 1)
  lw   x7, IRQ_CAUSE(x0)
  andi x7, x7, 31
  li   x4, 1
  sll  x7, x4, x7
  CHECK_REG(x7, x2)
  lw   x13, SAVED(x0)
  addi x1, x1, 1
  li   x4, SWEEP
  bne  x1, x4, 2b
  addi x13, x13, 4
  j    1b
5:
.endm

TEST_BEGIN
  ROW(16)
  ROW(15)
  TRAP_SETUP
  li   x7, SRC_SOFT | SRC_TIMER | SRC_EXT
  csrw mie, x7
  csrsi mstatus, 8

  AROUND 1, 11, 0, ecall
  AROUND 2, 3, pc, ebreak
  AROUND 3, 2, 0xFFFFFFFF, .word 0xFFFFFFFF
  AROUND 4, 1, BAD, jr x10

  // MRET with MIE = 1 and MPIE = 1. An interrupt between the write of mepc and the MRET goes
  // back to the write.
  la   x13, sources
1:lw   x2, 0(x13)
  beqz x2, 5f
  li   x1, 0
2:addi x3, x1, 32 * 5
  sw   x0, IRQ_COUNT(x0)
  li   x8, 0
  li   x7, 0x88
  csrs mstatus, x7
  la   x10, 3f
  slli x4, x1, 16
  or   x4, x4, x2
  li   x7, TB_IRQ
  sw   x4, TB_AT0(x7)
restart_from:
  csrw mepc, x10
  addi x8, x8, 1
restart_to:
  mret
  j    fail
3:beqz x8, fail
  csrr x7, mstatus
  CHECK(x7, 0x1888)
4:lw   x7, IRQ_COUNT(x0)
  beqz x7, 4b
  CHECK(x7, 1)
  li   x4, 2
  bgtu x8, x4, fail             // the write of mepc ran once, or twice if it was interrupted
  addi x1, x1, 1
  li   x4, SWEEP
  bne  x1, x4, 2b
  addi x13, x13, 4
  j    1b
5:
TEST_END
sources: .word SRC_EXT, SRC_SOFT, SRC_TIMER, 0
  .balign 4
TRAP_CODE
