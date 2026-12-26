// H21: a branch or jump in EX behind a flush-class instruction does not redirect; it is squashed
//      by the commit flush.
// H25: a commit flush one cycle after a redirect (the access directly ahead of a taken transfer
//      faults) or later (row 28: that access waits for its response), and redirects while fetch
//      responses are outstanding.
#include "test_m1.h"
#define BAD 0x40000000
TEST_BEGIN
  ROW(21)
  ROW(25)
  ROW(28)
  la   x9, buf
  li   x2, BAD
  li   x14, 0

  TEST(1)                       // jump directly behind an illegal instruction
  TRAP_TO(1f)
  .word 0
  j    fail
1:
  TEST(2)                       // taken branch directly behind it
  TRAP_TO(1f)
  .word 0
  beqz x0, fail
1:
  TEST(3)                       // two behind it
  TRAP_TO(1f)
  .word 0
  nop
  j    fail
1:
  TEST(4)                       // transfers behind FENCE.I: squashed, then executed once
  fence.i
  j    1f
  j    fail
1:fence.i
  jal  x7, 1f
0:j    fail
1:la   x8, 0b
  CHECK_REG(x7, x8)
  fence.i
  addi x14, x14, 1
  bnez x14, 1f
  j    fail
1:CHECK(x14, 1)

  TEST(5)                       // H25: load that faults, taken jump behind it
  li   x7, 0x31
  TRAP_TO(1f)
  lw   x7, 0(x2)
  j    fail
1:CHECK(x7, 0x31)

  TEST(6)                       // store that faults, taken branch behind it
  TRAP_TO(1f)
  sw   x7, 0(x2)
  beqz x0, fail
1:
  TEST(7)                       // the wrong-path target holds a store and another jump
  sw   x7, 0(x9)
  TRAP_TO(1f)
  lw   x8, 0(x2)
  j    2f
  j    fail
2:sw   x0, 0(x9)
  j    fail
1:lw   x8, 0(x9)
  CHECK_REG(x8, x7)

  TEST(8)                       // misaligned transfer behind a fault: only the older trap
  TRAP_TO(1f)
  lw   x8, 0(x2)
  jal  x8, . + 6
  j    fail
1:
  TEST(9)                       // transfer to an unmapped address behind a fault
  TRAP_TO(1f)
  lw   x8, 0(x2)
  jr   x2
  j    fail
1:
  TEST(10)
  CHECK(x6, 8)
TEST_END
buf: .word 0, 0, 0, 0
