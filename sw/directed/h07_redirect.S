// H7: taken branch, JAL or JALR in EX. Two cycles, nothing of the wrong path is executed.
// H22: the transfer is held in EX by a load that waits in MEM; it redirects once.
#include "test.h"

// One conditional branch, taken and not taken, forwards.
.macro BR op, a, b, taken
  li   x7, \a
  li   x8, \b
  li   x10, 0
  nop
  nop
  \op  x7, x8, 1f
  ori  x10, x10, 1
  j    2f
1:ori  x10, x10, 2
2:CHECK(x10, 1 + \taken)
.endm

// Taken to an earlier address.
.macro BACK op, a, b
  li   x7, \a
  li   x8, \b
  j    2f
1:j    3f
2:\op  x7, x8, 1b
  j    fail
3:
.endm

TEST_BEGIN
  ROW(7)
  ROW(22)
  la   x9, buf
  li   x1, 0
  li   x2, 0

  TEST(1)                       // every branch, both ways, at the signed and unsigned corners
  BR   beq,  5, 5, 1
  BR   beq,  5, 6, 0
  BR   beq,  0x80000000, 0, 0
  BR   bne,  5, 5, 0
  BR   bne,  5, 6, 1
  BR   bne,  0x80000000, 0, 1
  BR   blt,  -1, 0, 1
  BR   blt,  0, -1, 0
  BR   blt,  7, 7, 0
  BR   blt,  0x80000000, 0x7fffffff, 1
  BR   blt,  0x7fffffff, 0x80000000, 0
  BR   bge,  -1, 0, 0
  BR   bge,  0, -1, 1
  BR   bge,  7, 7, 1
  BR   bge,  0x80000000, 0x7fffffff, 0
  BR   bge,  0x7fffffff, 0x80000000, 1
  BR   bltu, -1, 0, 0
  BR   bltu, 0, -1, 1
  BR   bltu, 7, 7, 0
  BR   bltu, 0x7fffffff, 0x80000000, 1
  BR   bgeu, -1, 0, 1
  BR   bgeu, 0, -1, 0
  BR   bgeu, 7, 7, 1
  BR   bgeu, 0x7fffffff, 0x80000000, 0
  BACK beq,  5, 5
  BACK bne,  5, 6
  BACK blt,  -1, 0
  BACK bge,  0, -1
  BACK bltu, 0, -1
  BACK bgeu, -1, 0

  TEST(2)                       // costs: taken 2, not taken 0
  T_BEGIN
  beq  x0, x0, 1f
  addi x1, x1, 1
  addi x1, x1, 1
1:addi x2, x2, 1
  T_END(2, 2, 0)
  T_BEGIN
  bne  x0, x0, 1f               // a near target: the assembler rewrites far ones
1:addi x2, x2, 1
  T_END(2, 0, 0)
  T_BEGIN
  jal  x7, 1f
  addi x1, x1, 1
1:addi x2, x2, 1
  T_END(2, 2, 0)
  la   x8, 1f
  nop
  nop
  T_BEGIN
  jalr x7, 0(x8)
  addi x1, x1, 1
1:addi x2, x2, 1
  T_END(2, 2, 0)
  CHECK(x1, 0)
  CHECK(x2, 4)

  TEST(3)                       // link values
  jal  x7, 1f
0:j    fail
1:la   x8, 0b
  CHECK_REG(x7, x8)
  la   x10, 3f
  jalr x10, 0(x10)              // rd = rs1
2:j    fail
3:la   x8, 2b
  CHECK_REG(x10, x8)
  la   x10, 4f + 1              // JALR clears bit 0 of the target
  jalr x0, 0(x10)
  j    fail
4:
  TEST(4)                       // a loop: backward branch taken nine times
  li   x7, 10
  li   x8, 0
1:add  x8, x8, x7
  addi x7, x7, -1
  bnez x7, 1b
  CHECK(x8, 55)

  TEST(5)                       // a jump at the target of a jump, and a jump to itself plus 4
  j    1f
2:j    3f
  j    fail
1:j    2b
  j    fail
3:j    4f
4:j    5f
  j    fail
5:
  TEST(6)                       // wrong-path instructions change nothing: store, load, jump
  li   x7, 0x11
  sw   x7, 0(x9)
  beqz x0, 1f
  sw   x0, 0(x9)
  j    fail
1:beqz x0, 2f
  lw   x7, 4(x9)
  sw   x0, 0(x9)
2:lw   x8, 0(x9)
  CHECK(x7, 0x11)
  CHECK(x8, 0x11)

  TEST(7)                       // H22: transfers behind loads and stores
  lw   x7, 0(x9)
  beq  x0, x0, 1f
  j    fail
1:sw   x7, 4(x9)
  j    2f
  j    fail
2:lw   x7, 0(x9)
  la   x8, 3f
  lw   x7, 4(x9)
  jr   x8
  j    fail
3:lw   x7, 4(x9)
  lw   x8, 0(x9)
  beq  x7, x7, 4f
  j    fail
4:lw   x10, 0(x9)
  bne  x10, x7, fail            // load-use, not taken
  lw   x10, 0(x9)
  beq  x10, x7, 5f              // load-use, taken
  j    fail
5:
  TEST(8)                       // both ends of the branch offset range
  li   x8, 0
  j    1f
2:addi x8, x8, 1
  j    4f
1:beqz x0, 3f                   // forwards by 4092, the largest aligned offset
  .skip 4076
  j    fail
  j    fail
5:beqz x0, 2b                   // backwards by 4096
3:addi x8, x8, 2
  j    5b
4:CHECK(x8, 3)
TEST_END
buf: .word 0, 0, 0, 0
