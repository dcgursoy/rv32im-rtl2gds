// H14 (FENCE.I half): commit flush, 4 cycles; the instructions behind it are fetched again, so
// code written before it is executed as written.
#include "test_m1.h"
TEST_BEGIN
  ROW(14)
  la   x9, patch
  la   x10, code
  li   x15, 0

  TEST(1)                       // cost
  T_BEGIN
  fence.i
  addi x15, x15, 1
  T_END(2, 4, 2)
  CHECK(x15, 1)

  TEST(2)                       // the instruction directly behind it is replaced
  lw   x7, 0(x9)                // addi x8, x0, 0x111
  sw   x7, 0(x10)
  li   x8, 0
  j    1f
  .balign 16
1:fence.i
code:
  addi x8, x0, 0x222
  CHECK(x8, 0x111)

  TEST(3)                       // each of the next four slots, replaced one at a time
  la   x10, slots
  lw   x7, 4(x9)                // addi x11, x11, 1
  sw   x7, 0(x10)
  sw   x7, 4(x10)
  sw   x7, 8(x10)
  sw   x7, 12(x10)
  li   x11, 0
  fence.i
slots:
  j    fail
  j    fail
  j    fail
  j    fail
  CHECK(x11, 4)

  TEST(4)                       // two in a row, and one directly behind a store
  la   x10, target
  lw   x7, 0(x9)
  li   x8, 0
  sw   x7, 0(x10)
  fence.i
  fence.i
target:
  addi x8, x0, 0x222
  CHECK(x8, 0x111)

  TEST(5)                       // behind a load and a taken branch
  lw   x7, 4(x9)
  beqz x0, 1f
  j    fail
1:fence.i
  CHECK(x7, 0x00158593)

  TEST(6)                       // FENCE is an ordinary instruction and costs nothing
  T_BEGIN
  fence
  fence rw, w
  fence.tso
  addi x15, x15, 1
  T_END(4, 0, 0)
  CHECK(x15, 2)
TEST_END
patch:
  .word 0x11100413              // addi x8, x0, 0x111
  .word 0x00158593              // addi x11, x11, 1
