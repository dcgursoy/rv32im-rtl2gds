// H2: EX needs a register written by the instruction in WB (two instructions ahead).
// H3: MEM and WB both write it, and the younger producer (MEM) wins.
#include "test_m1.h"
TEST_BEGIN
  ROW(2)
  ROW(3)
  li   x1, 100
  li   x2, 7
  la   x9, buf
  li   x15, 0x55
  nop
  nop

  TEST(1)                       // rs1 from WB
  T_BEGIN
  add  x7, x1, x2
  addi x15, x15, 1
  addi x8, x7, 1
  T_END(3, 0, 0)
  CHECK(x8, 108)

  TEST(2)                       // rs2 from WB
  add  x7, x1, x2
  addi x15, x15, 1
  sub  x8, x1, x7
  CHECK(x8, -7)

  TEST(3)                       // rs1 from WB and rs2 from MEM, then the other way round
  addi x7, x0, 50
  addi x8, x0, 8
  sub  x10, x7, x8
  CHECK(x10, 42)
  addi x7, x0, 50
  addi x8, x0, 8
  sub  x10, x8, x7
  CHECK(x10, -42)

  TEST(4)                       // load data from WB
  li   x7, 0x1234
  sw   x7, 0(x9)
  T_BEGIN
  lw   x7, 0(x9)
  addi x15, x15, 1
  addi x8, x7, 1
  T_END(3, 0, 0)
  CHECK(x8, 0x1235)

  TEST(5)                       // H3: two writers of the same register
  T_BEGIN
  addi x7, x0, 1
  addi x7, x0, 2
  addi x8, x7, 0
  T_END(3, 0, 0)
  CHECK(x8, 2)

  TEST(6)                       // H3 on both operands
  addi x7, x0, 1
  addi x7, x7, 2
  add  x8, x7, x7
  CHECK(x8, 6)

  TEST(7)                       // H3 with a load as the older writer
  lw   x7, 0(x9)
  addi x7, x0, 9
  addi x8, x7, 0
  CHECK(x8, 9)

  TEST(8)                       // link value of a jump, used at the target
  jal  x7, 1f
1:addi x8, x7, 0
  la   x10, 1b
  CHECK_REG(x8, x10)
TEST_END
buf: .word 0, 0, 0, 0
