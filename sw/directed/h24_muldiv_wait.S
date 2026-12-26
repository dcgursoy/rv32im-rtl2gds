// H24, first half: a multiply or divide is done while an older access still waits in MEM. The
// unit holds the result until the instruction leaves EX, and the next operation starts clean.
// needs: M
#include "test_m1.h"
TEST_BEGIN
  ROW(24)
  la   x9, buf
  li   x7, 1000
  li   x8, 7
  li   x15, 0

  TEST(1)                       // result held, then used at once
  .rept 3
  sw   x7, 0(x9)
  lw   x10, 0(x9)
  mul  x11, x7, x8
  addi x12, x11, 1
  CHECK(x10, 1000)
  CHECK(x11, 7000)
  CHECK(x12, 7001)
  .endr

  TEST(2)                       // held behind a store, with a second operation behind the first
  .rept 3
  sw   x8, 4(x9)
  mul  x11, x7, x7
  mul  x12, x11, x8
  lw   x10, 4(x9)
  mulhu x13, x12, x12
  mul  x14, x12, x12
  CHECK(x10, 7)
  CHECK(x11, 1000000)
  CHECK(x12, 7000000)
  CHECK(x13, 0x2C90)
  CHECK(x14, 0xB3981000)
  .endr

  TEST(3)                       // the access ahead faults: the finished operation is dropped
  .rept 3
  li   x11, 77
  lui  x10, 0x40000             // no memory there
  TRAP_TO(1f)
  lw   x12, 0(x10)
  mul  x11, x7, x8
  j    fail
1:
  CHECK(x11, 77)
  mul  x11, x7, x8
  CHECK(x11, 7000)
  .endr
  CHECK(x6, 3)
TEST_END
buf: .word 0, 0, 0, 0
