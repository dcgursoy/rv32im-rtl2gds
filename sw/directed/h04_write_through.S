// H4: ID reads a register that WB writes in the same cycle (three instructions ahead).
#include "test_m1.h"
TEST_BEGIN
  ROW(4)
  la   x9, buf
  li   x15, 0
  li   x14, 0

  TEST(1)                       // rs1
  addi x7, x0, 11
  addi x15, x15, 1
  addi x15, x15, 1
  addi x8, x7, 1
  CHECK(x8, 12)

  TEST(2)                       // rs2
  addi x7, x0, 22
  addi x15, x15, 1
  addi x15, x15, 1
  sub  x8, x0, x7
  CHECK(x8, -22)

  TEST(3)                       // both operands, load data
  li   x7, 0xABCD
  sw   x7, 4(x9)
  lw   x7, 4(x9)
  addi x15, x15, 1
  addi x15, x15, 1
  add  x8, x7, x7
  CHECK(x8, 0x1579A)

  TEST(4)                       // the value is kept: a second read four instructions later
  addi x7, x0, 33
  addi x15, x15, 1
  addi x15, x15, 1
  addi x15, x15, 1
  addi x8, x7, 0
  addi x10, x7, 0
  CHECK(x8, 33)
  CHECK(x10, 33)

  TEST(5)                       // writers at distances 1, 2 and 3 at once: the nearest wins
  addi x7, x0, 1
  addi x7, x0, 2
  addi x7, x0, 3
  add  x8, x7, x7
  CHECK(x8, 6)
TEST_END
buf: .word 0, 0, 0, 0
