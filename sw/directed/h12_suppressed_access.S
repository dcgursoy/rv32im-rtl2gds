// H12: a load or store in EX behind a flush-class instruction, or behind an access that is
//      answered with an error in this cycle, makes no bus request (rule S1).
// The testbench checks that every bus transfer belongs to a retired instruction; this test
// checks memory as well.
#include "test_m1.h"
#define BAD 0x40000000
TEST_BEGIN
  ROW(12)
  la   x9, buf
  li   x2, BAD
  li   x1, 0x5A
  sw   x1, 0(x9)
  sw   x1, 4(x9)

  TEST(1)                       // store directly behind an illegal instruction
  TRAP_TO(1f)
  .word 0
  sw   x0, 0(x9)
  j    fail
1:
  TEST(2)                       // store two behind it
  TRAP_TO(1f)
  .word 0
  nop
  sw   x0, 0(x9)
  j    fail
1:
  TEST(3)                       // store behind a load that faults
  TRAP_TO(1f)
  lw   x7, 0(x2)
  sw   x0, 0(x9)
  sw   x0, 4(x9)
  j    fail
1:
  TEST(4)                       // store behind a store that faults
  TRAP_TO(1f)
  sw   x1, 0(x2)
  sw   x0, 0(x9)
  j    fail
1:
  TEST(5)                       // store two behind a load that faults
  TRAP_TO(1f)
  lw   x7, 0(x2)
  nop
  sw   x0, 0(x9)
  j    fail
1:
  TEST(6)                       // store behind a misaligned load, which makes no request itself
  TRAP_TO(1f)
  lw   x7, 1(x9)
  sw   x0, 0(x9)
  j    fail
1:
  TEST(7)                       // load behind a fault: the register keeps its value
  li   x8, 0x77
  TRAP_TO(1f)
  lw   x7, 0(x2)
  lw   x8, 0(x9)
  j    fail
1:CHECK(x8, 0x77)

  TEST(8)                       // store behind FENCE.I: squashed, then executed once
  li   x7, 0x33
  fence.i
  sw   x7, 8(x9)
  lw   x8, 8(x9)
  CHECK(x8, 0x33)
  fence.i
  nop
  sw   x9, 8(x9)
  lw   x8, 8(x9)
  CHECK_REG(x8, x9)

  TEST(9)                       // a good access ahead of the fault is not disturbed
  li   x7, 0x44
  TRAP_TO(1f)
  sw   x7, 12(x9)
  lw   x8, 0(x2)
  sw   x0, 12(x9)
  j    fail
1:lw   x8, 12(x9)
  CHECK(x8, 0x44)

  TEST(10)                      // nothing was overwritten, and every trap was taken
  lw   x7, 0(x9)
  CHECK(x7, 0x5A)
  lw   x7, 4(x9)
  CHECK(x7, 0x5A)
  CHECK(x6, 8)
TEST_END
buf: .word 0, 0, 0, 0
