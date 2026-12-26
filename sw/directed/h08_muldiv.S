// H8: multiply and divide wait in EX until the unit is done: results, latency, forwarding.
// H6: the wait holds operands whose producers leave.
// H24, second half (row 27): a commit flush aborts an operation, and the next one is right.
// needs: M
#include "test_m1.h"
// Cycles lost: the table of spec 5.14, and two less with a one-entry FIFO.
#define MUL_COST  (32 / MUL_STEP)
#if MUL_STEP <= 8
#define MUL_COST1 (32 / MUL_STEP - 2)
#else
#define MUL_COST1 0
#endif
.macro OP op, a, b, want
  li   x1, \a
  li   x2, \b
  \op  x7, x1, x2
  CHECK(x7, \want)
.endm
TEST_BEGIN
  ROW(8)
  ROW(6)
  ROW(27)
  la   x9, buf
  li   x1, 100
  li   x2, -7
  li   x15, 0

  TEST(1)                       // latency, independent of the operands
  T_BEGIN
  mul  x7, x1, x2
  T_END(1, MUL_COST, MUL_COST1)
  CHECK(x7, -700)
  T_BEGIN
  mulh x7, x0, x0
  T_END(1, MUL_COST, MUL_COST1)
  CHECK(x7, 0)
  T_BEGIN
  mulhu x7, x2, x2
  T_END(1, MUL_COST, MUL_COST1)
  CHECK(x7, 0xFFFFFFF2)
  T_BEGIN
  div  x7, x1, x2
  T_END(1, 34, 32)
  CHECK(x7, -14)
  T_BEGIN
  remu x7, x0, x0
  T_END(1, 34, 32)
  CHECK(x7, 0)

  TEST(2)                       // the special cases of spec 3.1
  OP div,    0x80000000, -1, 0x80000000
  OP rem,    0x80000000, -1, 0
  OP div,    5, 0, -1
  OP div,    -5, 0, -1
  OP divu,   0x80000000, 0, -1
  OP rem,    -5, 0, -5
  OP rem,    0x80000000, 0, 0x80000000
  OP remu,   0xFFFFFFFB, 0, 0xFFFFFFFB

  TEST(3)                       // signs
  OP div,    7, 2, 3
  OP div,    -7, 2, -3
  OP div,    7, -2, -3
  OP div,    -7, -2, 3
  OP rem,    7, 2, 1
  OP rem,    -7, 2, -1
  OP rem,    7, -2, 1
  OP rem,    -7, -2, -1
  OP divu,   -7, 2, 0x7FFFFFFC
  OP remu,   -7, 16, 9
  OP mulh,   0x80000000, 0x80000000, 0x40000000
  OP mulhu,  0x80000000, 0x80000000, 0x40000000
  OP mulhsu, 0x80000000, 0x80000000, 0xC0000000
  OP mulhsu, -1, -1, -1
  OP mulhsu, 1, -1, 0
  OP mulhu,  -1, -1, 0xFFFFFFFE
  OP mulh,   -1, -1, 0
  OP mul,    -1, -1, 1
  OP mulh,   0x7FFFFFFF, 0x80000000, 0xC0000000

  TEST(4)                       // operands from MEM and WB, result to the next instruction
  addi x7, x0, 12
  addi x8, x0, 5
  mul  x10, x7, x8
  addi x10, x10, 1
  mul  x11, x10, x10
  divu x12, x11, x10
  rem  x13, x11, x7
  CHECK(x10, 61)
  CHECK(x11, 3721)
  CHECK(x12, 61)
  CHECK(x13, 1)

  TEST(5)                       // back to back, each on the result before it
  li   x7, 3
  mul  x7, x7, x7
  mul  x7, x7, x7
  mul  x7, x7, x7
  div  x7, x7, x8
  mul  x7, x7, x7
  CHECK(x7, 1721344)

  TEST(6)                       // operand from a load, result to a store and to a branch
  li   x7, 1234
  sw   x7, 0(x9)
  lw   x7, 0(x9)
  mul  x10, x7, x7
  sw   x10, 4(x9)
  lw   x11, 4(x9)
  mul  x12, x7, x7
  bne  x11, x12, fail
  CHECK(x11, 1522756)

  TEST(7)                       // x0 as destination and as operand
  mul  x0, x7, x7
  add  x10, x0, x0
  CHECK(x10, 0)
  mul  x10, x7, x0
  CHECK(x10, 0)

  TEST(8)                       // on the wrong path of a branch and of a jump: not started
  li   x10, 77
  beq  x0, x0, 1f
  div  x10, x7, x8
  mul  x10, x7, x8
1:
  j    2f
  mul  x10, x7, x8
2:
  CHECK(x10, 77)

  TEST(9)                       // aborted by the trap of the instruction ahead
  li   x7, 1000
  li   x8, 7
  li   x10, 77
  TRAP_TO(3f)
  .word 0
  div  x10, x7, x8
  j    fail
3:
  mul  x11, x7, x8
  CHECK(x10, 77)
  CHECK(x11, 7000)
  TRAP_TO(4f)
  lw   x12, 1(x9)
  mul  x10, x7, x8
  j    fail
4:
  div  x11, x7, x8
  CHECK(x10, 77)
  CHECK(x11, 142)

  TEST(10)                      // aborted by FENCE.I, then run again
  fence.i
  div  x10, x7, x8
  CHECK(x10, 142)
  fence.i
  mulhu x11, x10, x10
  CHECK(x11, 0)
  CHECK(x6, 2)
  // The slow data side of the wait modes keeps the pipeline together at every FETCH_DEPTH.
  TEST(11)
  .rept 4
  lw   x12, 0(x9)
  addi x10, x10, 1
  mul  x11, x10, x12
  div  x11, x11, x12
  bne  x11, x10, fail
  TRAP_TO(5f)
  lw   x12, 0(x9)
  lw   x13, 2(x9)
  mul  x14, x7, x8
  j    fail
5:
  .endr
TEST_END
buf: .word 0, 0, 0, 0
