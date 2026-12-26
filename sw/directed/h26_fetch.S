// H25, H26: redirects against the instruction interface: responses outstanding or arriving in
// the redirect cycle, and a request that is presented but not accepted. Dense transfers with
// one to four instructions between them, so that a redirect meets every fill level of the FIFO.
#include "test_m1.h"

.macro HOP n
  addi x8, x8, 1
  .rept \n
  addi x8, x8, 1
  .endr
  j    1f
  j    fail
  j    fail
  j    fail
  j    fail
1:
.endm

.macro BHOP n
  addi x10, x10, 1
  .rept \n
  addi x8, x8, 1
  .endr
  bnez x10, 1f
  j    fail
  addi x8, x8, 1
1:
.endm

TEST_BEGIN
  ROW(25)
  ROW(26)
  la   x9, buf
  li   x8, 0
  li   x10, 0
  li   x11, 12

  TEST(1)
loop:
  HOP  0
  HOP  1
  HOP  2
  HOP  3
  HOP  4
  BHOP 0
  BHOP 1
  BHOP 2
  BHOP 3
  j    2f
3:j    4f
2:j    3b
4:addi x11, x11, -1
  bnez x11, loop
  CHECK(x8, 12 * (15 + 6))
  CHECK(x10, 48)

  TEST(2)                       // jumps one behind the other, so that redirects are 3 cycles apart
  la   x7, 1f
  j    2f
1:j    3f
2:jr   x7
  j    fail
3:j    4f
4:j    5f
  j    fail
5:
  TEST(3)                       // transfers mixed with data accesses
  li   x11, 8
  li   x10, 0
1:sw   x11, 0(x9)
  j    2f
  j    fail
2:lw   x12, 0(x9)
  bne  x12, x11, fail
  lw   x12, 0(x9)
  add  x10, x10, x12
  addi x11, x11, -1
  bnez x11, 1b
  CHECK(x10, 36)

  TEST(4)                       // commit flushes in between
  li   x11, 6
1:TRAP_TO(2f)
  .word 0
  j    fail
2:fence.i
  j    3f
  j    fail
3:TRAP_TO(4f)
  j    5f
  j    fail
5:.word 0
4:addi x11, x11, -1
  bnez x11, 1b
  CHECK(x6, 12)
TEST_END
buf: .word 0, 0, 0, 0
