// H6: an instruction waits in EX while the producers of its operands leave MEM and WB, so the
//     forwarded values have to be captured.
// H9: a data request is not accepted at once. H10: a data response is late.
// All three need wait states, except that a multiply or divide also holds its operands in EX:
// this test runs with fixed delays and in the random mode as well.
#include "test_m1.h"
TEST_BEGIN
  ROW(6)
  ROW(9)
  ROW(10)
  la   x9, buf
  li   x15, 0

  TEST(1)                       // store waits in EX; address from MEM, data from WB
  addi x7, x0, 77
  addi x8, x9, 4
  sw   x7, 0(x8)
  lw   x10, 4(x9)
  CHECK(x10, 77)

  TEST(2)                       // address from WB, data from MEM
  addi x8, x9, 8
  addi x7, x0, 88
  sw   x7, 0(x8)
  lw   x10, 8(x9)
  CHECK(x10, 88)

  TEST(3)                       // both from the same producer in MEM
  addi x8, x9, 12
  sw   x8, 0(x8)
  lw   x10, 12(x9)
  CHECK_REG(x10, x8)

  TEST(4)                       // an ALU instruction held in EX behind a late load
  li   x1, 1000
  sw   x1, 0(x9)
  addi x7, x0, 5
  lw   x11, 0(x9)
  addi x12, x7, 1               // operand from WB while the load waits in MEM
  addi x13, x12, 1
  CHECK(x12, 6)
  CHECK(x13, 7)
  CHECK(x11, 1000)

  TEST(5)                       // a branch held in EX: operands still right when it leaves
  addi x7, x0, 9
  lw   x11, 0(x9)
  bne  x7, x7, fail
  addi x7, x0, 9
  lw   x11, 0(x9)
  beq  x7, x0, fail
  CHECK(x7, 9)

  TEST(6)                       // a burst of accesses with dependent addresses
  addi x8, x9, 0
  li   x7, 1
  sw   x7, 0(x8)
  addi x8, x8, 4
  addi x7, x7, 1
  sw   x7, 0(x8)
  addi x8, x8, 4
  addi x7, x7, 1
  sw   x7, 0(x8)
  lw   x10, 0(x9)
  lw   x11, 4(x9)
  lw   x12, 8(x9)
  add  x10, x10, x11
  add  x10, x10, x12
  CHECK(x10, 6)
  TEST(7)                       // behind a slow access, so that it happens at every FETCH_DEPTH
  .rept 3
  lw   x11, 0(x9)
  addi x7, x7, 5
  sw   x7, 16(x9)
  lw   x12, 16(x9)
  bne  x12, x7, fail
  .endr
#ifdef EXT_M
  TEST(8)                       // both producers leave while the operation runs
  li   x7, 1
  li   x8, 1
  nop
  nop
  addi x7, x0, 21
  addi x8, x0, 5
  mul  x10, x7, x8
  addi x7, x0, 43
  addi x8, x0, 6
  divu x11, x7, x8
  lw   x12, 0(x9)
  mul  x12, x12, x8             // from a load, through WB
  lw   x13, 0(x9)
  add  x13, x13, x13
  add  x13, x13, x13
  add  x13, x13, x13
  CHECK(x10, 105)
  CHECK(x11, 7)
  lw   x13, 0(x9)
  mul  x13, x13, x8
  CHECK_REG(x12, x13)
#endif
TEST_END
buf: .word 0, 0, 0, 0, 0, 0, 0, 0
