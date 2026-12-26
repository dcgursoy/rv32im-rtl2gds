// H14, second half: MRET. Commit flush to mepc, 4 cycles, with one fetch entry 2; MIE gets MPIE
// and MPIE is set. WFI is a no-op (docs/spec.md section 3.6).
#include "test.h"
#include "trap.h"

TEST_BEGIN
  ROW(14)
  TRAP_SETUP
  li   x9, 0

  TEST(1)                       // cost, and nothing behind it has an effect
  la   x7, 1f
  csrw mepc, x7
  nop
  nop
  T_BEGIN
  mret
  addi x9, x9, 1
1:T_END(1, 4, 2)
  CHECK(x9, 0)

  TEST(2)                       // the four states of MIE and MPIE; no interrupt is enabled in mie
  .irp st, 0x00, 0x08, 0x80, 0x88
  li   x7, 0x88
  csrc mstatus, x7
  li   x7, \st
  csrs mstatus, x7
  la   x7, 1f
  csrw mepc, x7
  mret
  j    fail
1:csrr x8, mstatus
  CHECK(x8, 0x1880 | ((\st >> 4) & 8))
  .endr
  csrci mstatus, 8

  TEST(3)                       // mepc written by the instruction just ahead; backwards; to the next
  la   x7, 2f
  j    1f
2:addi x9, x9, 1
  j    3f
1:csrw mepc, x7
  mret
  j    fail
3:CHECK(x9, 1)
  la   x7, 1f
  csrw mepc, x7
  mret
1:addi x9, x9, 1
  CHECK(x9, 2)

  TEST(4)                       // memory accesses and transfers behind it are discarded
  la   x8, buf
  li   x7, 0x1234
  sw   x7, 0(x8)
  la   x7, 1f
  csrw mepc, x7
  mret
  sw   x0, 0(x8)
  j    fail
1:lw   x7, 0(x8)
  CHECK(x7, 0x1234)
  la   x7, 1f
  csrw mepc, x7
  mret
  j    fail
  j    fail
1:la   x7, 1f
  csrw mepc, x7
  mret
  ecall
  .word 0
1:

  TEST(5)                       // a load that is still in flight ahead of it completes
  la   x7, 1f
  csrw mepc, x7
  lw   x9, 0(x8)
  mret
  li   x9, 0
1:CHECK(x9, 0x1234)

  TEST(6)                       // WFI: does nothing and does not wait
  li   x7, 5
  wfi
  addi x7, x7, 1
  wfi
  wfi
  CHECK(x7, 6)
  T_BEGIN
  wfi
  nop
  T_END(2, 0, 0)
  CHECK(x6, 0)
TEST_END
buf: .space 16
TRAP_CODE
