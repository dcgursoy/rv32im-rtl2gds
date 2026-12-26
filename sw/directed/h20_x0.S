// H20: x0 is never forwarded and never written, and always reads 0.
#include "test_m1.h"
TEST_BEGIN
  ROW(20)
  la   x9, buf
  li   x1, 0x123
  sw   x1, 0(x9)

  TEST(1)                       // ALU result to x0, read by the next three instructions
  addi x0, x1, 5
  addi x7, x0, 0
  addi x8, x0, 1
  add  x10, x0, x0
  CHECK(x7, 0)
  CHECK(x8, 1)
  CHECK(x10, 0)

  TEST(2)                       // as rs2
  add  x0, x1, x1
  sub  x7, x1, x0
  sub  x8, x1, x0
  sub  x10, x1, x0
  CHECK_REG(x7, x1)
  CHECK_REG(x8, x1)
  CHECK_REG(x10, x1)

  TEST(3)                       // load to x0: the access is made, the value is dropped
  T_BEGIN
  lw   x0, 0(x9)
  addi x7, x0, 0
  addi x8, x0, 0
  T_END(3, 0, 0)
  CHECK(x7, 0)
  CHECK(x8, 0)

  TEST(4)                       // link to x0; LUI and AUIPC to x0
  jal  x0, 1f
  j    fail
1:addi x7, x0, 0
  CHECK(x7, 0)
  lui  x0, 0xFFFFF
  addi x7, x0, 0
  auipc x0, 0
  addi x8, x0, 0
  CHECK(x7, 0)
  CHECK(x8, 0)

  TEST(5)                       // store of x0 directly behind a write to x0
  addi x0, x1, 1
  sw   x0, 0(x9)
  lw   x7, 0(x9)
  CHECK(x7, 0)

  TEST(6)                       // branches on x0 behind writes to x0
  addi x0, x0, 1
  bnez x0, fail
  addi x0, x0, 1
  bne  x0, x7, fail
TEST_END
buf: .word 0, 0, 0, 0
