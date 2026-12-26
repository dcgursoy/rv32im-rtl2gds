// H1: EX needs a register written by the instruction in MEM. Forwarding from EX/MEM, no cost.
#include "test_m1.h"
TEST_BEGIN
  ROW(1)
  li   x1, 100
  li   x2, 7
  nop
  nop
  nop

  TEST(1)                       // as rs1
  T_BEGIN
  add  x7, x1, x2               // 107
  addi x8, x7, 1
  T_END(2, 0, 0)
  CHECK(x8, 108)

  TEST(2)                       // as rs2
  T_BEGIN
  sub  x7, x1, x2               // 93
  sub  x8, x1, x7               // 7
  T_END(2, 0, 0)
  CHECK(x8, 7)

  TEST(3)                       // as both, in a chain
  T_BEGIN
  addi x7, x0, 3
  add  x7, x7, x7
  add  x7, x7, x7
  add  x7, x7, x7
  sll  x7, x7, x7               // 24 << 24
  T_END(5, 0, 0)
  CHECK(x7, 24 << 24)

  TEST(4)                       // every ALU result reaches the next instruction
  lui  x7, 0x12345
  addi x7, x7, 0x678
  xori x8, x7, -1
  srli x9, x8, 4
  srai x10, x8, 4
  slti x11, x10, 0
  sltiu x12, x11, 2
  ori  x13, x12, 0x70
  andi x14, x13, 0x3c
  CHECK(x14, 0x30)
  CHECK(x8, 0xEDCBA987)
  CHECK(x9, 0x0EDCBA98)
  CHECK(x10, 0xFEDCBA98)

  TEST(5)                       // AUIPC to the next instruction
1:auipc x7, 0
  addi x8, x7, 0
  la   x9, 1b
  CHECK_REG(x8, x9)

  TEST(6)                       // branch operands
  li   x7, 0
  addi x7, x1, 0
  bne  x7, x1, fail
  addi x7, x1, 1
  beq  x1, x7, fail
  addi x7, x1, 1
  bge  x1, x7, fail

  TEST(7)                       // store address and store data
  la   x9, buf
  li   x7, 0
  addi x10, x9, 4
  sw   x10, 0(x10)              // address and data both from the instruction before
  lw   x11, 4(x9)
  CHECK_REG(x11, x10)

  TEST(8)                       // JALR target
  la   x9, 2f
  addi x9, x9, 4
  jalr x0, x9, -4
  j    fail
2:
  TEST(9)                       // behind a slow access, so that it happens at every FETCH_DEPTH
  la   x9, buf
  .rept 3
  lw   x11, 0(x9)
  addi x7, x1, 1
  addi x8, x7, 1                // rs1
  lw   x11, 0(x9)
  addi x7, x1, 1
  sub  x10, x1, x7              // rs2
  .endr
  CHECK(x8, 102)
  CHECK(x10, -1)
TEST_END
buf: .word 0, 0, 0, 0
