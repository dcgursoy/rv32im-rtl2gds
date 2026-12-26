// mcycle and minstret (docs/spec.md section 3.2): 64 bits, writable, a write replaces the
// increment. The testbench compares both with its own model at every instruction.
#include "test.h"
#include "trap.h"

TEST_BEGIN
  TRAP_SETUP
  TEST(1)                       // the next instruction reads what was written
  li   x1, 1000
  csrw minstret, x1
  csrr x7, minstret
  csrr x8, minstret
  CHECK(x7, 1000)
  CHECK(x8, 1001)

  TEST(2)                       // the carry into the high word, once, and only once
  li   x1, -2
  csrw minstreth, x0
  csrw minstret, x1
  csrr x7, minstret
  csrr x8, minstret
  csrr x9, minstret
  csrr x10, minstreth
  CHECK(x7, 0xFFFFFFFE)
  CHECK(x8, 0xFFFFFFFF)
  CHECK(x9, 0)
  CHECK(x10, 1)

  TEST(3)                       // a write to the high word leaves the low word where it is
  li   x1, 50
  csrw minstret, x1
  csrwi minstreth, 7
  csrr x7, minstret
  csrr x8, minstreth
  CHECK(x7, 50)
  CHECK(x8, 7)

  TEST(4)                       // an instruction that traps is not counted, its handler is
  csrw minstret, x0
  la   x5, 1f
  ecall
  j    fail
1:csrr x7, minstret
  la   x4, 1b
  // written by csrw: 0. la is two instructions, the handler 14.
  CHECK(x7, 16)
  csrw minstret, x0
  la   x5, 1f
  ebreak
  j    fail
1:csrr x7, minstret
  CHECK(x7, 16)

  TEST(5)                       // mcycle: carry, and it moves while minstret does not
  csrwi mcycleh, 3
  li   x1, -1
  csrw mcycle, x1
  csrr x7, mcycleh
  csrr x7, mcycleh
  csrr x7, mcycleh
  CHECK(x7, 4)
  csrr x8, mcycle
  csrr x9, mcycle
  bleu x9, x8, fail

  TEST(6)                       // set and clear forms on a counter
  li   x1, 0xF00
  csrw minstret, x1
  csrrsi x7, minstret, 3
  csrrci x8, minstret, 1
  csrr x9, minstret
  CHECK(x7, 0xF00)
  CHECK(x8, 0xF03)
  CHECK(x9, 0xF02)
TEST_END
TRAP_CODE
