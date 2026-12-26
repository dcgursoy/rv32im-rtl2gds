// H13, H17: CSR instructions. Nothing leaves decode while one is in EX, MEM or WB, so the next
// instruction sees both its rd and its effect on the CSR. Cost 3 cycles, with one fetch entry 1.
#include "test.h"
#include "trap.h"

TEST_BEGIN
  ROW(13)
  ROW(17)
  TRAP_SETUP
  la   x9, buf
  li   x1, 0x0F0F1234
  csrw mscratch, x1

  TEST(1)                       // cost of one, and of two in a row
  nop
  nop
  T_BEGIN
  csrr x8, mscratch
  nop
  T_END(2, 3, 1)
  T_BEGIN
  csrr x8, mscratch
  csrr x7, mscratch
  T_END(2, 6, 2)
  T_BEGIN
  csrw mscratch, x1
  add  x7, x8, x1
  addi x7, x7, 1
  T_END(3, 3, 1)

  TEST(2)                       // the consumer of rd right behind: rs1, rs2, both
  csrr x8, mscratch
  addi x10, x8, 1
  CHECK(x10, 0x0F0F1235)
  li   x7, 1
  csrr x8, mscratch
  sub  x10, x7, x8
  CHECK(x10, 0xF0F0EDCD)
  csrr x8, mscratch
  add  x10, x8, x8
  CHECK(x10, 0x1E1E2468)

  TEST(3)                       // as store data, load address, branch operand, jump target
  csrr x8, mscratch
  sw   x8, 0(x9)
  lw   x10, 0(x9)
  CHECK_REG(x10, x1)
  csrw mscratch, x9
  csrr x8, mscratch
  lw   x10, 0(x8)
  CHECK_REG(x10, x1)
  csrr x8, mscratch
  beq  x8, x9, 1f
  j    fail
1:la   x7, 1f
  csrw mscratch, x7
  csrr x8, mscratch
  jr   x8
  j    fail
1:

  TEST(4)                       // the operand from the instruction ahead: ALU, load, two back
  li   x7, 0x100
  addi x7, x7, 0x23
  csrw mscratch, x7
  csrr x8, mscratch
  CHECK(x8, 0x123)
  lw   x7, 0(x9)
  csrw mscratch, x7
  csrr x8, mscratch
  CHECK_REG(x8, x1)
  addi x7, x0, 0x77
  nop
  csrw mscratch, x7
  csrr x8, mscratch
  CHECK(x8, 0x77)

  TEST(5)                       // read, write, set, clear and their immediate forms
  li   x7, 0xF0F0F0F0
  csrw mscratch, x7
  li   x2, 0x0FF00FF0
  csrrs x8, mscratch, x2
  CHECK_REG(x8, x7)
  csrrc x8, mscratch, x2
  CHECK(x8, 0xFFF0FFF0)
  csrr x8, mscratch
  CHECK(x8, 0xF000F000)
  csrrwi x8, mscratch, 21
  CHECK(x8, 0xF000F000)
  csrrsi x8, mscratch, 10
  CHECK(x8, 21)
  csrrci x8, mscratch, 17
  CHECK(x8, 31)
  csrrw x8, mscratch, x0
  CHECK(x8, 14)
  csrr x8, mscratch
  CHECK(x8, 0)

  TEST(6)                       // no write: x0 or immediate 0 with set and clear; rd = x0 writes
  csrw mscratch, x7
  csrrs x0, mscratch, x0
  csrrc x0, mscratch, x0
  csrrsi x0, mscratch, 0
  csrrci x0, mscratch, 0
  csrr x8, mscratch
  CHECK_REG(x8, x7)
  csrrwi x0, mscratch, 0
  csrr x8, mscratch
  CHECK(x8, 0)

  TEST(7)                       // rd = rs1: the swap
  li   x8, 0x55
  csrw mscratch, x7
  csrrw x8, mscratch, x8
  CHECK_REG(x8, x7)
  csrrs x8, mscratch, x8
  CHECK(x8, 0x55)
  csrr x8, mscratch
  CHECK(x8, 0xF0F0F0F5)

  TEST(8)                       // rd of an older instruction and of the CSR instruction
  li   x8, 1
  csrr x8, mscratch
  csrr x2, mscratch
  addi x8, x8, 1
  CHECK(x8, 0xF0F0F0F6)
  CHECK(x2, 0xF0F0F0F5)

  TEST(9)                       // behind a taken branch nothing happens, not even to the CSR
  beq  x0, x0, 1f
  csrw mscratch, x0
1:csrr x8, mscratch
  CHECK(x8, 0xF0F0F0F5)

  TEST(10)                      // around loads and stores
  lw   x7, 0(x9)
  csrr x8, mscratch
  sw   x8, 4(x9)
  csrw mscratch, x7
  lw   x10, 4(x9)
  csrr x2, mscratch
  CHECK(x10, 0xF0F0F0F5)
  CHECK_REG(x2, x1)
#ifdef EXT_M
  TEST(11)                      // around multiply and divide
  li   x7, 7
  mul  x8, x7, x7
  csrrw x10, mscratch, x8
  mul  x8, x10, x7
  CHECK(x8, 0x69697F6C)
  div  x8, x8, x7
  csrrs x10, mscratch, x8
  CHECK(x10, 49)
#endif
  CHECK(x6, 0)
TEST_END
buf: .space 16
TRAP_CODE
