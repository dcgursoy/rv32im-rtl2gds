// H5: ID needs a register written by the load in EX. One cycle, then forwarding from WB.
// H23: the consumer stands further behind a load that waits in MEM (needs wait states).
#include "test_m1.h"
TEST_BEGIN
  ROW(5)
  ROW(23)
  la   x9, buf
  li   x1, 0x81828384
  sw   x1, 0(x9)
  li   x15, 0
  nop
  nop
  nop

  TEST(1)                       // rs1
  T_BEGIN
  lw   x7, 0(x9)
  addi x8, x7, 1
  T_END(2, 1, 0)
  CHECK(x8, 0x81828385)

  TEST(2)                       // rs2
  T_BEGIN
  lw   x7, 0(x9)
  sub  x8, x0, x7
  T_END(2, 1, 0)
  CHECK(x8, 0x7E7D7C7C)

  TEST(3)                       // every load type feeds the next instruction
  lb   x7, 0(x9)
  addi x8, x7, 0
  CHECK(x8, 0xFFFFFF84)
  lbu  x7, 1(x9)
  addi x8, x7, 0
  CHECK(x8, 0x83)
  lh   x7, 2(x9)
  addi x8, x7, 0
  CHECK(x8, 0xFFFF8182)
  lhu  x7, 2(x9)
  addi x8, x7, 0
  CHECK(x8, 0x8182)

  TEST(4)                       // load to store data, load to store address
  lw   x7, 0(x9)
  sw   x7, 4(x9)
  lw   x8, 4(x9)
  CHECK(x8, 0x81828384)
  sw   x9, 8(x9)
  lw   x7, 8(x9)
  sw   x1, 12(x7)
  lw   x8, 12(x9)
  CHECK(x8, 0x81828384)

  TEST(5)                       // pointer chasing
  la   x7, p1
  lw   x7, 0(x7)
  lw   x7, 0(x7)
  lw   x7, 0(x7)
  CHECK(x7, 0x600D)

  TEST(6)                       // load to branch and to JALR
  lw   x7, 0(x9)
  bne  x7, x1, fail
  la   x8, 1f
  sw   x8, 16(x9)
  lw   x8, 16(x9)
  jr   x8
  j    fail
1:
  TEST(7)                       // no hold when the destination is x0 or is not read
  T_BEGIN
  lw   x0, 0(x9)
  addi x8, x0, 5
  lw   x7, 0(x9)
  addi x8, x8, 1
  T_END(4, 0, 0)
  CHECK(x8, 6)

  TEST(8)                       // consumer two behind the load (H23 when the load waits)
  lw   x7, 0(x9)
  addi x15, x15, 1
  addi x8, x7, 0
  CHECK_REG(x8, x1)
  lw   x7, 0(x9)
  addi x15, x15, 1
  addi x15, x15, 1
  addi x8, x7, 0
  CHECK_REG(x8, x1)
  lw   x7, 0(x9)
  sw   x15, 20(x9)
  addi x8, x7, 0
  CHECK_REG(x8, x1)
TEST_END
buf: .word 0, 0, 0, 0, 0, 0, 0, 0
p1:  .word p2
p2:  .word p3
p3:  .word 0x600D
