// H15: what every synchronous exception leaves in mcause, mepc, mtval and mstatus.
#include "test.h"
#include "trap.h"
#define BAD 0x40000000

.macro ALL_CAUSES mpie
  li   x8, 0x99
  li   x11, 0
  TRAPS 2, \mpie, .word 0
  li   x11, 0xC0001073          // csrw cycle, x0
  TRAPS 2, \mpie, .word 0xC0001073
  li   x11, 0
  TRAPS 11, \mpie, ecall
  TRAPS_AT 3, \mpie, ebreak
  la   x11, 2f + 2
  TRAPS 0, \mpie, jal x8, 2f + 2
  TRAPS 0, \mpie, beq x0, x0, 2f + 2
  la   x7, 2f
  TRAPS 0, \mpie, jalr x8, 2(x7)
  TRAPS 0, \mpie, jalr x8, 3(x7)
  .balign 4
2:addi x11, x9, 1
  TRAPS 4, \mpie, lw  x8, 1(x9)
  TRAPS 4, \mpie, lh  x8, 1(x9)
  TRAPS 4, \mpie, lhu x8, 1(x9)
  TRAPS 6, \mpie, sw  x8, 1(x9)
  TRAPS 6, \mpie, sh  x8, 1(x9)
  addi x11, x9, 2
  TRAPS 4, \mpie, lw  x8, 2(x9)
  TRAPS 6, \mpie, sw  x8, 2(x9)
  addi x11, x2, 4
  TRAPS 5, \mpie, lw  x8, 4(x2)
  TRAPS 7, \mpie, sw  x8, 4(x2)
  addi x11, x2, 6
  TRAPS 5, \mpie, lh  x8, 6(x2)
  TRAPS 7, \mpie, sh  x8, 6(x2)
  addi x11, x2, 7
  TRAPS 5, \mpie, lb  x8, 7(x2)
  TRAPS 5, \mpie, lbu x8, 7(x2)
  TRAPS 7, \mpie, sb  x8, 7(x2)
  CHECK(x8, 0x99)               // no trapping instruction wrote its rd
.endm

// EBREAK: mtval is its own address, so x11 has to be loaded from the label inside.
.macro TRAPS_AT cause, mpie, insn:vararg
  la   x5, 902f
  la   x11, 901f
901:
  \insn
  j    fail
902:
  CHECK(x12, \cause)
  bne  x13, x11, fail
  bne  x14, x11, fail
  CHECK(x15, 0x1800 + \mpie)
.endm

TEST_BEGIN
  ROW(15)
  TRAP_SETUP
  la   x9, buf
  li   x2, BAD

  TEST(1)                       // with interrupts off
  ALL_CAUSES 0
  csrr x7, mstatus
  CHECK(x7, 0x1880)             // the MRET of the handler sets MPIE

  TEST(2)                       // with interrupts on: MIE moves to MPIE and comes back
  csrsi mstatus, 8
  ALL_CAUSES 0x80
  csrr x7, mstatus
  CHECK(x7, 0x1888)
  csrci mstatus, 8

  TEST(3)                       // fetch fault: the jump retires, mepc and mtval are its target
  li   x8, 0
  addi x11, x2, 8
  la   x5, 2f
1:jalr x8, 8(x2)
  j    fail
2:CHECK(x12, 1)
  bne  x13, x11, fail
  bne  x14, x11, fail
  la   x4, 1b + 4
  bne  x8, x4, fail

  TEST(4)                       // order: misaligned beats unmapped; illegal beats everything later
  addi x11, x2, 1
  TRAPS 4, 0, lw x8, 1(x2)
  TRAPS 6, 0, sw x8, 1(x2)

  TEST(5)                       // a second trap in the cycle after the first loses
  la   x11, 901f
  la   x5, 902f
901:
  ebreak
  ecall
  .word 0
  lw   x8, 1(x9)
902:
  CHECK(x12, 3)
  la   x4, 901b
  bne  x13, x4, fail

  TEST(6)                       // a CSR instruction ahead of the trap has completed, one behind not
  csrwi mscratch, 1
  la   x5, 1f
  csrwi mscratch, 2
  ecall
  csrwi mscratch, 3
1:csrr x7, mscratch
  CHECK(x7, 2)

  TEST(7)                       // a trap overwrites what software put into the trap CSRs
  li   x7, -1
  csrw mtval, x7
  csrw mepc, x7
  li   x7, 0x8000000B
  csrw mcause, x7
  li   x11, 0
  TRAPS 11, 0, ecall
TEST_END
buf: .space 16
TRAP_CODE
